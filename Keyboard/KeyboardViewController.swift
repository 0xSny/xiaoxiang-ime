import UIKit

final class KeyboardViewController: UIInputViewController, KeyboardCanvasDelegate {

    // MARK: views
    private let topBar = TopBarView()
    private let canvas = KeyboardCanvas()
    private var gridPanel: GridPanelView?
    private var candGrid: CandidateGridView?
    private var quickPanel: QuickSettingsView?
    private let userMenu = UIButton(type: .system)
    private var heightConstraint: NSLayoutConstraint?
    private var containerHeight: NSLayoutConstraint?
    /// Everything lives in this container, pinned to the input view and given the same explicit height, so the system
    /// can derive the keyboard height from the constraint chain as well as from the root constraint.
    private let container = UIView()

    // MARK: engine & services
    private var engine: IMEEngine?
    private let haptics = HapticEngine()
    private let clicker = ClickPlayer()
    private var settings = SettingsStore.shared.current
    private lazy var themes = ThemeController(
        inputs: { [unowned self] in
            ThemeController.Inputs(appearance: self.settings.appearance,
                                   proxyAppearance: self.textDocumentProxy.keyboardAppearance ?? .default,
                                   traits: [self.traitCollection, self.view.window?.traitCollection,
                                            (self.view.window?.screen ?? UIScreen.main).traitCollection].compactMap { $0 })
        },
        apply: { [unowned self] t in self.applyTheme(t) })
    private var theme: Theme { themes.theme }

    // MARK: composing state
    private var strokes: [IMEKeyStroke] = []
    private var picks: [(pick: IMEPick, strokes: [IMEKeyStroke])] = []
    private var result: IMEResult?
    private var generation: UInt64 = 0
    private var candItems: [CandItem] = []
    private var lastMarked = ""
    private var lastEdit: CFTimeInterval = 0

    private var englishMode = false
    private var shift: ShiftState = .off
    private var lastShiftTap: CFTimeInterval = 0
    private var layout: CanvasLayout = .letters
    private var lastSpaceTime: CFTimeInterval = 0
    private var lastCommit: (text: String, time: CFTimeInterval)?
    private var flushWork: DispatchWorkItem?
    private var capsuleWork: DispatchWorkItem?
    private var userMenuItem: CandItem?
    private var warmed = false
    // what the last letter did, so a swipe-up that follows a touch-down letter can take it back
    private var undoStroke = false
    private var undoDirectCount = 0
    private var undoShift: ShiftState = .off
    private var associationResult: IMEResult?
    private var associationActive = false
    private var prevWasCJK = false      // our own last insertion ended with a Chinese character

    private var composing: Bool { !strokes.isEmpty || !picks.isEmpty }
    private var isXiaohe: Bool { settings.scheme == 1 }

    // MARK: lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.isMultipleTouchEnabled = true
        // Without this the system sometimes imposes its own (smaller) keyboard height, squeezing the keys.
        inputView?.allowsSelfSizing = true
        (view as? UIInputView)?.allowsSelfSizing = true
        view.backgroundColor = Theme.light.background

        setupContainer()
        container.addSubview(topBar)
        container.addSubview(canvas)
        canvas.delegate = self
        canvas.bubbleHost = container
        userMenu.isHidden = true
        userMenu.titleLabel?.font = UIFont.systemFont(ofSize: 14, weight: .medium)
        userMenu.layer.cornerRadius = 8
        userMenu.layer.cornerCurve = .continuous
        userMenu.addTarget(self, action: #selector(userMenuTapped), for: .touchUpInside)
        container.addSubview(userMenu)

        installHeightConstraint()

        setupEngine()
        wireTopBar()
        applySettings(initial: true)
        themes.refresh(force: true)
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: .imeSettingsChanged, object: nil)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        SettingsStore.shared.reload()
        settings = SettingsStore.shared.current
        installHeightConstraint()
        applyHeight()
        verifyHeightSoon()
        checkResetFlag()
        applySettings(initial: false)
        themes.refreshSettling(force: true)
        updateReturnKey()
        autoCapitalizeIfNeeded()
        haptics.prepare()
        refreshClipboardCapsule()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        verifyHeightSoon()
        themes.refreshSettling()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self = self, !self.warmed else { return }
            self.warmed = true
            self.clicker.warmUp()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        canvas.cancelAllTracks()
        if composing { commitRaw() }
        hideAllPanels()
        flushUserData()
        clicker.shutDown()
        warmed = false
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        flushUserData()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        applyHeightIfNeeded()
        let W = container.bounds.width, H = container.bounds.height
        let barH: CGFloat = 44
        topBar.frame = CGRect(x: 0, y: 0, width: W, height: barH)
        let area = CGRect(x: 0, y: barH, width: W, height: max(H - barH, 1))
        canvas.frame = area
        gridPanel?.frame = area
        candGrid?.frame = area
        quickPanel?.frame = area
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in
            guard let self = self else { return }
            self.applyHeight()
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyHeightIfNeeded()
        themes.refreshSettling()
    }

    override func textWillChange(_ textInput: UITextInput?) { themes.refreshSettling() }

    override func textDidChange(_ textInput: UITextInput?) {
        themes.refreshSettling()
        updateReturnKey()
        // external change (field switched / caret moved / text cleared): re-evaluate auto-capitalisation
        if CACurrentMediaTime() - lastEdit > 0.3 { autoCapitalizeIfNeeded() }
    }

    override func selectionDidChange(_ textInput: UITextInput?) {
        if associationActive && CACurrentMediaTime() - lastEdit > 0.45 { dismissAssociation() }
        guard composing else { return }
        // Our own edits notify within milliseconds. A selection change that arrives long after our last edit is the
        // user moving the caret (or the host rewriting the field): drop the stale preedit state. This does not depend
        // on whether the host includes marked text in its context, which varies between apps.
        if CACurrentMediaTime() - lastEdit > 0.45 {
            resetComposingState()
            topBar.showToolbar()
            hideCandidateGrid()
        }
    }

    // MARK: sizing

    private var heightStrategy = 0
    private var heightReport = "未检测"
    private var settlingHeight = false

    private func setupContainer() {
        container.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(container)
        NSLayoutConstraint.activate([
            container.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            container.topAnchor.constraint(equalTo: view.topAnchor),
            container.bottomAnchor.constraint(equalTo: view.bottomAnchor)])
        installHeightConstraint()
    }

    /// (Re)creates the explicit height constraints for the current strategy. Hosts differ in how they negotiate the
    /// keyboard height, so the strategy escalates at run time until the system really gives the wanted height:
    ///   0  priority 999, self-sizing on
    ///   1  required priority
    ///   2  required priority, self-sizing off
    ///   3  required priority, self-sizing on + preferredContentSize
    private func installHeightConstraint() {
        let selfSizing = heightStrategy != 2
        inputView?.allowsSelfSizing = selfSizing
        (view as? UIInputView)?.allowsSelfSizing = selfSizing
        let priority = heightStrategy >= 1 ? UILayoutPriority.required : UILayoutPriority(999)
        let h = totalHeight()
        heightConstraint?.isActive = false
        containerHeight?.isActive = false
        let hc = view.heightAnchor.constraint(equalToConstant: h)
        hc.priority = priority
        hc.isActive = true
        let ch = container.heightAnchor.constraint(equalToConstant: h)
        ch.priority = priority
        ch.isActive = true
        heightConstraint = hc
        containerHeight = ch
        if heightStrategy >= 3 { preferredContentSize = CGSize(width: 0, height: h) }
    }

    /// Pushes the wanted height into both constraints and asks the system to re-measure.
    private func applyHeight() {
        let h = totalHeight()
        if let hc = heightConstraint, abs(hc.constant - h) > 0.01 { hc.constant = h }
        if let ch = containerHeight, abs(ch.constant - h) > 0.01 { ch.constant = h }
        if heightStrategy >= 3 { preferredContentSize = CGSize(width: 0, height: h) }
        view.invalidateIntrinsicContentSize()
        view.setNeedsLayout()
    }

    private func applyHeightIfNeeded() {
        let h = totalHeight()
        let off = abs((heightConstraint?.constant ?? h) - h) > 0.5 || abs((containerHeight?.constant ?? h) - h) > 0.5
        if off { applyHeight() }
    }

    /// Checks what the system actually gave us and, if it is not the wanted height, escalates the strategy.
    private func verifyHeightSoon() {
        guard !settlingHeight else { return }
        settlingHeight = true
        runHeightCheck(after: 0.4)
    }

    private func runHeightCheck(after delay: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self else { return }
            guard self.view.window != nil else { self.settlingHeight = false; return }
            let want = self.totalHeight()
            let actual = self.view.bounds.height
            if abs(actual - want) <= 2 {
                self.heightReport = "策略\(self.heightStrategy)有效"
                self.settlingHeight = false
            } else if self.heightStrategy < 3 {
                self.heightStrategy += 1
                self.installHeightConstraint()
                self.applyHeight()
                self.view.superview?.setNeedsLayout()
                self.view.superview?.layoutIfNeeded()
                self.runHeightCheck(after: 0.35)
            } else {
                self.heightReport = "策略3仍无效，系统限制 实际\(Int(actual))/目标\(Int(want))"
                self.settlingHeight = false
            }
        }
    }

    override func updateViewConstraints() {
        super.updateViewConstraints()
        applyHeightIfNeeded()
    }

    /// One-line facts about what the system actually gave us, shown in the settings drawer.
    private func heightDiagnostics() -> String {
        var parts: [String] = []
        for c in view.constraints where c.firstAttribute == .height {
            parts.append("\(Int(c.constant))@\(Int(c.priority.rawValue))")
        }
        if let sv = view.superview {
            for c in sv.constraints where c.firstAttribute == .height && (c.firstItem as? UIView) === view {
                parts.append("宿主\(Int(c.constant))@\(Int(c.priority.rawValue))")
            }
        }
        let orient = isLandscape ? "横" : "竖"
        return "高度 实际\(Int(view.bounds.height)) / 目标\(Int(totalHeight()))pt · 父视图\(Int(view.superview?.bounds.height ?? 0)) · \(orient)屏 宽\(Int(view.bounds.width)) · 约束[\(parts.joined(separator: " "))] · 策略\(heightStrategy) \(heightReport)"
    }

    /// Orientation comes from the size class, never from UIScreen / window bounds: inside a keyboard extension those
    /// are host-dependent (and the keyboard window is always wider than tall), which made some hosts get the
    /// short landscape height in portrait.
    private var isLandscape: Bool {
        // The keyboard spans the full screen width, so its own width is the one reliable orientation signal
        // (iPhone portrait <= 440pt, landscape >= 568pt). Unknown (0) counts as portrait.
        view.bounds.width > 500 && UIDevice.current.userInterfaceIdiom == .phone
    }
    private var liveHeightScale: Double?          // set while the user drags the height handle

    private func totalHeight() -> CGFloat {
        let base: CGFloat = isLandscape ? 158 : 216
        return 44 + (base * CGFloat(liveHeightScale ?? settings.keyboardHeight)).rounded()
    }

    // MARK: engine

    private func setupEngine() {
        let path = Bundle.main.path(forResource: "dict", ofType: "bin") ?? ""
        let e = IMEEngine(dictionaryPath: path)
        e.openUserData(atPath: SettingsStore.shared.userDataDirectory().path)
        engine = e
    }

    private func applyEngineSettings() {
        engine?.applySettingsScheme(settings.scheme, fuzzy: settings.fuzzy, jianpin: true,
                                    correction: settings.spatialSensitivity > 0.01,
                                    spatialScale: Float(settings.spatialSensitivity),
                                    learning: settings.learning, completion: true)
    }

    private func checkResetFlag() {
        guard let url = SettingsStore.shared.resetFlagURL, FileManager.default.fileExists(atPath: url.path) else { return }
        engine?.resetUserData()
        try? FileManager.default.removeItem(at: url)
    }

    private func flushUserData(delayed: Bool = false) {
        flushWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, let e = self.engine else { return }
            e.flushUserForce(false) {
                e.userStats { words, bigrams in
                    guard let url = SettingsStore.shared.statsURL else { return }
                    let obj: [String: Any] = ["words": words, "bigrams": bigrams, "time": Date().timeIntervalSince1970]
                    if let d = try? JSONSerialization.data(withJSONObject: obj) { try? d.write(to: url, options: .atomic) }
                }
            }
        }
        flushWork = work
        if delayed { DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work) } else { work.perform() }
    }

    // MARK: settings

    @objc private func settingsChanged() {
        let old = settings
        settings = SettingsStore.shared.current
        if old.scheme != settings.scheme && composing { clearComposing() }
        applySettings(initial: false)
        themes.refresh(force: true)
        quickPanel?.reload()
    }

    private func applySettings(initial: Bool) {
        haptics.level = settings.haptic
        clicker.enabled = settings.soundOn
        clicker.volume = Float(settings.soundVolume)
        applyEngineSettings()
        applyHeight()
        canvas.configure(layout: layout, scheme: settings.scheme, hintStyle: settings.hintStyle, swipeUp: settings.swipeUp,
                         oneHand: settings.oneHand, showGlobe: needsInputModeSwitchKey, english: englishMode,
                         bubble: settings.bubbleOn, spatial: settings.spatialSensitivity > 0.01,
                         backspaceSwipe: settings.backspaceSwipeClear, cursorSensitivity: settings.spaceCursorSensitivity)
        canvas.setShift(shift)
        updateReturnKey()
        view.setNeedsLayout()
    }

    /// Applies a resolved palette to every view in one animation-free transaction.
    private func applyTheme(_ t: Theme) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view.backgroundColor = t.background
        container.backgroundColor = t.background
        canvas.apply(theme: t)
        topBar.apply(theme: t)
        gridPanel?.apply(theme: t)
        candGrid?.apply(theme: t)
        quickPanel?.apply(theme: t)
        userMenu.backgroundColor = t.letterKey
        userMenu.setTitleColor(.systemRed, for: .normal)
        CATransaction.commit()
    }

    private func updateReturnKey() {
        var title = "换行"
        var accent = true
        switch textDocumentProxy.returnKeyType ?? .default {
        case .go: title = "前往"
        case .search, .google, .yahoo: title = "搜索"
        case .send: title = "发送"
        case .done: title = "完成"
        case .next: title = "下一项"
        case .join: title = "加入"
        case .route: title = "路线"
        case .continue: title = "继续"
        case .emergencyCall: title = "呼叫"
        default: accent = false
        }
        canvas.setReturnKey(title: title, accent: accent)
    }

    // MARK: top bar

    private func wireTopBar() {
        topBar.onSelect = { [weak self] item in self?.select(item) }
        topBar.onExpand = { [weak self] in self?.toggleCandidateGrid() }
        topBar.onLongPress = { [weak self] item, rect in self?.showUserMenu(item, rect) }
        topBar.onToolbar = { [weak self] item in
            guard let self = self else { return }
            self.haptics.tap()
            switch item {
            case .settings: self.showQuickSettings()
            case .phrases: self.showPhrases()
            case .emoji: self.showGrid(PanelData.emoji())
            case .symbols: self.showGrid(PanelData.symbols())
            }
        }
        topBar.onCapsule = { [weak self] in self?.pasteFromClipboard() }
        topBar.onCapsuleClose = { [weak self] in
            self?.markClipboardSeen()
            self?.topBar.setCapsule(visible: false)
        }
    }

    // MARK: live height (driven by the slider pinned to the bottom of the settings drawer)

    private func previewHeight(_ scale: Double) {
        liveHeightScale = scale
        applyHeight()
        view.layoutIfNeeded()
    }

    private func commitHeight(_ scale: Double) {
        liveHeightScale = scale
        SettingsStore.shared.update { $0.keyboardHeight = scale }
        liveHeightScale = nil
        applyHeight()
        verifyHeightSoon()
    }

    // MARK: clipboard capsule

    private let seenKey = "ime.pasteboard.seen"

    private func refreshClipboardCapsule() {
        guard settings.clipboardHint, hasFullAccess else { topBar.setCapsule(visible: false); return }
        let pb = UIPasteboard.general
        let seen = UserDefaults.standard.integer(forKey: seenKey)
        if pb.changeCount != seen && pb.hasStrings {
            topBar.setCapsule(visible: true, title: "粘贴")
            capsuleWork?.cancel()
            let w = DispatchWorkItem { [weak self] in
                self?.markClipboardSeen()
                self?.topBar.setCapsule(visible: false)
            }
            capsuleWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: w)
        } else {
            topBar.setCapsule(visible: false)
        }
    }

    private func markClipboardSeen() {
        UserDefaults.standard.set(UIPasteboard.general.changeCount, forKey: seenKey)
        capsuleWork?.cancel()
    }

    private func pasteFromClipboard() {
        markClipboardSeen()
        topBar.setCapsule(visible: false)
        guard hasFullAccess, let s = UIPasteboard.general.string, !s.isEmpty else { return }
        if SettingsStore.shared.importSyncString(s) { return }
        flushComposingAsRaw()
        textDocumentProxy.insertText(s)
    }

    // MARK: panels

    private func hideAllPanels() {
        gridPanel?.removeFromSuperview(); gridPanel = nil
        quickPanel?.removeFromSuperview(); quickPanel = nil
        hideCandidateGrid()
        hideUserMenu()
    }

    private func showGrid(_ cats: [GridCategory], emptyHint: String? = nil) {
        hideAllPanels()
        if composing { flushComposingAsRaw() }
        let p = GridPanelView(frame: canvas.frame)
        p.apply(theme: theme)
        p.setCategories(cats, emptyHint: emptyHint)
        p.onBack = { [weak self] in self?.haptics.tap(); self?.hideAllPanels() }
        p.onDelete = { [weak self] in self?.haptics.tap(); self?.textDocumentProxy.deleteBackward() }
        p.onInsert = { [weak self] text in
            self?.haptics.tap()
            self?.clicker.play(.key)
            self?.insertSymbolText(text)
        }
        container.insertSubview(p, belowSubview: userMenu)
        gridPanel = p
    }

    private func showPhrases() {
        let list = settings.phrases
        if list.isEmpty {
            showGrid([], emptyHint: "还没有自定义短语：请在宿主 App 添加后，点「同步到键盘」，再到此处设置里导入")
        } else {
            showGrid([GridCategory(title: "常用短语", items: list.map { $0.text }, columns: 2, fontSize: 16, cellHeight: 44)])
        }
    }

    private func showQuickSettings() {
        hideAllPanels()
        let q = QuickSettingsView(frame: canvas.frame)
        q.apply(theme: theme)
        q.diagnostics = heightDiagnostics()
        q.onHeightPreview = { [weak self] v in self?.previewHeight(v) }
        q.onHeightCommit = { [weak self] v in self?.commitHeight(v) }
        q.reload()
        q.onClose = { [weak self] in self?.hideAllPanels() }
        q.onClearLearned = { [weak self] in self?.engine?.resetUserData() }
        q.onImport = { [weak self] in
            guard let self = self else { return "" }
            guard self.hasFullAccess else { return "请先在系统设置中开启「允许完全访问」" }
            guard let s = UIPasteboard.general.string else { return "剪贴板为空" }
            if SettingsStore.shared.importSyncString(s) { return "已导入宿主 App 同步的设置与短语" }
            return "剪贴板中没有同步数据：请先在宿主 App 点「同步到键盘」"
        }
        container.insertSubview(q, belowSubview: userMenu)
        quickPanel = q
    }

    private func toggleCandidateGrid() {
        if candGrid != nil { hideCandidateGrid(); return }
        guard !candItems.isEmpty else { return }
        hideUserMenu()
        let g = CandidateGridView(frame: canvas.frame)
        g.apply(theme: theme)
        g.setItems(result.map { makeItems($0, limit: 160) } ?? candItems)
        g.onSelect = { [weak self] item in self?.select(item) }
        container.insertSubview(g, belowSubview: userMenu)
        candGrid = g
    }

    private func hideCandidateGrid() {
        candGrid?.removeFromSuperview()
        candGrid = nil
    }

    private func showUserMenu(_ item: CandItem, _ rect: CGRect) {
        haptics.tap()
        userMenuItem = item
        userMenu.setTitle("删除 / 恢复默认词频", for: .normal)
        let w: CGFloat = 170, h: CGFloat = 36
        let x = max(4, min(rect.midX - w / 2, container.bounds.width - w - 4))
        userMenu.frame = CGRect(x: x, y: topBar.frame.maxY + 4, width: w, height: h)
        userMenu.backgroundColor = theme.letterKey
        userMenu.layer.shadowColor = UIColor.black.cgColor
        userMenu.layer.shadowOpacity = 0.25
        userMenu.layer.shadowRadius = 4
        userMenu.layer.shadowOffset = CGSize(width: 0, height: 2)
        userMenu.isHidden = false
        container.bringSubviewToFront(userMenu)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in self?.hideUserMenu() }
    }

    private func hideUserMenu() {
        userMenu.isHidden = true
        userMenuItem = nil
    }

    @objc private func userMenuTapped() {
        defer { hideUserMenu() }
        guard let item = userMenuItem, let res = result, item.index >= 0, let pick = engine?.pick(with: res, index: item.index) else { return }
        engine?.delete(pick)
        scheduleDecode()
    }

    // MARK: association (next-word suggestions, fully local)

    private func requestAssociation(_ pick: IMEPick) {
        guard settings.association, let e = engine, !pick.isRaw else { return }
        let gen = e.bumpGeneration()
        generation = gen
        e.associate(after: pick, generation: gen) { [weak self] res, g in
            guard let self = self, g == self.generation, !self.composing else { return }
            self.showAssociation(res)
        }
    }

    private func showAssociation(_ res: IMEResult) {
        var items: [CandItem] = []
        let userFlag = IMECandidateFlags.user.rawValue
        for i in 0..<min(res.count, 40) {
            items.append(CandItem(text: res.text(at: i), index: -1, isUser: res.flags(at: i) & userFlag != 0, phrase: nil,
                                  syllables: 0, chars: res.characterCount(at: i), assoc: i))
        }
        guard !items.isEmpty else { return }
        associationResult = res
        associationActive = true
        candItems = items
        topBar.setCandidates(items, resetScroll: true)
    }

    private func selectAssociation(_ item: CandItem) {
        guard let res = associationResult, let e = engine, let pick = e.pick(with: res, index: item.assoc) else { return }
        hideCandidateGrid()
        textDocumentProxy.insertText(item.text)
        e.commit([pick])
        lastCommit = (item.text, CACurrentMediaTime())
        lastEdit = CACurrentMediaTime()
        prevWasCJK = (item.text.unicodeScalars.last?.value ?? 0) >= 0x4E00
        associationResult = nil
        associationActive = false
        candItems = []
        topBar.showToolbar()
        flushUserData(delayed: true)
        requestAssociation(pick)          // keep going: suggestions for the word that was just added
    }

    /// Drops the suggestion strip (any other input, caret move, ...).
    private func dismissAssociation(showToolbar: Bool = true) {
        guard associationActive else { return }
        associationActive = false
        associationResult = nil
        candItems = []
        hideCandidateGrid()
        generation = engine?.bumpGeneration() ?? 0
        if showToolbar && !composing { topBar.showToolbar() }
    }

    // MARK: auto-capitalisation (English mode)

    /// Honours the field's autocapitalizationType: sentence start (field empty, after a newline, or after .!? and
    /// spaces), word start, or all characters. The host is only consulted when it can matter (not on every letter).
    private func autoCapitalizeIfNeeded(fromLetter: Bool = false) {
        guard englishMode, layout == .letters, shift == .off else { return }
        let type = textDocumentProxy.autocapitalizationType ?? .none
        var want = false
        switch type {
        case .allCharacters:
            want = true
        case .words, .sentences:
            if fromLetter { return }
            let before = textDocumentProxy.documentContextBeforeInput ?? ""
            if before.isEmpty || before.hasSuffix("\n") {
                want = true
            } else if type == .words {
                want = before.hasSuffix(" ")
            } else {
                var spaces = 0
                var last: Character?
                for ch in before.reversed() {
                    if ch == " " { spaces += 1; continue }
                    last = ch
                    break
                }
                if let l = last, spaces > 0, ".!?。！？".contains(l) { want = true }
            }
        default:
            break
        }
        if want {
            shift = .on
            canvas.setShift(.on)
        }
    }

    // MARK: composing helpers

    private func primaryLetter(_ s: IMEKeyStroke) -> CChar {
        var best = 0
        if s.n > 1 && s.p.1 > s.p.0 { best = 1 }
        if s.n > 2 && s.p.2 > (best == 0 ? s.p.0 : s.p.1) { best = 2 }
        return best == 0 ? s.c.0 : (best == 1 ? s.c.1 : s.c.2)
    }

    private func typedLetters() -> [CChar] { strokes.map { primaryLetter($0) } }

    private func remainderDisplay() -> String {
        let letters = typedLetters()
        if letters.isEmpty { return "" }
        guard let e = engine else { return String(letters.map { Character(UnicodeScalar(UInt8($0))) }) }
        return letters.withUnsafeBufferPointer {
            e.quickSegmentLetters($0.baseAddress!, count: letters.count, scheme: settings.scheme, expand: settings.preeditStyle == 0)
        }
    }

    private func pendingText() -> String { picks.map { $0.pick.text }.joined() }

    private func showPreedit() {
        let text = pendingText() + remainderDisplay()
        lastMarked = text
        lastEdit = CACurrentMediaTime()
        if text.isEmpty {
            textDocumentProxy.setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
            textDocumentProxy.unmarkText()
        } else {
            textDocumentProxy.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0))
        }
    }

    private func clearMarked() {
        textDocumentProxy.setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
        textDocumentProxy.unmarkText()
        lastMarked = ""
    }

    private func resetComposingState() {
        strokes.removeAll(keepingCapacity: true)
        picks.removeAll(keepingCapacity: true)
        result = nil
        candItems = []
        lastMarked = ""
        generation = engine?.bumpGeneration() ?? 0
    }

    private func clearComposing() {
        clearMarked()
        resetComposingState()
        topBar.showToolbar()
        hideCandidateGrid()
        hideUserMenu()
    }

    private func scheduleDecode() {
        guard let e = engine, !strokes.isEmpty else { return }
        let gen = e.bumpGeneration()
        generation = gen
        strokes.withUnsafeBufferPointer { buf in
            e.decodeKeys(buf.baseAddress!, count: buf.count, generation: gen) { [weak self] res, g in
                guard let self = self, g == self.generation else { return }
                self.decoded(res)
            }
        }
    }

    /// Bridges candidates lazily: only `limit` entries (plus the raw-letters entry) become Swift strings.
    private func makeItems(_ res: IMEResult, limit: Int) -> [CandItem] {
        var items: [CandItem] = []
        let letters = String(typedLetters().map { Character(UnicodeScalar(UInt8($0))) })
        for p in settings.phrases where !p.code.isEmpty && p.code.lowercased() == letters {
            items.append(CandItem(text: p.text, index: -1, isUser: false, phrase: p.text, syllables: 0, chars: p.text.count))
        }
        let total = res.count
        let rawFlag = IMECandidateFlags.raw.rawValue
        let userFlag = IMECandidateFlags.user.rawValue
        items.reserveCapacity(min(total, limit) + items.count + 1)
        var rawIndex = -1
        for i in 0..<total {
            let flags = res.flags(at: i)
            if flags & rawFlag != 0 { rawIndex = i; continue }
            if items.count >= limit + (items.first?.phrase != nil ? 1 : 0) { continue }
            items.append(CandItem(text: res.text(at: i), index: i, isUser: flags & userFlag != 0, phrase: nil,
                                  syllables: res.syllableCount(at: i), chars: res.characterCount(at: i)))
        }
        if rawIndex >= 0 {
            items.append(CandItem(text: res.text(at: rawIndex), index: rawIndex, isUser: false, phrase: nil, syllables: 0, chars: 0))
        }
        return items
    }

    private func decoded(_ res: IMEResult) {
        result = res
        let items = makeItems(res, limit: 64)
        candItems = items
        topBar.setCandidates(items, resetScroll: true)
        if let g = candGrid { g.setItems(makeItems(res, limit: 160)) }
    }

    private func select(_ item: CandItem) {
        if item.assoc >= 0 { selectAssociation(item); return }
        if let phrase = item.phrase {
            clearMarked()
            resetComposingState()
            topBar.showToolbar()
            hideCandidateGrid()
            textDocumentProxy.insertText(phrase)
            return
        }
        guard let res = result, let e = engine, let pick = e.pick(with: res, index: item.index) else { return }
        if pick.isRaw { commitRaw(); return }
        let consumed = max(1, min(pick.consumed, strokes.count))
        let used = Array(strokes.prefix(consumed))
        strokes.removeFirst(consumed)
        picks.append((pick, used))
        hideCandidateGrid()
        if strokes.isEmpty {
            finalizeCommit()
        } else {
            showPreedit()
            scheduleDecode()
        }
    }

    private func smartPrefix(for text: String) -> String {
        guard settings.autoSpace == 1, let first = text.unicodeScalars.first, first.value >= 0x4E00 else { return "" }
        guard let prev = textDocumentProxy.documentContextBeforeInput?.unicodeScalars.last else { return "" }
        let v = prev.value
        let isAsciiAlnum = (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
        return isAsciiAlnum ? " " : ""
    }

    private func finalizeCommit(trailingRaw: String = "") {
        let text = pendingText() + trailingRaw
        let learned = picks.map { $0.pick }
        let tailPick: IMEPick? = trailingRaw.isEmpty ? learned.last : nil
        clearMarked()
        textDocumentProxy.insertText(smartPrefix(for: text) + text)
        engine?.commit(learned)
        lastCommit = (text, CACurrentMediaTime())
        prevWasCJK = (text.unicodeScalars.last?.value ?? 0) >= 0x4E00
        strokes.removeAll(keepingCapacity: true)
        picks.removeAll(keepingCapacity: true)
        result = nil
        candItems = []
        lastMarked = ""
        generation = engine?.bumpGeneration() ?? 0
        topBar.showToolbar()
        hideCandidateGrid()
        flushUserData(delayed: true)
        lastEdit = CACurrentMediaTime()
        if let tp = tailPick { requestAssociation(tp) }
    }

    /// Commits the typed letters as-is (Return key, mode switches, hiding the keyboard).
    private func commitRaw() {
        let raw = pendingText() + String(typedLetters().map { Character(UnicodeScalar(UInt8($0))) })
        clearMarked()
        if !raw.isEmpty { textDocumentProxy.insertText(raw) }
        resetComposingState()
        topBar.showToolbar()
        hideCandidateGrid()
        lastCommit = nil
    }

    private func flushComposingAsRaw() { if composing { commitRaw() } }

    /// Commits the first candidate (space / punctuation while composing). Input the candidate does not cover is
    /// committed as typed; everything that was picked still feeds the learner.
    private func commitFirstCandidate() {
        guard let first = candItems.first(where: { $0.phrase == nil }) ?? candItems.first, result != nil else {
            commitRaw()
            return
        }
        if first.phrase != nil { select(first); return }
        guard let res = result, let e = engine, let pick = e.pick(with: res, index: first.index) else { commitRaw(); return }
        if pick.isRaw { commitRaw(); return }
        let consumed = max(1, min(pick.consumed, strokes.count))
        let used = Array(strokes.prefix(consumed))
        strokes.removeFirst(consumed)
        picks.append((pick, used))
        let rest = String(typedLetters().filter { $0 != 39 }.map { Character(UnicodeScalar(UInt8($0))) })
        finalizeCommit(trailingRaw: rest)
    }

    // MARK: KeyboardCanvasDelegate

    func canvasKeyDown(_ action: KeyAction) {
        haptics.tap()
        if !warmed { warmed = true; clicker.warmUp() }
        switch action {
        case .backspace: clicker.play(.delete)
        case .space: clicker.play(.space)
        default: clicker.play(.key)
        }
    }

    func canvasLetter(_ ch: UInt8, stroke: IMEKeyStroke, uppercase: Bool) {
        dismissAssociation(showToolbar: false)
        lastEdit = CACurrentMediaTime()
        lastSpaceTime = 0
        let chinese = !englishMode && layout == .letters
        if chinese && !uppercase {
            if strokes.count >= 40 { undoStroke = false; undoDirectCount = 0; return }
            hideUserMenu()
            var s = stroke
            if s.n == 0 { s = IMEKeyStroke(n: 1, c: (CChar(ch), 0, 0), p: (1, 0, 0)) }
            strokes.append(s)
            undoStroke = true
            undoDirectCount = 0
            showPreedit()           // optimistic inline echo in the same frame
            scheduleDecode()        // candidates follow from the background queue
            return
        }
        if composing { flushComposingAsRaw() }
        var text = String(UnicodeScalar(ch))
        if uppercase { text = text.uppercased() }
        // Only consult the host (an IPC round trip) right after we ourselves committed Chinese text.
        if settings.autoSpace == 1, prevWasCJK,
           let prev = textDocumentProxy.documentContextBeforeInput?.unicodeScalars.last, prev.value >= 0x4E00, prev.value <= 0x9FFF {
            text = " " + text
        }
        prevWasCJK = false
        undoStroke = false
        undoDirectCount = text.count
        undoShift = shift
        textDocumentProxy.insertText(text)
        engine?.resetContext()
        lastCommit = nil
        if shift == .on { shift = .off; canvas.setShift(.off) }
        autoCapitalizeIfNeeded(fromLetter: true)
    }

    func canvasInsert(_ text: String) {
        dismissAssociation()
        lastEdit = CACurrentMediaTime()
        if composing { commitFirstCandidate() }
        insertSymbolText(text)
    }

    private func insertSymbolText(_ text: String) {
        prevWasCJK = false
        lastSpaceTime = 0
        lastCommit = nil
        textDocumentProxy.insertText(text)
        if PanelData.pairs.contains(text) { textDocumentProxy.adjustTextPosition(byCharacterOffset: -1) }
        engine?.resetContext()
    }

    func canvasSpace() {
        dismissAssociation()
        lastEdit = CACurrentMediaTime()
        if composing {
            commitFirstCandidate()
            lastSpaceTime = 0
            return
        }
        let now = CACurrentMediaTime()
        if settings.doubleSpacePeriod, now - lastSpaceTime < 0.4, let before = textDocumentProxy.documentContextBeforeInput, before.hasSuffix(" "),
           before.count >= 2 {
            let chars = Array(before)
            let prev = chars[chars.count - 2]
            let punct: Set<Character> = ["。", ".", "，", ",", "！", "!", "？", "?", " ", "；", ";", "："]
            if !punct.contains(prev) {
                textDocumentProxy.deleteBackward()
                let ascii = prev.isASCII && (prev.isLetter || prev.isNumber)
                textDocumentProxy.insertText(ascii ? "." : "。")
                if ascii && englishMode { textDocumentProxy.insertText(" ") }
                lastSpaceTime = 0
                return
            }
        }
        prevWasCJK = false
        textDocumentProxy.insertText(" ")
        lastSpaceTime = now
        lastCommit = nil
        if shift == .on { shift = .off; canvas.setShift(.off) }
        autoCapitalizeIfNeeded()
    }

    func canvasReturn() {
        dismissAssociation()
        lastEdit = CACurrentMediaTime()
        if composing { commitRaw(); return }
        lastSpaceTime = 0
        lastCommit = nil
        textDocumentProxy.insertText("\n")
        engine?.resetContext()
        autoCapitalizeIfNeeded()
    }

    func canvasShift() {
        let now = CACurrentMediaTime()
        switch shift {
        case .off:
            shift = .on
        case .on:
            shift = (now - lastShiftTap < 0.35) ? .locked : .off
        case .locked:
            shift = .off
        }
        lastShiftTap = now
        canvas.setShift(shift)
    }

    func canvasBackspaceStep(repeatCount: Int) {
        dismissAssociation()
        lastEdit = CACurrentMediaTime()
        lastSpaceTime = 0
        if composing {
            if !strokes.isEmpty {
                strokes.removeLast()
            } else if let last = picks.popLast() {
                strokes = last.strokes
                if !strokes.isEmpty { strokes.removeLast() }
            }
            if composing {
                showPreedit()
                if strokes.isEmpty { candItems = []; result = nil; generation = engine?.bumpGeneration() ?? 0; topBar.showToolbar(); hideCandidateGrid() }
                else { scheduleDecode() }
            } else {
                clearComposing()
            }
            return
        }
        // refund the learning of a word that is deleted right after it was committed
        if repeatCount == 0, let lc = lastCommit, CACurrentMediaTime() - lc.time < 6 {
            let before = textDocumentProxy.documentContextBeforeInput ?? ""
            if before.hasSuffix(lc.text) { engine?.rollbackLastCommit() }
            lastCommit = nil
        }
        if repeatCount >= 14 {
            let before = Array(textDocumentProxy.documentContextBeforeInput ?? "")
            var n = 0
            var i = before.count - 1
            while i >= 0 && n < 8 {
                let c = before[i]
                if n > 0 && (c == " " || c == "\n" || "，。！？,.!?；;：:".contains(c)) { break }
                n += 1
                i -= 1
                if c.unicodeScalars.first.map({ $0.value >= 0x4E00 }) == true && n >= 2 { break }
            }
            for _ in 0..<max(n, 1) { textDocumentProxy.deleteBackward() }
        } else {
            textDocumentProxy.deleteBackward()
        }
    }

    func canvasBackspaceSwipeClear() {
        haptics.tick()
        if composing { clearComposing() }
    }

    func canvasBackspaceEnd() {}

    /// A touch-down letter turned into a swipe-up symbol: take the letter back.
    func canvasUndoLetter() {
        lastEdit = CACurrentMediaTime()
        if undoStroke {
            undoStroke = false
            if !strokes.isEmpty { strokes.removeLast() }
            if composing {
                showPreedit()
                if strokes.isEmpty {
                    candItems = []
                    result = nil
                    generation = engine?.bumpGeneration() ?? 0
                    topBar.showToolbar()
                    hideCandidateGrid()
                } else {
                    scheduleDecode()
                }
            } else {
                clearComposing()
            }
        } else if undoDirectCount > 0 {
            for _ in 0..<undoDirectCount { textDocumentProxy.deleteBackward() }
            undoDirectCount = 0
            shift = undoShift
            canvas.setShift(shift)
        }
    }

    func canvasCursorMove(by offset: Int) {
        dismissAssociation()
        if composing { flushComposingAsRaw() }
        textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
        haptics.tick()
        lastSpaceTime = 0
        lastCommit = nil
        engine?.resetContext()
    }

    func canvasAction(_ action: KeyAction) {
        dismissAssociation()
        switch action {
        case .numbers:
            if composing { flushComposingAsRaw() }
            layout = .numbers
            applySettings(initial: false)
        case .letters:
            layout = .letters
            applySettings(initial: false)
        case .symbols:
            showGrid(PanelData.symbols())
        case .emoji:
            showGrid(PanelData.emoji())
        case .separator:
            appendSeparator()
        case .cnEn:
            if composing { flushComposingAsRaw() }
            englishMode.toggle()
            shift = .off
            canvas.setShift(.off)
            engine?.resetContext()
            canvas.setEnglishMode(englishMode)
            autoCapitalizeIfNeeded()
        case .oneHandToggle:
            SettingsStore.shared.update { $0.oneHand = 0 }
        default:
            break
        }
    }

    /// 分词: an apostrophe that pins a syllable boundary ("xi'an"); ignored when it cannot apply.
    private func appendSeparator() {
        guard composing, !englishMode, let last = strokes.last, primaryLetter(last) != 39, strokes.count < 40 else { return }
        strokes.append(IMEKeyStroke(n: 1, c: (39, 0, 0), p: (1, 0, 0)))
        lastEdit = CACurrentMediaTime()
        showPreedit()
        scheduleDecode()
    }

    func canvasGlobeDown(_ view: UIView, event: UIEvent?) {
        if let e = event { handleInputModeList(from: view, with: e) } else { advanceToNextInputMode() }
    }

    func canvasLetterPrior(_ out: UnsafeMutablePointer<Float>) -> Bool {
        guard composing, !strokes.isEmpty, let e = engine else { return false }
        let letters = typedLetters()
        letters.withUnsafeBufferPointer {
            e.nextLetterPriorLetters($0.baseAddress!, count: letters.count, scheme: settings.scheme, out: out)
        }
        return true
    }

    func canvasCurrentScheme() -> Int { settings.scheme }
}

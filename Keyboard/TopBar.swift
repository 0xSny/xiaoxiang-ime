import UIKit

/// Native scroll view with instant touch delivery (`delaysContentTouches` off). Taps are resolved in
/// `touchesEnded` only when no pan began, so a tap selects immediately and a drag scrolls with the system's own
/// inertia and frame pacing (ProMotion aware) instead of a hand-rolled display link.
final class TapScrollView: UIScrollView {
    var onTouchDown: ((CGPoint) -> Void)?
    var onTap: ((CGPoint) -> Void)?
    var onTouchEnd: (() -> Void)?
    var onLongPress: ((CGPoint) -> Void)?
    var longPressDelay: TimeInterval = 0.45

    private var longTimer: DispatchWorkItem?
    private var longFired = false
    private var wasMoving = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        delaysContentTouches = false
        canCancelContentTouches = true
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        isDirectionalLockEnabled = true
        contentInsetAdjustmentBehavior = .never
        decelerationRate = .normal
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        guard let t = touches.first else { return }
        let p = t.location(in: self)
        longFired = false
        wasMoving = isDecelerating          // touching a moving list just stops it
        longTimer?.cancel()
        if !wasMoving { onTouchDown?(p) }
        if onLongPress != nil && !wasMoving {
            let work = DispatchWorkItem { [weak self] in
                guard let self = self, !self.isDragging else { return }
                self.longFired = true
                self.onTouchEnd?()
                self.onLongPress?(p)
            }
            longTimer = work
            DispatchQueue.main.asyncAfter(deadline: .now() + longPressDelay, execute: work)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        longTimer?.cancel()
        onTouchEnd?()
        guard let t = touches.first, !longFired, !wasMoving, !isDragging else { return }
        onTap?(t.location(in: self))
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        longTimer?.cancel()
        onTouchEnd?()
    }
}

/// CJK glyphs are monospaced, so their width is plain arithmetic; only mixed text is measured.
enum TextMetrics {
    static func width(_ s: String, font: UIFont) -> CGFloat {
        var count = 0
        for u in s.unicodeScalars {
            if u.value < 0x2E80 { return (s as NSString).size(withAttributes: [.font: font]).width }
            count += 1
        }
        return CGFloat(count) * font.pointSize
    }
}

struct CandItem {
    var text: String
    var index: Int          // index inside the engine result, -1 for synthetic items (phrases)
    var isUser: Bool
    var phrase: String?     // set for custom phrase candidates
    var syllables: Int
    var chars: Int
    var assoc: Int = -1     // >= 0: index inside the association result (next-word suggestion)
}

enum ToolbarItem: Int { case settings = 0, phrases, emoji, symbols }

/// Fixed-height top row. Idle: toolbar icons (+ clipboard capsule). Composing: candidate strip (native scrolling).
final class TopBarView: UIView, UIScrollViewDelegate {
    var onSelect: ((CandItem) -> Void)?
    var onExpand: (() -> Void)?
    var onLongPress: ((CandItem, CGRect) -> Void)?
    var onToolbar: ((ToolbarItem) -> Void)?
    var onCapsule: (() -> Void)?
    var onCapsuleClose: (() -> Void)?

    private(set) var items: [CandItem] = []
    private var xs: [CGFloat] = [0]       // cumulative boundaries; item i spans xs[i]..<xs[i+1]
    private var theme = Theme.light
    private var composing = false
    private let strip = TapScrollView()
    private var scale: CGFloat = 3

    private var textPool: [CATextLayer] = []
    private var sepPool: [CALayer] = []
    private var slotItem: [Int] = []          // which candidate each pooled layer currently shows
    private var shownRange: Range<Int> = 0..<0
    private let slotCap = 32

    private var iconLayers: [CALayer] = []
    private let expandIcon = CALayer()
    private let capsule = CALayer()
    private let capsuleText = CATextLayer()
    private let capsuleClose = CALayer()
    private var capsuleVisible = false

    private var downPoint: CGPoint = .zero
    private let expandWidth: CGFloat = 42
    private let fontSize: CGFloat = 19

    private let iconNames = ["gearshape", "text.quote", "face.smiling", "ellipsis.rectangle"]

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = false
        backgroundColor = .clear
        clipsToBounds = true
        for _ in 0..<4 { let l = CALayer(); l.actions = ["contents": NSNull(), "frame": NSNull(), "position": NSNull(), "bounds": NSNull()]; iconLayers.append(l); layer.addSublayer(l) }
        for l in [expandIcon, capsule, capsuleClose] { l.actions = ["contents": NSNull(), "frame": NSNull(), "position": NSNull(), "bounds": NSNull(), "backgroundColor": NSNull(), "hidden": NSNull()]; layer.addSublayer(l) }
        capsuleText.alignmentMode = .center
        capsuleText.actions = ["string": NSNull(), "frame": NSNull(), "position": NSNull(), "bounds": NSNull(), "hidden": NSNull()]
        layer.addSublayer(capsuleText)
        capsule.cornerRadius = 14
        capsule.cornerCurve = .continuous

        strip.alwaysBounceHorizontal = true
        strip.alwaysBounceVertical = false
        strip.delegate = self
        strip.isHidden = true
        strip.onTap = { [weak self] p in self?.stripTapped(p.x) }
        strip.onLongPress = { [weak self] p in self?.stripLongPressed(p.x) }
        addSubview(strip)
        showToolbar()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: state

    func apply(theme t: Theme) {
        theme = t
        withoutAnimation {
            capsule.backgroundColor = t.accent.withAlphaComponent(0.14).cgColor
            capsuleText.foregroundColor = t.accent.cgColor
            refreshIcons()
            invalidateSlots()
        }
        updateVisible()
    }

    func setCapsule(visible: Bool, title: String = "粘贴") {
        capsuleVisible = visible
        withoutAnimation {
            capsuleText.string = NSAttributedString(string: title, attributes: [.font: UIFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: theme.accent])
            layoutFixed()
        }
    }

    func showToolbar() {
        composing = false
        items = []
        strip.isHidden = true
        strip.setContentOffset(.zero, animated: false)
        withoutAnimation { layoutFixed() }
    }

    func setCandidates(_ list: [CandItem], resetScroll: Bool) {
        composing = true
        items = list
        xs = [0]
        xs.reserveCapacity(list.count + 1)
        let font = UIFont.systemFont(ofSize: fontSize)
        for it in list {
            let w = TextMetrics.width(it.text, font: font)
            xs.append(xs[xs.count - 1] + max(46, ceil(w) + 28))
        }
        withoutAnimation {
            invalidateSlots()
            strip.isHidden = false
            strip.contentSize = CGSize(width: xs[xs.count - 1], height: bounds.height)
            layoutFixed()
        }
        if resetScroll {
            strip.setContentOffset(.zero, animated: false)
        } else {
            let maxX = max(0, strip.contentSize.width - strip.bounds.width)
            if strip.contentOffset.x > maxX { strip.setContentOffset(CGPoint(x: maxX, y: 0), animated: false) }
        }
        updateVisible()
    }

    // MARK: layout

    override func layoutSubviews() {
        super.layoutSubviews()
        scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3
        let viewport = max(bounds.width - expandWidth, 1)
        strip.frame = CGRect(x: 0, y: 0, width: viewport, height: bounds.height)
        if composing { strip.contentSize = CGSize(width: xs[xs.count - 1], height: bounds.height) }
        withoutAnimation { layoutFixed() }
        updateVisible()
    }

    private func icon(_ name: String, pt: CGFloat, color: UIColor) -> CGImage? {
        let cfg = UIImage.SymbolConfiguration(pointSize: pt, weight: .regular)
        guard let img = UIImage(systemName: name, withConfiguration: cfg)?.withTintColor(color, renderingMode: .alwaysOriginal) else { return nil }
        let f = UIGraphicsImageRendererFormat(); f.scale = scale; f.opaque = false
        return UIGraphicsImageRenderer(size: img.size, format: f).image { _ in img.draw(at: .zero) }.cgImage
    }

    private func refreshIcons() {
        for (i, l) in iconLayers.enumerated() {
            l.contentsScale = scale
            l.contents = icon(iconNames[i], pt: 19, color: theme.toolbarIcon)
            l.contentsGravity = .center
        }
        expandIcon.contentsScale = scale
        expandIcon.contents = icon("chevron.down", pt: 16, color: theme.toolbarIcon)
        expandIcon.contentsGravity = .center
        capsuleClose.contentsScale = scale
        capsuleClose.contents = icon("xmark", pt: 9, color: theme.accent)
        capsuleClose.contentsGravity = .center
        capsuleText.contentsScale = scale
    }

    private func layoutFixed() {
        let h = bounds.height, w = bounds.width
        for (i, l) in iconLayers.enumerated() {
            l.isHidden = composing
            l.frame = CGRect(x: 6 + CGFloat(i) * 46, y: 0, width: 44, height: h)
        }
        expandIcon.isHidden = !composing
        expandIcon.frame = CGRect(x: w - expandWidth, y: 0, width: expandWidth, height: h)
        let showCap = capsuleVisible && !composing
        capsule.isHidden = !showCap
        capsuleText.isHidden = !showCap
        capsuleClose.isHidden = !showCap
        let cw: CGFloat = 86
        capsule.frame = CGRect(x: w - cw - 10, y: (h - 28) / 2, width: cw, height: 28)
        capsuleText.frame = CGRect(x: capsule.frame.minX, y: capsule.frame.minY + 4.5, width: cw - 20, height: 20)
        capsuleClose.frame = CGRect(x: capsule.frame.maxX - 24, y: capsule.frame.minY, width: 24, height: 28)
        if iconLayers.first?.contents == nil { refreshIcons() }
    }

    // MARK: candidate layers (windowed, stable slots)

    private func firstVisible(_ x: CGFloat) -> Int {
        var lo = 0, hi = items.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if xs[mid + 1] <= x { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    private func invalidateSlots() {
        slotItem = [Int](repeating: -1, count: textPool.count)
        shownRange = 0..<0
        for l in textPool { l.isHidden = true }
        for l in sepPool { l.isHidden = true }
    }

    private func ensurePool() {
        guard textPool.isEmpty else { return }
        for _ in 0..<slotCap {
            let t = CATextLayer()
            t.alignmentMode = .center
            t.contentsScale = scale
            t.isHidden = true
            t.actions = ["string": NSNull(), "contents": NSNull(), "opacity": NSNull(), "frame": NSNull(), "position": NSNull(), "bounds": NSNull(), "hidden": NSNull()]
            strip.layer.addSublayer(t)
            textPool.append(t)
            let sp = CALayer()
            sp.isHidden = true
            sp.actions = ["frame": NSNull(), "position": NSNull(), "bounds": NSNull(), "hidden": NSNull(), "backgroundColor": NSNull()]
            strip.layer.addSublayer(sp)
            sepPool.append(sp)
            slotItem.append(-1)
        }
    }

    /// Candidate layers live in content coordinates and are only (re)assigned when the visible window crosses an
    /// item boundary: UIScrollView does the scrolling itself, a new item costs one text render, nothing else.
    private func updateVisible() {
        guard composing, !items.isEmpty else { return }
        let viewport = max(bounds.width - expandWidth, 0)
        let off = strip.contentOffset.x
        let margin: CGFloat = 180
        let first = firstVisible(max(0, off - margin))
        var last = first
        while last < items.count && xs[last] < off + viewport + margin { last += 1 }
        if last - first > slotCap { last = first + slotCap }
        let range = first..<last
        if range == shownRange { return }
        shownRange = range
        withoutAnimation { assignSlots(range) }
    }

    private func assignSlots(_ range: Range<Int>) {
        ensurePool()
        let h = bounds.height
        for slot in 0..<slotCap where slotItem[slot] >= 0 && !range.contains(slotItem[slot]) {
            textPool[slot].isHidden = true
            sepPool[slot].isHidden = true
            slotItem[slot] = -1
        }
        let font = UIFont.systemFont(ofSize: fontSize)
        let medium = UIFont.systemFont(ofSize: fontSize, weight: .medium)
        for i in range {
            let slot = i % slotCap
            if slotItem[slot] == i { continue }
            slotItem[slot] = i
            let it = items[i]
            let isFirst = (i == 0)
            let t = textPool[slot]
            t.contentsScale = scale
            t.string = NSAttributedString(string: it.text, attributes: [.font: isFirst ? medium : font,
                                                                         .foregroundColor: isFirst ? theme.accent : theme.candidateText])
            t.frame = CGRect(x: xs[i], y: (h - 24) / 2, width: xs[i + 1] - xs[i], height: 24)
            t.isHidden = false
            let sp = sepPool[slot]
            sp.backgroundColor = theme.separator.cgColor
            sp.frame = CGRect(x: xs[i + 1] - 0.5, y: h * 0.28, width: 1 / scale, height: h * 0.44)
            sp.isHidden = false
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { updateVisible() }

    // MARK: taps (hot areas tile the whole strip; separators are purely visual)

    private func stripTapped(_ x: CGFloat) {
        let idx = firstVisible(x)
        if idx < items.count { onSelect?(items[idx]) }
    }

    private func stripLongPressed(_ x: CGFloat) {
        let idx = firstVisible(x)
        guard idx < items.count, items[idx].isUser, items[idx].index >= 0 else { return }
        let r = CGRect(x: xs[idx] - strip.contentOffset.x, y: 0, width: xs[idx + 1] - xs[idx], height: bounds.height)
        onLongPress?(items[idx], r)
    }

    // MARK: touches outside the strip (expand arrow, toolbar, clipboard capsule)

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        downPoint = t.location(in: self)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        let p = t.location(in: self)
        if composing {
            if p.x >= bounds.width - expandWidth && downPoint.x >= bounds.width - expandWidth { onExpand?() }
            return
        }
        if capsuleVisible, capsule.frame.contains(p) {
            if p.x > capsule.frame.maxX - 26 { onCapsuleClose?() } else { onCapsule?() }
            return
        }
        let idx = Int((p.x - 6) / 46)
        if idx >= 0 && idx < 4 && p.x < 6 + 4 * 46, let item = ToolbarItem(rawValue: idx) { onToolbar?(item) }
    }
}

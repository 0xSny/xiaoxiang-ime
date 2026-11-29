import UIKit

// MARK: - Grid panel (symbols / emoji / phrases)

struct GridCategory {
    var title: String
    var items: [String]
    var columns: Int
    var fontSize: CGFloat
    var cellHeight: CGFloat
}

enum PanelData {
    static let cnPunct = ["，", "。", "？", "！", "、", "：", "；", "“”", "‘’", "（）", "《》", "「」", "『』", "【】", "〈〉", "〔〕", "…", "——", "～", "·",
                          "￥", "＠", "＃", "％", "＆", "＊", "＋", "－", "＝", "／", "｜", "•", "※", "§", "¶", "‖"]
    static let enPunct = [",", ".", "?", "!", "'", "\"", ":", ";", "()", "[]", "{}", "<>", "/", "\\", "|", "@", "#", "$", "%", "^",
                          "&", "*", "-", "_", "+", "=", "~", "`", "…", "·"]
    static let math = ["+", "−", "×", "÷", "=", "≠", "≈", "±", "<", ">", "≤", "≥", "∞", "%", "‰", "√", "π", "°", "∑", "∏", "²", "³", "½", "¼", "¾", "∠", "∥", "⊥"]
    static let money = ["¥", "$", "€", "£", "₩", "¢", "฿", "₹", "₽", ":", "℃", "℉", "年", "月", "日", "时", "分", "秒", "AM", "PM", "星期", "元", "角", "分"]
    static let arrows = ["←", "→", "↑", "↓", "↖", "↗", "↘", "↙", "★", "☆", "○", "●", "◎", "◇", "◆", "□", "■", "△", "▲", "▽", "▼", "♀", "♂", "✓", "✗", "©", "®", "™"]
    static let pairs: Set<String> = ["“”", "‘’", "（）", "《》", "「」", "『』", "【】", "〈〉", "〔〕", "()", "[]", "{}", "<>", "\"\""]

    static let emojiFaces = "😀😃😄😁😆😅😂🤣😊😇🙂😉😍🥰😘😋😛😜🤪🤔🤨😐😑😶🙄😏😴😌😔😪🤤😷🤒🥵🥶🤯😎🤓😕😟🙁😮😲😳🥺😢😭😤😠😡😱😨😰🤗🤭🤫😈".map { String($0) }
    static let emojiHands = ["👍", "👎", "👌", "✌️", "🤞", "🤟", "🤘", "👈", "👉", "👆", "👇", "✋", "👋", "🙏", "👏", "🙌", "🤝", "💪", "❤️", "🧡", "💛", "💚", "💙", "💜", "🖤", "💔", "💕", "💯"]
    static let emojiAnimals = ["🐶", "🐱", "🐭", "🐹", "🐰", "🦊", "🐻", "🐼", "🐨", "🐯", "🦁", "🐮", "🐷", "🐸", "🐵", "🐔", "🐧", "🐦", "🦆", "🦉", "🐴", "🦄", "🐝", "🦋", "🐌", "🐢", "🐍", "🐙", "🐠", "🐬", "🐳"]
    static let emojiFood = ["🍎", "🍐", "🍊", "🍋", "🍌", "🍉", "🍇", "🍓", "🍒", "🍑", "🍍", "🥝", "🍅", "🥑", "🌽", "🥕", "🍞", "🧀", "🍗", "🍔", "🍟", "🍕", "🌭", "🍜", "🍣", "🍦", "🍰", "🎂", "🍩", "🍪", "☕", "🍺", "🍷"]
    static let emojiMisc = ["🔥", "✨", "⭐", "🌟", "💥", "🎉", "🎁", "🎈", "🏆", "⚽", "🏀", "🎮", "🎵", "🎤", "📱", "💻", "📷", "🚗", "✈️", "🏠", "🌈", "☀️", "🌙", "⛅", "❄️", "💧", "🌹", "🌸"]

    static func symbols() -> [GridCategory] {
        [GridCategory(title: "中文", items: cnPunct, columns: 6, fontSize: 22, cellHeight: 44),
         GridCategory(title: "英文", items: enPunct, columns: 6, fontSize: 22, cellHeight: 44),
         GridCategory(title: "数学", items: math, columns: 6, fontSize: 22, cellHeight: 44),
         GridCategory(title: "货币时间", items: money, columns: 6, fontSize: 20, cellHeight: 44),
         GridCategory(title: "箭头", items: arrows, columns: 6, fontSize: 22, cellHeight: 44)]
    }

    static func emoji() -> [GridCategory] {
        [GridCategory(title: "😀", items: emojiFaces, columns: 8, fontSize: 28, cellHeight: 42),
         GridCategory(title: "👍", items: emojiHands, columns: 8, fontSize: 28, cellHeight: 42),
         GridCategory(title: "🐶", items: emojiAnimals, columns: 8, fontSize: 28, cellHeight: 42),
         GridCategory(title: "🍎", items: emojiFood, columns: 8, fontSize: 28, cellHeight: 42),
         GridCategory(title: "🎉", items: emojiMisc, columns: 8, fontSize: 28, cellHeight: 42)]
    }
}

private let textLayerActions: [String: CAAction] = [
    "string": NSNull(), "contents": NSNull(), "opacity": NSNull(), "frame": NSNull(),
    "position": NSNull(), "bounds": NSNull(), "hidden": NSNull(), "backgroundColor": NSNull()]

/// Symbols / emoji / phrases. All cells are laid out once in content coordinates inside a native scroll view,
/// so scrolling costs nothing per frame; a category switch re-creates the (few dozen) cell layers once.
final class GridPanelView: UIView {
    var onInsert: ((String) -> Void)?
    var onBack: (() -> Void)?
    var onDelete: (() -> Void)?

    private var cats: [GridCategory] = []
    private var current = 0
    private var emptyHint: String?
    private var theme = Theme.light
    private let scroll = TapScrollView()
    private var cellLayers: [CATextLayer] = []
    private let tabBar = CALayer()
    private var tabLayers: [CATextLayer] = []
    private let tabIndicator = CALayer()
    private let backLayer = CATextLayer()
    private let deleteLayer = CALayer()
    private let hintLayer = CATextLayer()
    private let flash = CALayer()
    private var scale: CGFloat = 3
    private let barH: CGFloat = 40
    private var builtWidth: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        isMultipleTouchEnabled = false
        for l in [tabBar, tabIndicator, deleteLayer, flash] { l.actions = ["frame": NSNull(), "position": NSNull(), "bounds": NSNull(), "backgroundColor": NSNull(), "hidden": NSNull(), "contents": NSNull()] }
        flash.cornerRadius = 8
        flash.isHidden = true
        scroll.alwaysBounceVertical = true
        scroll.alwaysBounceHorizontal = false
        scroll.layer.addSublayer(flash)
        scroll.onTouchDown = { [weak self] p in self?.showFlash(at: p) }
        scroll.onTouchEnd = { [weak self] in self?.hideFlash() }
        scroll.onTap = { [weak self] p in self?.tapped(p) }
        addSubview(scroll)
        layer.addSublayer(tabBar)
        layer.addSublayer(tabIndicator)
        for t in [backLayer, hintLayer] { t.alignmentMode = .center; t.actions = textLayerActions }
        layer.addSublayer(backLayer)
        layer.addSublayer(deleteLayer)
        layer.addSublayer(hintLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func setCategories(_ c: [GridCategory], emptyHint: String? = nil, selected: Int = 0) {
        cats = c
        current = min(max(selected, 0), max(c.count - 1, 0))
        self.emptyHint = emptyHint
        builtWidth = 0
        scroll.setContentOffset(.zero, animated: false)
        withoutAnimation { rebuildTabs(); relayout() }
    }

    func apply(theme t: Theme) {
        theme = t
        builtWidth = 0
        withoutAnimation { rebuildTabs(); relayout() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3
        withoutAnimation { relayout() }
    }

    private func rebuildTabs() {
        for l in tabLayers { l.removeFromSuperlayer() }
        tabLayers.removeAll()
        for _ in cats {
            let t = CATextLayer()
            t.alignmentMode = .center
            t.contentsScale = scale
            t.actions = textLayerActions
            tabLayers.append(t)
            layer.addSublayer(t)
        }
    }

    private func currentCategory() -> GridCategory? { cats.indices.contains(current) ? cats[current] : nil }

    private func relayout() {
        guard bounds.width > 1 else { return }
        backgroundColor = theme.panel
        let w = bounds.width, h = bounds.height
        scroll.frame = CGRect(x: 0, y: 0, width: w, height: max(h - barH, 1))
        tabBar.frame = CGRect(x: 0, y: h - barH, width: w, height: barH)
        tabBar.backgroundColor = theme.functionKey.withAlphaComponent(theme.isDark ? 0.5 : 0.55).cgColor
        let backW: CGFloat = 60, delW: CGFloat = 56
        backLayer.contentsScale = scale
        backLayer.string = NSAttributedString(string: "返回", attributes: [.font: UIFont.systemFont(ofSize: 15, weight: .medium), .foregroundColor: theme.text])
        backLayer.frame = CGRect(x: 0, y: h - barH + 10, width: backW, height: 22)
        deleteLayer.contentsScale = scale
        deleteLayer.contentsGravity = .center
        let cfg = UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)
        if let img = UIImage(systemName: "delete.left", withConfiguration: cfg)?.withTintColor(theme.text, renderingMode: .alwaysOriginal) {
            let f = UIGraphicsImageRendererFormat(); f.scale = scale
            deleteLayer.contents = UIGraphicsImageRenderer(size: img.size, format: f).image { _ in img.draw(at: .zero) }.cgImage
        }
        deleteLayer.frame = CGRect(x: w - delW, y: h - barH, width: delW, height: barH)
        let tabsW = w - backW - delW
        let n = max(cats.count, 1)
        let tw = tabsW / CGFloat(n)
        for (i, t) in tabLayers.enumerated() {
            let sel = i == current
            t.string = NSAttributedString(string: cats[i].title, attributes: [.font: UIFont.systemFont(ofSize: 15, weight: sel ? .semibold : .regular), .foregroundColor: sel ? theme.accent : theme.text.withAlphaComponent(0.65)])
            t.frame = CGRect(x: backW + CGFloat(i) * tw, y: h - barH + 10, width: tw, height: 22)
        }
        tabIndicator.backgroundColor = theme.accent.cgColor
        tabIndicator.frame = CGRect(x: backW + CGFloat(current) * tw + tw * 0.3, y: h - 3, width: tw * 0.4, height: 2)
        tabIndicator.isHidden = cats.isEmpty
        if currentCategory() == nil {
            hintLayer.isHidden = emptyHint == nil
            hintLayer.contentsScale = scale
            hintLayer.string = NSAttributedString(string: emptyHint ?? "", attributes: [.font: UIFont.systemFont(ofSize: 15), .foregroundColor: theme.text.withAlphaComponent(0.6)])
            hintLayer.frame = CGRect(x: 20, y: h / 2 - 30, width: w - 40, height: 20)
        } else {
            hintLayer.isHidden = true
        }
        if builtWidth != w { rebuildCells() }
    }

    private func rebuildCells() {
        builtWidth = bounds.width
        for l in cellLayers { l.removeFromSuperlayer() }
        cellLayers.removeAll(keepingCapacity: true)
        guard let c = currentCategory() else { scroll.contentSize = .zero; return }
        let w = bounds.width
        let cw = w / CGFloat(c.columns)
        let rows = (c.items.count + c.columns - 1) / c.columns
        scroll.contentSize = CGSize(width: w, height: CGFloat(rows) * c.cellHeight)
        let font = UIFont.systemFont(ofSize: c.fontSize)
        let lh = c.fontSize * 1.3
        for (idx, item) in c.items.enumerated() {
            let t = CATextLayer()
            t.alignmentMode = .center
            t.contentsScale = scale
            t.actions = textLayerActions
            var label = item
            if c.columns <= 2 && label.count > 14 { label = String(label.prefix(13)) + "…" }
            t.string = NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: theme.text])
            let row = idx / c.columns, col = idx % c.columns
            t.frame = CGRect(x: CGFloat(col) * cw, y: CGFloat(row) * c.cellHeight + (c.cellHeight - lh) / 2, width: cw, height: lh)
            scroll.layer.addSublayer(t)
            cellLayers.append(t)
        }
    }

    private func cellIndex(at p: CGPoint) -> Int {
        guard let c = currentCategory(), p.y >= 0 else { return -1 }
        let cw = bounds.width / CGFloat(c.columns)
        let col = min(c.columns - 1, max(0, Int(p.x / cw)))
        let row = Int(p.y / c.cellHeight)
        let idx = row * c.columns + col
        return idx < c.items.count ? idx : -1
    }

    private func showFlash(at p: CGPoint) {
        guard let c = currentCategory() else { return }
        let idx = cellIndex(at: p)
        guard idx >= 0 else { return }
        let cw = bounds.width / CGFloat(c.columns)
        let row = idx / c.columns, col = idx % c.columns
        withoutAnimation {
            flash.backgroundColor = theme.functionKey.withAlphaComponent(0.6).cgColor
            flash.frame = CGRect(x: CGFloat(col) * cw + 2, y: CGFloat(row) * c.cellHeight + 2, width: cw - 4, height: c.cellHeight - 4)
            flash.isHidden = false
            flash.zPosition = -1
        }
    }

    private func hideFlash() { withoutAnimation { flash.isHidden = true } }

    private func tapped(_ p: CGPoint) {
        let idx = cellIndex(at: p)
        if idx >= 0, let c = currentCategory() { onInsert?(c.items[idx]) }
    }

    // bottom bar (outside the scroll view)
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        let p = t.location(in: self)
        guard p.y >= bounds.height - barH else { return }
        let backW: CGFloat = 60, delW: CGFloat = 56
        if p.x < backW { onBack?(); return }
        if p.x > bounds.width - delW { onDelete?(); return }
        let n = max(cats.count, 1)
        let tw = (bounds.width - backW - delW) / CGFloat(n)
        let idx = Int((p.x - backW) / tw)
        if cats.indices.contains(idx), idx != current {
            current = idx
            builtWidth = 0
            scroll.setContentOffset(.zero, animated: false)
            withoutAnimation { relayout() }
        }
    }
}

// MARK: - Expanded candidate grid

final class CandidateGridView: UIView {
    var onSelect: ((CandItem) -> Void)?

    private var all: [CandItem] = []
    private var filtered: [CandItem] = []
    private var rows: [(start: Int, end: Int, y: CGFloat)] = []
    private var widths: [CGFloat] = []
    private var filter = 0   // 0 all, 1 single char, 2, 3, 4 = 4+
    private var theme = Theme.light
    private let scroll = TapScrollView()
    private var cellLayers: [CATextLayer] = []
    private var chips: [CATextLayer] = []
    private let chipBar = CALayer()
    private let chipTitles = ["全部", "单字", "二字", "三字", "四字+"]
    private let chipH: CGFloat = 34
    private let rowH: CGFloat = 44
    private var scale: CGFloat = 3
    private var builtWidth: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        chipBar.actions = ["frame": NSNull(), "backgroundColor": NSNull(), "position": NSNull(), "bounds": NSNull()]
        layer.addSublayer(chipBar)
        for _ in chipTitles {
            let t = CATextLayer()
            t.alignmentMode = .center
            t.actions = textLayerActions
            chips.append(t)
            layer.addSublayer(t)
        }
        scroll.alwaysBounceVertical = true
        scroll.alwaysBounceHorizontal = false
        scroll.onTap = { [weak self] p in self?.tapped(p) }
        addSubview(scroll)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func apply(theme t: Theme) { theme = t; builtWidth = 0; rebuild() }

    func setItems(_ items: [CandItem]) {
        all = items
        filter = 0
        builtWidth = 0
        scroll.setContentOffset(.zero, animated: false)
        rebuild()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3
        if builtWidth != bounds.width { rebuild() }
    }

    private func rebuild() {
        guard bounds.width > 1 else { return }
        builtWidth = bounds.width
        backgroundColor = theme.panel
        filtered = all.filter { it in
            switch filter {
            case 0: return true
            case 1: return it.chars == 1
            case 2: return it.chars == 2
            case 3: return it.chars == 3
            default: return it.chars >= 4
            }
        }
        let font = UIFont.systemFont(ofSize: 20)
        let W = bounds.width
        widths = filtered.map { max(52, ceil(TextMetrics.width($0.text, font: font)) + 26) }
        rows.removeAll(keepingCapacity: true)
        var i = 0
        var y: CGFloat = 0
        while i < filtered.count {
            var j = i
            var sum: CGFloat = 0
            while j < filtered.count && (sum + widths[j] <= W || j == i) { sum += widths[j]; j += 1 }
            rows.append((i, j, y))
            // stretch the row so the hot areas tile the full width
            let extra = (W - sum) / CGFloat(j - i)
            if j < filtered.count && extra > 0 { for k in i..<j { widths[k] += extra } }
            y += rowH
            i = j
        }
        withoutAnimation {
            chipBar.frame = CGRect(x: 0, y: 0, width: W, height: chipH)
            chipBar.backgroundColor = theme.functionKey.withAlphaComponent(0.5).cgColor
            let cw = W / CGFloat(chipTitles.count)
            for (k, c) in chips.enumerated() {
                c.contentsScale = scale
                let sel = k == filter
                c.string = NSAttributedString(string: chipTitles[k], attributes: [.font: UIFont.systemFont(ofSize: 14, weight: sel ? .semibold : .regular), .foregroundColor: sel ? theme.accent : theme.text.withAlphaComponent(0.7)])
                c.frame = CGRect(x: CGFloat(k) * cw, y: 7, width: cw, height: 20)
            }
            scroll.frame = CGRect(x: 0, y: chipH, width: W, height: max(bounds.height - chipH, 1))
            scroll.contentSize = CGSize(width: W, height: y)
            for l in cellLayers { l.removeFromSuperlayer() }
            cellLayers.removeAll(keepingCapacity: true)
            for r in rows {
                var x: CGFloat = 0
                for k in r.start..<r.end {
                    let t = CATextLayer()
                    t.alignmentMode = .center
                    t.contentsScale = scale
                    t.actions = textLayerActions
                    t.string = NSAttributedString(string: filtered[k].text, attributes: [.font: font, .foregroundColor: filtered[k].isUser ? theme.accent : theme.candidateText])
                    t.frame = CGRect(x: x, y: r.y + 10, width: widths[k], height: 26)
                    scroll.layer.addSublayer(t)
                    cellLayers.append(t)
                    x += widths[k]
                }
            }
        }
    }

    private func item(at p: CGPoint) -> CandItem? {
        guard p.y >= 0, let r = rows.first(where: { p.y >= $0.y && p.y < $0.y + rowH }) else { return nil }
        var x: CGFloat = 0
        for k in r.start..<r.end {
            if p.x < x + widths[k] || k == r.end - 1 { return filtered[k] }
            x += widths[k]
        }
        return nil
    }

    private func tapped(_ p: CGPoint) {
        if let it = item(at: p) { onSelect?(it) }
    }

    // filter chips (outside the scroll view)
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        let p = t.location(in: self)
        guard p.y < chipH else { return }
        let k = min(chipTitles.count - 1, max(0, Int(p.x / (bounds.width / CGFloat(chipTitles.count)))))
        filter = k
        builtWidth = 0
        scroll.setContentOffset(.zero, animated: false)
        rebuild()
    }
}

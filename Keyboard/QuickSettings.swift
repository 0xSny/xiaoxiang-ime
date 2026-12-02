import UIKit

/// Keyboard-internal quick settings drawer. Reads and writes the settings inside the keyboard process, so it
/// works even when a self-signing tool stripped the App Group and host/keyboard sandboxes are isolated.
///
/// The keyboard-height slider is pinned to the bottom edge (outside the scrolling area): the keyboard grows
/// upwards, so a bottom-anchored slider stays under the finger while the height changes live.
final class QuickSettingsView: UIView {
    var onClose: (() -> Void)?
    var onClearLearned: (() -> Void)?
    var onImport: (() -> String)?                 // returns a status message
    var onHeightPreview: ((Double) -> Void)?      // continuous while dragging
    var onHeightCommit: ((Double) -> Void)?       // finger lifted / reset
    var diagnostics = ""

    private struct Row {
        let title: UILabel
        let control: UIView
        let width: CGFloat
        let height: CGFloat
    }
    private var rows: [Row] = []
    private var theme = Theme.light
    private let scroll = UIScrollView()
    private let status = UILabel()
    private let closeButton = UIButton(type: .system)

    private let bar = UIView()
    private let barLine = CALayer()
    private let heightTitle = UILabel()
    private let heightSlider = UISlider()
    private let heightReset = UIButton(type: .system)
    private let barHeight: CGFloat = 58

    private let scheme = UISegmentedControl(items: ["全拼", "小鹤双拼"])
    private let hint = UISegmentedControl(items: ["完整助记", "极简韵母", "盲打隐藏"])
    private let haptic = UISegmentedControl(items: ["关闭", "轻微", "清脆", "强劲"])
    private let sound = UISwitch()
    private let oneHand = UISegmentedControl(items: ["完整", "居左", "居右"])
    private let fuzzy = UISwitch()
    private let correction = UISwitch()
    private let assoc = UISwitch()
    private let clear = UIButton(type: .system)
    private let importBtn = UIButton(type: .system)
    private var clearArmed = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        scroll.alwaysBounceVertical = true
        scroll.showsVerticalScrollIndicator = false
        scroll.delaysContentTouches = false
        addSubview(scroll)
        addSubview(bar)
        bar.layer.addSublayer(barLine)

        add("输入方案", scheme, 190)
        add("双拼键面助记", hint, 230)
        add("震动力度", haptic, 230)
        add("按键音", sound, 51)
        add("单手模式", oneHand, 190)
        add("模糊音（常用组合）", fuzzy, 51)
        add("邻键纠错", correction, 51)
        add("联想词", assoc, 51)
        clear.setTitle("清空自学习词库", for: .normal)
        clear.setTitleColor(.systemRed, for: .normal)
        clear.addTarget(self, action: #selector(clearTapped), for: .touchUpInside)
        add("", clear, 150)
        importBtn.setTitle("从剪贴板导入宿主设置", for: .normal)
        importBtn.addTarget(self, action: #selector(importTapped), for: .touchUpInside)
        add("", importBtn, 190)

        closeButton.setTitle("完成", for: .normal)
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        scroll.addSubview(closeButton)
        status.font = UIFont.systemFont(ofSize: 12)
        status.numberOfLines = 4
        status.textAlignment = .center
        scroll.addSubview(status)

        for c in [scheme, hint, haptic, oneHand] as [UISegmentedControl] { c.addTarget(self, action: #selector(changed), for: .valueChanged) }
        for c in [sound, fuzzy, correction, assoc] as [UISwitch] { c.addTarget(self, action: #selector(changed), for: .valueChanged) }

        // pinned height row
        heightTitle.font = UIFont.systemFont(ofSize: 14, weight: .medium)
        heightSlider.minimumValue = 0.7
        heightSlider.maximumValue = 1.7
        heightSlider.isContinuous = true
        heightSlider.addTarget(self, action: #selector(heightMoved), for: .valueChanged)
        heightSlider.addTarget(self, action: #selector(heightReleased), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        heightReset.setTitle("默认", for: .normal)
        heightReset.addTarget(self, action: #selector(heightResetTapped), for: .touchUpInside)
        bar.addSubview(heightTitle)
        bar.addSubview(heightSlider)
        bar.addSubview(heightReset)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func add(_ title: String, _ control: UIView, _ width: CGFloat) {
        let l = UILabel()
        l.text = title
        l.font = UIFont.systemFont(ofSize: 15)
        scroll.addSubview(l)
        scroll.addSubview(control)
        rows.append(Row(title: l, control: control, width: width, height: 40))
    }

    func apply(theme t: Theme) {
        theme = t
        backgroundColor = t.panel
        bar.backgroundColor = t.panel
        barLine.backgroundColor = t.separator.cgColor
        for r in rows { r.title.textColor = t.text }
        closeButton.setTitleColor(t.accent, for: .normal)
        importBtn.setTitleColor(t.accent, for: .normal)
        heightReset.setTitleColor(t.accent, for: .normal)
        heightTitle.textColor = t.text
        status.textColor = t.subText
        for c in [scheme, hint, haptic, oneHand] as [UISegmentedControl] {
            c.overrideUserInterfaceStyle = t.isDark ? .dark : .light
        }
    }

    func reload() {
        let s = SettingsStore.shared.current
        scheme.selectedSegmentIndex = s.scheme
        hint.selectedSegmentIndex = s.hintStyle
        haptic.selectedSegmentIndex = s.haptic
        sound.isOn = s.soundOn
        oneHand.selectedSegmentIndex = s.oneHand
        fuzzy.isOn = (s.fuzzy & 0x3F) != 0
        correction.isOn = s.spatialSensitivity > 0.01
        assoc.isOn = s.association
        hint.isEnabled = s.scheme == 1
        if !heightSlider.isTracking {
            heightSlider.value = Float(s.keyboardHeight)
            updateHeightTitle(s.keyboardHeight)
        }
        clearArmed = false
        clear.setTitle("清空自学习词库", for: .normal)
        let mode = SettingsStore.shared.hasSharedContainer ? "已启用共享容器：宿主 App 与键盘设置自动同步" : "沙盒隔离模式：请在此处直接修改设置"
        status.text = diagnostics.isEmpty ? mode : mode + "\n" + diagnostics
        setNeedsLayout()
    }

    private func updateHeightTitle(_ v: Double) {
        heightTitle.text = String(format: "键盘高度 ×%.2f", v)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let W = bounds.width, H = bounds.height
        bar.frame = CGRect(x: 0, y: H - barHeight, width: W, height: barHeight)
        barLine.frame = CGRect(x: 0, y: 0, width: W, height: 1 / max(traitCollection.displayScale, 1))
        heightTitle.frame = CGRect(x: 14, y: 0, width: 112, height: barHeight)
        heightReset.frame = CGRect(x: W - 62, y: 0, width: 52, height: barHeight)
        heightSlider.frame = CGRect(x: 128, y: (barHeight - 30) / 2, width: max(W - 128 - 66, 40), height: 30)
        scroll.frame = CGRect(x: 0, y: 0, width: W, height: max(H - barHeight, 1))

        var y: CGFloat = 4
        closeButton.frame = CGRect(x: W - 70, y: y, width: 60, height: 30)
        y += 30
        for r in rows {
            if r.title.text?.isEmpty == false {
                r.title.frame = CGRect(x: 14, y: y, width: W - r.width - 34, height: r.height)
                let ch: CGFloat = r.control is UISwitch ? 31 : 30
                r.control.frame = CGRect(x: W - r.width - 14, y: y + (r.height - ch) / 2, width: r.width, height: ch)
            } else {
                r.control.frame = CGRect(x: 14, y: y, width: W - 28, height: r.height)
                (r.control as? UIButton)?.contentHorizontalAlignment = .left
            }
            y += r.height
        }
        status.frame = CGRect(x: 10, y: y + 4, width: W - 20, height: 64)
        scroll.contentSize = CGSize(width: W, height: y + 76)
    }

    @objc private func changed() {
        SettingsStore.shared.update { s in
            s.scheme = scheme.selectedSegmentIndex
            s.hintStyle = hint.selectedSegmentIndex
            s.haptic = haptic.selectedSegmentIndex
            s.soundOn = sound.isOn
            s.oneHand = oneHand.selectedSegmentIndex
            s.fuzzy = fuzzy.isOn ? (s.fuzzy == 0 ? 0b00100111111 : s.fuzzy) : 0
            s.spatialSensitivity = correction.isOn ? max(s.spatialSensitivity, 1.0) : 0
            s.association = assoc.isOn
        }
        hint.isEnabled = scheme.selectedSegmentIndex == 1
    }

    @objc private func heightMoved() {
        let v = Double(heightSlider.value)
        updateHeightTitle(v)
        onHeightPreview?(v)
    }

    @objc private func heightReleased() {
        onHeightCommit?(Double((heightSlider.value * 100).rounded() / 100))
    }

    @objc private func heightResetTapped() {
        heightSlider.value = 1.0
        updateHeightTitle(1.0)
        onHeightPreview?(1.0)
        onHeightCommit?(1.0)
    }

    @objc private func clearTapped() {
        if !clearArmed {
            clearArmed = true
            clear.setTitle("再点一次确认清空", for: .normal)
            return
        }
        clearArmed = false
        clear.setTitle("清空自学习词库", for: .normal)
        onClearLearned?()
        status.text = "自学习词库已清空"
    }

    @objc private func importTapped() {
        status.text = onImport?() ?? ""
        reload()
    }

    @objc private func closeTapped() { onClose?() }
}

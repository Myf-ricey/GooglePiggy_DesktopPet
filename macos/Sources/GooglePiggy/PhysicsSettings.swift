import AppKit

final class PhysicsSettings {
    enum Parameter: Int, CaseIterable {
        case gravity, restitution, friction, contactSoftness, rollingResistance, gripDamping

        var label: String {
            switch self {
            case .gravity: return "重力 g"
            case .restitution: return "弹性系数"
            case .friction: return "碰撞摩擦系数"
            case .contactSoftness: return "碰撞柔度"
            case .rollingResistance: return "滚动阻力"
            case .gripDamping: return "抓点转动阻尼"
            }
        }
        var limit: Double {
            switch self {
            case .gravity: return 2400
            case .restitution, .friction, .contactSoftness: return 1
            case .rollingResistance: return 0.3
            case .gripDamping: return 26
            }
        }
        var key: String { "PetPhysics." + String(describing: self) }
        var property: WritableKeyPath<PetPhysicsParameters, Double> {
            switch self {
            case .gravity: return \.gravity
            case .restitution: return \.restitution
            case .friction: return \.friction
            case .contactSoftness: return \.contactSoftness
            case .rollingResistance: return \.rollingResistance
            case .gripDamping: return \.gripDamping
            }
        }
        func display(_ value: Double) -> String {
            switch self {
            case .gravity: return String(format: "%.0f 点/秒²", value)
            case .contactSoftness: return String(format: "%.0f%%", value * 100)
            case .gripDamping: return String(format: "%.2f 秒⁻¹", value)
            default: return String(format: "%.2f", value)
            }
        }
    }

    enum AutoRightingSeconds: Int, CaseIterable {
        case wait, variation

        var legacyKey: String { "PetPhysics.autoRighting." + String(describing: self) }
        var key: String { legacyKey + "Seconds" }
        var label: String { self == .wait ? "等待时间" : "随机波动 ±" }
        var property: WritableKeyPath<PetAutoRightingSettings, Int> {
            self == .wait ? \.waitSeconds : \.variationSeconds
        }
        func bounded(_ value: Int) -> Int {
            let range = PetAutoRightingSettings.secondRange
            return min(range.upperBound, max(range.lowerBound, value))
        }
    }

    private let defaults: UserDefaults
    private let autoRightingKey = "PetPhysics.autoRighting.enabled"
    private(set) var autoRighting = PetAutoRightingSettings()
    private(set) var parameters = PetPhysicsParameters()
    var enabled: Bool {
        get { defaults.bool(forKey: "PetPhysics.enabled") }
        set { defaults.set(newValue, forKey: "PetPhysics.enabled") }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        autoRighting.enabled = defaults.bool(forKey: autoRightingKey)
        if defaults.object(forKey: "PetPhysics.compliantContacts") != nil {
            parameters.compliantContacts = defaults.bool(forKey: "PetPhysics.compliantContacts")
        }
        for field in AutoRightingSeconds.allCases {
            if let seconds = defaults.object(forKey: field.key) as? Int {
                autoRighting[keyPath: field.property] = field.bounded(seconds)
            } else if let oldMinutes = defaults.object(forKey: field.legacyKey) as? Int {
                autoRighting[keyPath: field.property] = field.bounded(max(0, min(120, oldMinutes)) * 60)
            }
        }
        for parameter in Parameter.allCases {
            if let value = defaults.object(forKey: parameter.key) as? Double, value.isFinite {
                parameters[keyPath: parameter.property] = max(0, min(parameter.limit, value))
            }
        }
    }

    func set(_ parameter: Parameter, to value: Double) {
        guard value.isFinite else { return }
        let bounded = max(0, min(parameter.limit, value))
        parameters[keyPath: parameter.property] = bounded
        defaults.set(bounded, forKey: parameter.key)
    }

    func setCompliantContacts(_ enabled: Bool) {
        parameters.compliantContacts = enabled
        defaults.set(enabled, forKey: "PetPhysics.compliantContacts")
    }

    func setAutoRightingEnabled(_ enabled: Bool) {
        autoRighting.enabled = enabled
        defaults.set(enabled, forKey: autoRightingKey)
    }

    @discardableResult
    func setAutoRightingSeconds(_ field: AutoRightingSeconds, to seconds: Int) -> Bool {
        let value = field.bounded(seconds)
        guard autoRighting[keyPath: field.property] != value else { return false }
        autoRighting[keyPath: field.property] = value
        defaults.set(value, forKey: field.key)
        return true
    }

    func reset() {
        for field in AutoRightingSeconds.allCases {
            autoRighting[keyPath: field.property] = PetAutoRightingSettings()[keyPath: field.property]
            defaults.removeObject(forKey: field.key)
            defaults.removeObject(forKey: field.legacyKey)
        }
        parameters = PetPhysicsParameters()
        defaults.removeObject(forKey: "PetPhysics.compliantContacts")
        for parameter in Parameter.allCases {
            defaults.removeObject(forKey: parameter.key)
        }
    }
}

final class PhysicsSettingsPanel: NSObject, NSTextFieldDelegate {
    private let settings: PhysicsSettings
    private var panel: NSPanel?
    private var sliders: [NSSlider] = []
    private var values: [NSTextField] = []
    private var advancedControls: [NSView] = []
    private var advancedExpanded = false
    private let collapsedHeight: CGFloat = 278
    private let advancedHeight: CGFloat = 160
    private let checkbox = NSButton(checkboxWithTitle: "开启物理属性", target: nil, action: nil)
    private let softnessCheckbox = NSButton(checkboxWithTitle: "碰撞柔度", target: nil, action: nil)
    private var helpPopover: NSPopover?
    private let autoRightingCheckbox = NSButton(checkboxWithTitle: "停稳后自动翻正", target: nil, action: nil)
    private var secondFields: [NSTextField] = []
    private var secondSteppers: [NSStepper] = []
    var onChange: (() -> Void)?
    var onAutoRightingChange: (() -> Void)?

    init(settings: PhysicsSettings) { self.settings = settings }

    func show() {
        if panel == nil { makePanel() }
        refresh()
        NSApp.activate(ignoringOtherApps: true)
        panel?.makeKeyAndOrderFront(nil)
    }

    func refresh() {
        checkbox.state = settings.enabled ? .on : .off
        softnessCheckbox.state = settings.parameters.compliantContacts ? .on : .off
        softnessCheckbox.isEnabled = settings.enabled
        autoRightingCheckbox.state = settings.autoRighting.enabled ? .on : .off
        autoRightingCheckbox.isEnabled = settings.enabled
        let canEditSeconds = settings.enabled && settings.autoRighting.enabled
        for option in PhysicsSettings.AutoRightingSeconds.allCases where secondFields.indices.contains(option.rawValue) {
            let i = option.rawValue
            let value = settings.autoRighting[keyPath: option.property]
            secondFields[i].stringValue = String(value)
            secondFields[i].isEnabled = canEditSeconds
            secondSteppers[i].integerValue = value
            secondSteppers[i].isEnabled = canEditSeconds
        }
        for parameter in PhysicsSettings.Parameter.allCases where sliders.indices.contains(parameter.rawValue) {
            let i = parameter.rawValue
            let value = settings.parameters[keyPath: parameter.property]
            sliders[i].doubleValue = value
            sliders[i].isEnabled = settings.enabled && (parameter != .contactSoftness || settings.parameters.compliantContacts)
            values[i].stringValue = parameter.display(value)
        }
    }

    private func makePanel() {
        let height = collapsedHeight
        let frame = NSRect(x: 0, y: 0, width: 448, height: height)
        let panel = NSPanel(contentRect: frame,
                            styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
        panel.title = "物理属性"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        let content = NSView(frame: frame)
        panel.contentView = content
        checkbox.frame = NSRect(x: 20, y: height - 38, width: 200, height: 22)
        checkbox.autoresizingMask = [.minYMargin]
        checkbox.target = self
        checkbox.action = #selector(toggle)
        content.addSubview(checkbox)
        for parameter in PhysicsSettings.Parameter.allCases {
            let advanced = parameter == .rollingResistance || parameter == .gripDamping
            let y = height - 72 - CGFloat(parameter.rawValue) * 32 - (advanced ? 32 : 0)
            let label: NSView
            if parameter == .contactSoftness {
                softnessCheckbox.target = self
                softnessCheckbox.action = #selector(toggleSoftness)
                label = softnessCheckbox
            } else {
                label = NSTextField(labelWithString: parameter.label)
            }
            label.frame = NSRect(x: 22, y: y, width: 112, height: 20)
            let slider = NSSlider(value: 0, minValue: 0, maxValue: parameter.limit,
                                  target: self, action: #selector(adjust(_:)))
            slider.frame = NSRect(x: 137, y: y, width: 184, height: 20)
            slider.tag = parameter.rawValue
            slider.isContinuous = true
            slider.setAccessibilityLabel(parameter.label)
            let value = NSTextField(labelWithString: "")
            value.alignment = .right
            value.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            value.frame = NSRect(x: 328, y: y, width: 98, height: 20)
            for control in [label, slider, value] as [NSView] {
                control.autoresizingMask = [.minYMargin]
                control.isHidden = advanced
                if advanced { advancedControls.append(control) }
                content.addSubview(control)
            }
            sliders.append(slider)
            values.append(value)
        }
        let disclosure = NSButton(title: "显示高级参数", target: self, action: #selector(toggleAdvanced(_:)))
        disclosure.frame = NSRect(x: 20, y: height - 202, width: 110, height: 23)
        disclosure.autoresizingMask = [.minYMargin]
        content.addSubview(disclosure)
        let help = NSButton(title: "", target: self, action: #selector(showHelp(_:)))
        help.bezelStyle = .helpButton
        help.frame = NSRect(x: 405, y: height - 202, width: 24, height: 24)
        help.autoresizingMask = [.minYMargin]
        help.isHidden = true
        help.setAccessibilityLabel("物理参数说明")
        advancedControls.append(help)
        content.addSubview(help)
        addAutoRightingControls(to: content)
        let reset = NSButton(title: "恢复默认参数", target: self, action: #selector(reset))
        reset.frame = NSRect(x: 310, y: 34, width: 120, height: 26)
        content.addSubview(reset)
        let hint = NSTextField(labelWithString: "PS：停稳后双击，让猪猪支棱起来～")
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.textColor = .secondaryLabelColor
        hint.frame = NSRect(x: 22, y: 12, width: 404, height: 16)
        content.addSubview(hint)
        panel.center()
        self.panel = panel
    }

    private func addAutoRightingControls(to content: NSView) {
        let divider = NSBox(frame: NSRect(x: 22, y: 155, width: 404, height: 1))
        divider.boxType = .separator
        divider.isHidden = true
        advancedControls.append(divider)
        content.addSubview(divider)
        autoRightingCheckbox.frame = NSRect(x: 20, y: 124, width: 220, height: 22)
        autoRightingCheckbox.target = self
        autoRightingCheckbox.action = #selector(toggleAutoRighting)
        autoRightingCheckbox.isHidden = true
        advancedControls.append(autoRightingCheckbox)
        content.addSubview(autoRightingCheckbox)

        for option in PhysicsSettings.AutoRightingSeconds.allCases {
            let x = 22 + CGFloat(option.rawValue) * 202
            let label = NSTextField(labelWithString: option.label)
            label.frame = NSRect(x: x, y: 93, width: 78, height: 20)
            let field = NSTextField(frame: NSRect(x: x + 80, y: 92, width: 43, height: 22))
            field.alignment = .right
            field.tag = option.rawValue
            field.delegate = self
            field.target = self
            field.action = #selector(commitSeconds(_:))
            field.setAccessibilityLabel(option.label + "（秒）")
            let stepper = NSStepper(frame: NSRect(x: x + 125, y: 90, width: 16, height: 25))
            stepper.minValue = Double(PetAutoRightingSettings.secondRange.lowerBound)
            stepper.maxValue = Double(PetAutoRightingSettings.secondRange.upperBound)
            stepper.increment = 1
            stepper.valueWraps = false
            stepper.tag = option.rawValue
            stepper.target = self
            stepper.action = #selector(stepSeconds(_:))
            stepper.setAccessibilityLabel(option.label + "（秒）")
            let unit = NSTextField(labelWithString: "秒")
            unit.frame = NSRect(x: x + 146, y: 93, width: 45, height: 20)
            for view in [label, field, stepper, unit] as [NSView] {
                view.isHidden = true
                advancedControls.append(view)
                content.addSubview(view)
            }
            secondFields.append(field)
            secondSteppers.append(stepper)
        }
    }

    @objc private func toggleSoftness() {
        settings.setCompliantContacts(softnessCheckbox.state == .on)
        refresh()
        onChange?()
    }

    @objc private func showHelp(_ sender: NSButton) {
        if helpPopover?.isShown == true { helpPopover?.close(); return }
        let lines = [
            "重力决定下落快慢，弹性决定回弹强弱。",
            "碰撞摩擦越高，接触越抓地，更容易把旋转变成横移。",
            "碰撞柔度越高，撞上时压得越深、手感越软糯。",
            "滚动阻力让滚动更快停下，抓点阻尼减少拖住时的摇晃。",
            "自动翻正等猪猪停稳后计时，实际等待为 0–999 秒。"
        ]
        let width: CGFloat = 294
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byCharWrapping
        paragraph.paragraphSpacing = 8
        let text = NSAttributedString(string: lines.joined(separator: "\n"), attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph,
        ])
        let height = ceil(text.boundingRect(with: NSSize(width: width, height: 1000),
                                            options: [.usesLineFragmentOrigin, .usesFontLeading]).height) + 8
        let label = NSTextField(wrappingLabelWithString: "")
        label.attributedStringValue = text
        label.frame = NSRect(x: 16, y: 12, width: width, height: height)
        let content = NSView(frame: NSRect(x: 0, y: 0, width: width + 32, height: height + 24))
        content.addSubview(label)
        let controller = NSViewController()
        controller.view = content
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.contentSize = content.frame.size
        popover.behavior = .transient
        helpPopover = popover
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxX)
    }

    @objc private func toggleAutoRighting() {
        settings.setAutoRightingEnabled(autoRightingCheckbox.state == .on)
        refresh()
        onAutoRightingChange?()
    }

    private func typedSeconds(_ text: String, option: PhysicsSettings.AutoRightingSeconds) -> Int {
        let normalized = (text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Int(normalized).map(option.bounded) ?? settings.autoRighting[keyPath: option.property]
    }

    private func setSeconds(_ option: PhysicsSettings.AutoRightingSeconds, to seconds: Int) {
        let changed = settings.setAutoRightingSeconds(option, to: seconds)
        let value = settings.autoRighting[keyPath: option.property]
        secondFields[option.rawValue].stringValue = String(value)
        secondSteppers[option.rawValue].integerValue = value
        if changed { onAutoRightingChange?() }
    }

    @objc private func commitSeconds(_ sender: NSTextField) {
        guard let option = PhysicsSettings.AutoRightingSeconds(rawValue: sender.tag) else { return }
        setSeconds(option, to: typedSeconds(sender.stringValue, option: option))
    }

    @objc private func stepSeconds(_ sender: NSStepper) {
        guard let option = PhysicsSettings.AutoRightingSeconds(rawValue: sender.tag) else { return }
        setSeconds(option, to: sender.integerValue)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        if let field = notification.object as? NSTextField { commitSeconds(field) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        let direction: Int
        switch commandSelector {
        case #selector(NSResponder.moveUp(_:)): direction = 1
        case #selector(NSResponder.moveDown(_:)): direction = -1
        default: return false
        }
        guard let option = PhysicsSettings.AutoRightingSeconds(rawValue: control.tag) else { return false }
        setSeconds(option, to: typedSeconds(textView.string, option: option) + direction)
        textView.string = String(settings.autoRighting[keyPath: option.property])
        textView.setSelectedRange(NSRange(location: 0, length: textView.string.utf16.count))
        return true
    }

    @objc private func toggleAdvanced(_ sender: NSButton) {
        guard let panel else { return }
        advancedExpanded.toggle()
        sender.title = advancedExpanded ? "隐藏高级参数" : "显示高级参数"
        if !advancedExpanded {
            panel.makeFirstResponder(nil)
            helpPopover?.close()
            advancedControls.forEach { $0.isHidden = true }
        }
        let contentHeight = collapsedHeight + (advancedExpanded ? advancedHeight : 0)
        var frame = panel.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 448, height: contentHeight))
        frame.origin = NSPoint(x: panel.frame.minX, y: panel.frame.maxY - frame.height)
        if let screen = panel.screen { frame.origin.y = max(frame.minY, screen.visibleFrame.minY) }
        panel.setFrame(frame, display: true, animate: false)
        if advancedExpanded { advancedControls.forEach { $0.isHidden = false } }
    }

    @objc private func toggle() {
        settings.enabled = checkbox.state == .on
        refresh()
        onChange?()
    }

    @objc private func adjust(_ sender: NSSlider) {
        guard let parameter = PhysicsSettings.Parameter(rawValue: sender.tag) else { return }
        settings.set(parameter, to: sender.doubleValue)
        values[sender.tag].stringValue = parameter.display(sender.doubleValue)
        onChange?()
    }

    @objc private func reset() {
        settings.reset()
        refresh()
        onAutoRightingChange?()
        onChange?()
    }
}

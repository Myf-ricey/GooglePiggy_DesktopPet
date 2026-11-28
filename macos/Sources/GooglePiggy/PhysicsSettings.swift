import AppKit

final class PhysicsSettings {
    enum Parameter: Int, CaseIterable {
        case gravity, restitution, friction, rollingResistance, gripDamping

        var label: String {
            switch self {
            case .gravity: return "重力 g"
            case .restitution: return "弹性系数"
            case .friction: return "地面摩擦系数"
            case .rollingResistance: return "滚动阻力"
            case .gripDamping: return "抓点转动阻尼"
            }
        }
        var limit: Double {
            switch self {
            case .gravity: return 2400
            case .restitution, .friction: return 1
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
            case .rollingResistance: return \.rollingResistance
            case .gripDamping: return \.gripDamping
            }
        }
        func display(_ value: Double) -> String {
            switch self {
            case .gravity: return String(format: "%.0f 点/秒²", value)
            case .gripDamping: return String(format: "%.2f 秒⁻¹", value)
            default: return String(format: "%.2f", value)
            }
        }
    }

    private let defaults: UserDefaults
    private(set) var parameters = PetPhysicsParameters()
    var enabled: Bool {
        get { defaults.bool(forKey: "PetPhysics.enabled") }
        set { defaults.set(newValue, forKey: "PetPhysics.enabled") }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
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

    func reset() {
        parameters = PetPhysicsParameters()
        for parameter in Parameter.allCases {
            defaults.removeObject(forKey: parameter.key)
        }
    }
}

final class PhysicsSettingsPanel: NSObject {
    private let settings: PhysicsSettings
    private var panel: NSPanel?
    private var sliders: [NSSlider] = []
    private var values: [NSTextField] = []
    private let checkbox = NSButton(checkboxWithTitle: "开启物理属性", target: nil, action: nil)
    var onChange: (() -> Void)?

    init(settings: PhysicsSettings) { self.settings = settings }

    func show() {
        if panel == nil { makePanel() }
        refresh()
        NSApp.activate(ignoringOtherApps: true)
        panel?.makeKeyAndOrderFront(nil)
    }

    func refresh() {
        checkbox.state = settings.enabled ? .on : .off
        for parameter in PhysicsSettings.Parameter.allCases where sliders.indices.contains(parameter.rawValue) {
            let i = parameter.rawValue
            let value = settings.parameters[keyPath: parameter.property]
            sliders[i].doubleValue = value
            sliders[i].isEnabled = settings.enabled
            values[i].stringValue = parameter.display(value)
        }
    }

    private func makePanel() {
        let height = 114 + Double(PhysicsSettings.Parameter.allCases.count) * 32
        let frame = NSRect(x: 0, y: 0, width: 448, height: height)
        let panel = NSPanel(contentRect: frame,
                            styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
        panel.title = "物理属性（实验性）"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        let content = NSView(frame: frame)
        panel.contentView = content
        checkbox.frame = NSRect(x: 20, y: height - 38, width: 200, height: 22)
        checkbox.target = self
        checkbox.action = #selector(toggle)
        content.addSubview(checkbox)
        for parameter in PhysicsSettings.Parameter.allCases {
            let y = height - 72 - Double(parameter.rawValue) * 32
            let label = NSTextField(labelWithString: parameter.label)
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
            [label, slider, value].forEach { content.addSubview($0) }
            sliders.append(slider)
            values.append(value)
        }
        let reset = NSButton(title: "恢复默认参数", target: self, action: #selector(reset))
        reset.frame = NSRect(x: 310, y: 34, width: 120, height: 26)
        content.addSubview(reset)
        let hint = NSTextField(labelWithString: "PS：双击来使猪猪支棱起来～")
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.textColor = .secondaryLabelColor
        hint.frame = NSRect(x: 22, y: 12, width: 404, height: 16)
        content.addSubview(hint)
        panel.center()
        self.panel = panel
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
        onChange?()
    }
}

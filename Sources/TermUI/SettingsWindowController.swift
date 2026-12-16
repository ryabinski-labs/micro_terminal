import AppKit
import TermCore

/// Settings window (S11, REQ-014): created on open and destroyed on close — no static
/// retention, so the controller deallocates once the last strong reference goes away
/// (SC-014-d measures exactly that).
@MainActor
public final class SettingsWindowController {
    public let window: NSWindow
    private let store: ConfigStore

    private var fontNameField: NSTextField?
    private var fontSizeField: NSTextField?
    private var themePopup: NSPopUpButton?
    private var scrollbackField: NSTextField?
    private var blurCheckbox: NSButton?
    private var opacitySlider: NSSlider?
    private var metaCheckbox: NSButton?
    private var hoverCheckbox: NSButton?
    private var applyButton: NSButton?
    private var statusLabel: NSTextField?

    private init(store: ConfigStore) {
        self.store = store
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 380),
                          styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.title = "Settings"
        let content = NSView(frame: window.contentRect(forFrameRect: window.frame))
        window.contentView = content
        buildControls(in: content)
        window.center()
    }

    /// Create the controller. The caller owns it and shows the window; nothing retains
    /// the controller, so closing releases it.
    public static func open(store: ConfigStore) -> SettingsWindowController {
        SettingsWindowController(store: store)
    }

    public func close() {
        window.close()
    }

    private func buildControls(in content: NSView) {
        let config = store.config
        var y: CGFloat = content.bounds.height - 44

        func addLabel(_ text: String) {
            let label = NSTextField(labelWithString: text)
            label.frame = NSRect(x: 24, y: y, width: 150, height: 20)
            content.addSubview(label)
        }

        func addField(_ value: String, x: CGFloat = 180, width: CGFloat = 200) -> NSTextField {
            let field = NSTextField(string: value)
            field.frame = NSRect(x: x, y: y, width: width, height: 22)
            content.addSubview(field)
            return field
        }

        y -= 0; addLabel("Font"); fontNameField = addField(config.fontName); y -= 36
        addLabel("Font size"); fontSizeField = addField(String(config.fontSize)); y -= 36
        addLabel("Theme"); do {
            themePopup = NSPopUpButton(frame: NSRect(x: 180, y: y, width: 200, height: 24))
            themePopup?.addItems(withTitles: ["dark", "light"])
            themePopup?.selectItem(withTitle: config.theme)
            content.addSubview(themePopup!)
        }; y -= 36
        addLabel("Scrollback lines"); scrollbackField = addField(String(config.scrollbackLines)); y -= 36
        addLabel("Blur"); do {
            blurCheckbox = NSButton(checkboxWithTitle: "on", target: self, action: #selector(blurChanged))
            blurCheckbox?.frame = NSRect(x: 180, y: y, width: 100, height: 22)
            blurCheckbox?.state = config.blur ? .on : .off
            content.addSubview(blurCheckbox!)
        }; y -= 36
        addLabel("Blur opacity"); do {
            opacitySlider = NSSlider(value: config.blurOpacity, minValue: 0.1, maxValue: 1.0,
                                     target: self, action: #selector(opacityChanged))
            opacitySlider?.frame = NSRect(x: 180, y: y, width: 200, height: 22)
            content.addSubview(opacitySlider!)
        }; y -= 36
        addLabel("Option as Meta"); do {
            metaCheckbox = NSButton(checkboxWithTitle: "on", target: self, action: #selector(metaChanged))
            metaCheckbox?.frame = NSRect(x: 180, y: y, width: 100, height: 22)
            metaCheckbox?.state = config.optionAsMeta ? .on : .off
            content.addSubview(metaCheckbox!)
        }; y -= 36
        addLabel("Focus follows mouse"); do {
            hoverCheckbox = NSButton(checkboxWithTitle: "on", target: self, action: #selector(hoverChanged))
            hoverCheckbox?.frame = NSRect(x: 180, y: y, width: 100, height: 22)
            hoverCheckbox?.state = config.focusFollowsMouse ? .on : .off
            content.addSubview(hoverCheckbox!)
        }; y -= 44

        let status = NSTextField(labelWithString: "")
        status.frame = NSRect(x: 180, y: y + 4, width: 110, height: 20)
        status.font = NSFont.systemFont(ofSize: 12)
        status.textColor = .systemGreen
        content.addSubview(status)
        statusLabel = status

        let apply = NSButton(title: "Apply", target: self, action: #selector(applyAll))
        apply.frame = NSRect(x: 300, y: y, width: 96, height: 28)
        apply.keyEquivalent = "\r"
        content.addSubview(apply)
        applyButton = apply
    }

    @objc private func blurChanged() {
        let on = blurCheckbox?.state == .on
        store.update { $0.blur = on }
    }

    @objc private func opacityChanged() {
        let value = opacitySlider?.doubleValue ?? 0.85
        store.update { $0.blurOpacity = value }
    }

    @objc private func metaChanged() {
        let on = metaCheckbox?.state == .on
        store.update { $0.optionAsMeta = on }
    }

    @objc private func hoverChanged() {
        let on = hoverCheckbox?.state == .on
        store.update { $0.focusFollowsMouse = on }
    }

    @objc private func applyAll() {
        if let name = fontNameField?.stringValue, !name.isEmpty {
            store.update { $0.fontName = name }
        }
        if let sizeText = fontSizeField?.stringValue, let size = Double(sizeText), size > 0, size <= 200 {
            store.update { $0.fontSize = size }
        }
        if let theme = themePopup?.selectedItem?.title {
            store.update { $0.theme = theme }
        }
        if let linesText = scrollbackField?.stringValue, let lines = Int(linesText), lines >= 0 {
            store.update { $0.scrollbackLines = lines }
        }
        flashApplied()
    }

    /// Brief confirmation that Apply took effect (S11): a green "✓ Applied" note plus a
    /// button label change for ~1.8 s. `[weak self]` keeps the timer from retaining the
    /// controller, so closing the window still deallocates it (SC-014-d).
    private func flashApplied() {
        statusLabel?.stringValue = "✓ Applied"
        applyButton?.title = "Applied"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            self?.statusLabel?.stringValue = ""
            self?.applyButton?.title = "Apply"
        }
    }
}

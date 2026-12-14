import AppKit

/// The field the global shortcut opens: type, Enter, done. It appears on the screen the pointer
/// is on (where you are working) and takes the keyboard without activating the app.
final class QuickEntryPanel: NSPanel, NSTextFieldDelegate {
    private let field = NSTextField()
    private let note = NSTextField(labelWithString: "")
    private var onSubmit: ((String) -> Bool)?
    private var isClosing = false

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 84),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        appearance = NSAppearance(named: .darkAqua)

        let glass = TunableGlassView(frame: NSRect(x: 0, y: 0, width: 560, height: 84))
        glass.cornerRadius = 24
        glass.configure(AppState.shared.config.appearance.glass)
        let content = NSView(frame: glass.bounds)
        field.frame = NSRect(x: 24, y: 30, width: 512, height: 36)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = Fonts.ctFont(family: Fonts.textFamily, size: 24, weight: 500, mono: false) as NSFont
        field.placeholderString = loc("New to-do…", "Nuevo pendiente…")
        field.delegate = self
        note.frame = NSRect(x: 26, y: 10, width: 508, height: 18)
        note.font = Fonts.ctFont(family: Fonts.textFamily, size: 12, weight: 500, mono: false) as NSFont
        note.textColor = .secondaryLabelColor
        content.addSubview(field)
        content.addSubview(note)
        glass.contentView = content
        contentView = glass
    }

    override var canBecomeKey: Bool { true }

    /// `onSubmit` returns false when the text could not be saved; the panel then stays open.
    func present(hint: String, onSubmit: @escaping (String) -> Bool) {
        self.isClosing = false
        self.onSubmit = onSubmit
        field.stringValue = ""
        note.stringValue = hint
        note.textColor = .secondaryLabelColor
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            setFrameOrigin(NSPoint(x: visible.midX - frame.width / 2, y: visible.minY + visible.height * 0.68))
        }
        makeKeyAndOrderFront(nil)
        makeFirstResponder(field)
        if !AppState.shared.reducedMotion, let layer = contentView?.layer {
            // popIn: scale 0.94 -> 1 with a fade, on the tight spring.
            layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            layer.position = CGPoint(x: frame.width / 2, y: frame.height / 2)
            layer.add(Motion.caSpring("transform.scale", from: 0.94, to: 1, spec: Motion.springTight), forKey: "pop")
            layer.add(Motion.caBasic("opacity", from: 0, to: 1, duration: Motion.micro), forKey: "fade")
        }
    }

    private func dismiss() {
        guard !isClosing else { return }
        isClosing = true
        onSubmit = nil
        orderOut(nil)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) {
            let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let callback = onSubmit
            // Defer saving and closing off NSTextInputContext's synchronous doCommandBy: stack frame
            // to avoid re-entrant resignKey() / orderOut(nil) while handling the key event.
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isClosing else { return }
                guard !text.isEmpty else {
                    self.dismiss()
                    return
                }
                if callback?(text) == true {
                    self.dismiss()
                } else {
                    self.note.stringValue = loc("Couldn't save to Reminders.", "No se pudo guardar en Recordatorios.")
                    self.note.textColor = .systemRed
                }
            }
            return true
        }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            DispatchQueue.main.async { [weak self] in
                self?.dismiss()
            }
            return true
        }
        return false
    }

    override func resignKey() {
        super.resignKey()
        dismiss()
    }
}

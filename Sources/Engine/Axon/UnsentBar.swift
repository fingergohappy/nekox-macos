import AppKit

/// What the user has typed while an agent woke up, if nobody knows whether that has arrived. Nothing writes it again by itself.
/// It stays over the terminal until the user has dealt with it.
@MainActor
final class UnsentBar: NSView {
    var onClose: (() -> Void)?
    private(set) var text = ""
    private let title = NSTextField(labelWithString: "")
    private let label = NSTextField(wrappingLabelWithString: "")
    private let copyButton = NSButton(), closeButton = NSButton()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.borderWidth = 0.7
        translatesAutoresizingMaskIntoConstraints = false
        title.font = .systemFont(ofSize: 11.5, weight: .semibold)
        label.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        label.maximumNumberOfLines = 4
        label.lineBreakMode = .byWordWrapping
        label.cell?.truncatesLastVisibleLine = true
        for (button, symbol, name, action) in [
            (copyButton, "doc.on.doc", L10n.s("复制", "Copy"), #selector(copyText)), (closeButton, "xmark", L10n.s("关闭", "Close"), #selector(close)),
        ] {
            button.isBordered = false
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)?.withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
            button.toolTip = name
            button.target = self
            button.action = action
            button.refusesFirstResponder = true
        }
        for view in [title, label, copyButton, closeButton] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            closeButton.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            copyButton.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            copyButton.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -6),
            title.trailingAnchor.constraint(lessThanOrEqualTo: copyButton.leadingAnchor, constant: -8),
            label.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 5),
            label.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ] + [copyButton, closeButton].flatMap { [$0.widthAnchor.constraint(equalToConstant: 22), $0.heightAnchor.constraint(equalToConstant: 22)] })
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// At the top, where neither the cat nor the input box of an agent is.
    func attach(to view: NSView) {
        view.addSubview(self, positioned: .above, relativeTo: nil)
        let wide = widthAnchor.constraint(equalToConstant: 460)
        wide.priority = .defaultHigh
        NSLayoutConstraint.activate([
            wide,
            topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
            centerXAnchor.constraint(equalTo: view.centerXAnchor),
            widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -24),
        ])
    }

    /// `isDoubtful`: it can have arrived all the same.
    func show(_ text: String, isDoubtful: Bool, in palette: NekoxThemePalette?) {
        self.text = text
        title.stringValue = isDoubtful ? L10n.s("可能没有送到", "May not have arrived") : L10n.s("没有发送", "Not sent")
        setAccessibilityLabel(title.stringValue)
        // Its beginning tells what it was, and the rest can be copied.
        label.stringValue = String(text.prefix(600)).trimmingCharacters(in: .newlines)
        guard let palette else { return }
        layer?.backgroundColor = palette.bgElevated.nsColor.cgColor
        layer?.borderColor = palette.borderSubtle.nsColor.cgColor
        title.textColor = palette.readable(palette.stateWaiting).nsColor
        label.textColor = palette.textPrimary.nsColor
        for button in [copyButton, closeButton] { button.contentTintColor = palette.textSecondary.nsColor }
    }

    @objc func copyText() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc func close() { onClose?() }

    // The terminal below must not take a click for its own.
    override func mouseDown(with _: NSEvent) {}
}

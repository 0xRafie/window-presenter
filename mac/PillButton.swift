import AppKit

/// Keeps its colour. An ordinary button turns grey as soon as another app is in front, which is when Stop matters most.
@MainActor
final class PillButton: NSButton {
    private let room: CGSize

    init(_ title: String, colour: NSColor, size: CGFloat, target: AnyObject?, action: Selector) {
        room = CGSize(width: size * 2, height: size)
        super.init(frame: .zero)
        isBordered = false
        wantsLayer = true
        layer!.backgroundColor = colour.cgColor
        attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: size, weight: .semibold)])
        self.target = target
        self.action = action
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isEnabled: Bool { didSet { alphaValue = isEnabled ? 1 : 0.4 } }

    override var intrinsicContentSize: NSSize {
        let text = attributedTitle.size()
        return NSSize(width: ceil(text.width) + room.width, height: ceil(text.height) + room.height)
    }

    override func layout() {
        super.layout()
        layer!.cornerRadius = bounds.height / 2
    }

    /// Present now and Stop take each other's place, so the second half of a double click would undo the first.
    override func mouseDown(with event: NSEvent) { if event.clickCount == 1 { super.mouseDown(with: event) } }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

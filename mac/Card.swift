import AppKit

enum Mark { case none, chosen, live }

/// One window in the grid: its picture and its name. The chosen one has a blue frame, the one on the projector a green one.
@MainActor
final class Card: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("card")
    private let picture = NSView()
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let number = NSTextField(labelWithString: "")

    override func loadView() {
        view = NSView()
        view.wantsLayer = true
        view.layer!.cornerRadius = 10
        picture.wantsLayer = true
        picture.layer!.backgroundColor = NSColor.black.cgColor
        picture.layer!.cornerRadius = 6
        picture.layer!.contentsGravity = .resizeAspect
        picture.layer!.masksToBounds = true
        label.lineBreakMode = .byTruncatingTail
        number.textColor = .secondaryLabelColor
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for part in [picture, icon, label, number] {
            part.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(part)
        }
        NSLayoutConstraint.activate([
            picture.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            picture.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            picture.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            icon.topAnchor.constraint(equalTo: picture.bottomAnchor, constant: 6),
            icon.leadingAnchor.constraint(equalTo: picture.leadingAnchor),
            icon.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8),
            icon.widthAnchor.constraint(equalToConstant: 18),
            icon.heightAnchor.constraint(equalToConstant: 18),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            label.trailingAnchor.constraint(lessThanOrEqualTo: number.leadingAnchor, constant: -6),
            number.trailingAnchor.constraint(equalTo: picture.trailingAnchor),
            number.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
            label.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
        ])
    }

    func fill(name: String, key: Int, icon image: NSImage?, picture preview: CGImage?, mark: Mark) {
        label.stringValue = name
        number.stringValue = key <= 9 ? "\(key)" : ""
        view.toolTip = name
        icon.image = image
        picture.layer!.contents = preview
        view.layer!.borderWidth = mark == .none ? 0 : 3
        view.layer!.borderColor = (mark == .live ? NSColor.systemGreen : .controlAccentColor).cgColor
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.button)
        view.setAccessibilityLabel(name)
        view.setAccessibilityValue(mark == .live ? "On the projector" : mark == .chosen ? "Chosen" : "")
    }
}

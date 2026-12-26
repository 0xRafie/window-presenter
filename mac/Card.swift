import AppKit

/// One window in the grid: its picture and its name. The one on the projector has a coloured frame.
@MainActor
final class Card: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("card")
    private let picture = NSView()
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")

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
        for part in [picture, icon, label] {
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
            label.trailingAnchor.constraint(equalTo: picture.trailingAnchor),
            label.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
        ])
    }

    func fill(name: String, icon image: NSImage?, picture preview: CGImage?, live: Bool) {
        label.stringValue = name
        view.toolTip = name
        icon.image = image
        picture.layer!.contents = preview
        view.layer!.borderWidth = live ? 3 : 0
        view.layer!.borderColor = NSColor.controlAccentColor.cgColor
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.button)
        view.setAccessibilityLabel(name)
        view.setAccessibilityValue(live ? "On the projector" : "")
    }
}

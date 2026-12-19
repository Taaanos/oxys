import AppKit
import Library

/// Section header displayed in Grid above each folder group when sorted by Folder.
@MainActor
final class GridFolderHeaderView: NSView, NSCollectionViewElement {
    static let identifier = NSUserInterfaceItemIdentifier("grid-folder-header")

    private let titleField = NSTextField(labelWithString: "")
    private let countField = NSTextField(labelWithString: "")
    private let hairline = CALayer()

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        titleField.font = .systemFont(ofSize: 12, weight: .semibold)
        titleField.textColor = .white.withAlphaComponent(0.92)
        titleField.lineBreakMode = .byTruncatingMiddle
        addSubview(titleField)

        countField.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        countField.textColor = .white.withAlphaComponent(0.55)
        addSubview(countField)

        hairline.backgroundColor = NSColor.white.withAlphaComponent(0.10).cgColor
        layer?.addSublayer(hairline)

        setAccessibilityRole(.group)
        setAccessibilityElement(true)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func configure(section: GridSectionGeometry.Section) {
        let count = section.itemRange.count
        let countText = count == 1 ? "1 photo" : "\(count.formatted()) photos"
        titleField.stringValue = section.title
        switch section.id {
        case .folder:
            countField.stringValue = "· \(countText)"
            toolTip = section.path.isEmpty ? nil : section.path
            setAccessibilityLabel("\(section.title), \(countText)")
        case .similarityGroup:
            countField.stringValue = section.path.isEmpty ? "· \(countText)" : "· \(countText) · \(section.path)"
            toolTip = section.path.isEmpty ? nil : section.path
            let label = section.path.isEmpty
                ? "\(section.title), \(countText)"
                : "\(section.title), \(countText), \(section.path)"
            setAccessibilityLabel(label)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let titleSize = titleField.sizeThatFits(NSSize(width: max(bounds.width - 100, 40), height: bounds.height))
        let countSize = countField.sizeThatFits(NSSize(width: 260, height: bounds.height))
        let textY = max((bounds.height - max(titleSize.height, countSize.height)) / 2 - 1, 0)
        let titleWidth = min(titleSize.width, max(bounds.width - countSize.width - 10, 40))
        titleField.frame = NSRect(x: 2, y: textY, width: titleWidth, height: titleSize.height)
        countField.frame = NSRect(x: titleField.frame.maxX + 6, y: textY + 1, width: countSize.width, height: countSize.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hairline.frame = NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1)
        CATransaction.commit()
    }
}

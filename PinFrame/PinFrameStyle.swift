import AppKit
import SwiftUI

enum PinFrameStyle {
    static let jade = NSColor(srgbRed: 0.02, green: 0.50, blue: 0.41, alpha: 1)
    static let edge = NSColor(srgbRed: 0.12, green: 0.87, blue: 0.70, alpha: 1)
    static let mint = NSColor(srgbRed: 0.67, green: 0.94, blue: 0.82, alpha: 1)
    static let graphite = NSColor(srgbRed: 0.12, green: 0.19, blue: 0.18, alpha: 1)

    static let accent = Color(nsColor: jade)
    static let surface = Color(nsColor: .windowBackgroundColor)
    static let selected = accent.opacity(0.15)

    static func symbol(_ name: String, size: CGFloat = 15, weight: NSFont.Weight = .medium) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: weight))
    }

    static func panelMark() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            let corners = NSBezierPath()
            corners.lineWidth = 1.65
            corners.lineCapStyle = .round
            corners.lineJoinStyle = .round
            for (x, dx): (CGFloat, CGFloat) in [(2, 1), (16, -1)] {
                for (y, dy): (CGFloat, CGFloat) in [(2, 1), (16, -1)] {
                    corners.move(to: NSPoint(x: x, y: y + dy * 4))
                    corners.line(to: NSPoint(x: x, y: y))
                    corners.line(to: NSPoint(x: x + dx * 4, y: y))
                }
            }
            NSColor.black.setFill()
            NSColor.black.setStroke()
            corners.stroke()
            NSBezierPath(ovalIn: NSRect(x: 6.7, y: 6.7, width: 4.6, height: 4.6)).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "PinFrame"
        return image
    }
}

@MainActor
final class HUDButton: NSButton {
    private let label: String
    private let primary: Bool
    private var hover = false
    private var hoverArea: NSTrackingArea?

    var isSelected = false { didSet { updateAppearance() } }
    override var isEnabled: Bool { didSet { updateAppearance() } }

    init(_ label: String, symbol: String? = nil, primary: Bool = false, width: CGFloat = 34,
         target: AnyObject?, action: Selector?) {
        self.label = label
        self.primary = primary
        super.init(frame: .zero)
        self.target = target
        self.action = action
        isBordered = false
        setButtonType(.momentaryChange)
        image = symbol.flatMap { PinFrameStyle.symbol($0) }
        imagePosition = symbol == nil ? .noImage : .imageOnly
        toolTip = label
        setAccessibilityLabel(label)
        wantsLayer = true
        layer?.cornerRadius = 7
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant: width),
                                     heightAnchor.constraint(equalToConstant: 30)])
        updateAppearance()
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeAlways],
                                  owner: self, userInfo: nil)
        hoverArea = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        hover = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        hover = false
        updateAppearance()
    }

    private func updateAppearance() {
        let ink = isSelected ? PinFrameStyle.graphite : .white
        let tint = ink.withAlphaComponent(isEnabled ? 1 : 0.45)
        contentTintColor = tint
        if imagePosition == .noImage {
            attributedTitle = NSAttributedString(string: label, attributes: [
                .foregroundColor: tint, .font: NSFont.systemFont(ofSize: 13, weight: .semibold)
            ])
        }
        let fill = isSelected ? PinFrameStyle.mint : primary ? PinFrameStyle.jade : .white
        layer?.backgroundColor = fill.withAlphaComponent(
            isEnabled ? (primary || isSelected ? 1 : hover ? 0.14 : 0) : 0
        ).cgColor
    }
}

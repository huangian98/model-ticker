import AppKit

@MainActor
final class EdgeTabButton: NSButton {
    var drag: ((NSPoint) -> Void)?
    var dock: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        title = ""
        isBordered = false
        image = NSApp.applicationIconImage
        setButtonType(.momentaryPushIn)
        setAccessibilityLabel("Toggle Model Ticker sidebar")
        setAccessibilityHelp("Drag to move the tab")
        toolTip = "Prices · Click to open, drag to move"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("Use init(frame:)")
    }

    override func draw(_ dirtyRect: NSRect) {
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 11, yRadius: 11)
        NSColor(srgbRed: 0.07, green: 0.11, blue: 0.19, alpha: 1).setFill()
        outline.fill()
        NSColor.systemMint.setStroke()
        outline.lineWidth = 1.5
        outline.stroke()

        image?.draw(in: NSRect(x: bounds.midX - 20, y: bounds.midY - 17, width: 40, height: 40))
        NSColor.systemMint.setFill()
        for offset in [-5.0, 0, 5.0] {
            NSBezierPath(ovalIn: NSRect(x: bounds.midX + offset - 1.3, y: 8, width: 2.6, height: 2.6)).fill()
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let start = window.convertPoint(toScreen: event.locationInWindow)
        let origin = window.frame.origin
        var dragging = false

        while let next = window.nextEvent(
            matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture, inMode: .eventTracking, dequeue: true
        ) {
            if next.type == .leftMouseUp {
                if dragging {
                    dock?()
                } else if bounds.contains(convert(next.locationInWindow, from: nil)) {
                    performClick(nil)
                }
                return
            }
            let pointer = NSEvent.mouseLocation
            let delta = NSPoint(x: pointer.x - start.x, y: pointer.y - start.y)
            if dragging || abs(delta.x) >= 4 || abs(delta.y) >= 4 {
                dragging = true
                drag?(NSPoint(x: origin.x + delta.x, y: origin.y + delta.y))
            }
        }
    }
}

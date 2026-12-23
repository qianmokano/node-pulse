import AppKit

/// The NodePulse logo as a template image for the menu bar and panel title: a pulse running through a node.
/// Same geometry as `Resources/AppIcon.icon/Assets/mark.svg`; keep the two in sync.
enum NodePulseMark {
    @MainActor static let templateImage: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { rect in
            // Crop the 1024-point canvas to the mark, with a small margin.
            let cropOrigin: CGFloat = 152
            let cropSize: CGFloat = 720
            let transform = NSAffineTransform()
            transform.scale(by: rect.width / cropSize)
            transform.translateX(by: -cropOrigin, yBy: -cropOrigin)
            transform.concat()

            let center = NSPoint(x: 512, y: 512)
            let path = NSBezierPath()
            path.lineWidth = 68
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            // Angles run toward positive y, which points down in this flipped image.
            for startAngle: CGFloat in [205, 25] {
                let radians = startAngle * .pi / 180
                path.move(to: NSPoint(x: center.x + 264 * cos(radians), y: center.y + 264 * sin(radians)))
                path.appendArc(withCenter: center, radius: 264, startAngle: startAngle, endAngle: startAngle + 130)
            }
            path.move(to: NSPoint(x: 196, y: 512))
            for (x, y) in [(400, 512), (468, 392), (556, 632), (624, 512), (828, 512)] {
                path.line(to: NSPoint(x: x, y: y))
            }
            NSColor.black.setStroke()
            path.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }()
}

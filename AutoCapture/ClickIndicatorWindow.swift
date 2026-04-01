import AppKit

/// 클릭 위치에 빨간 원을 잠깐 표시하는 디버그용 윈도우
@MainActor
class ClickIndicatorWindow {

    static func show(at point: NSPoint) {
        let size: CGFloat = 30
        // NSPoint(y=0 하단) 기준으로 윈도우 위치 설정
        let rect = NSRect(
            x: point.x - size / 2,
            y: point.y - size / 2,
            width: size,
            height: size
        )

        let win = NSWindow(
            contentRect: rect,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        win.backgroundColor = .clear
        win.isOpaque = false
        win.level = .screenSaver + 10
        win.ignoresMouseEvents = true
        win.collectionBehavior = [.canJoinAllSpaces, .stationary]

        let view = IndicatorView(frame: NSRect(origin: .zero, size: rect.size))
        win.contentView = view
        win.orderFront(nil)

        // 0.6초 후 닫기
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            win.orderOut(nil)
        }
    }
}

private class IndicatorView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let inset: CGFloat = 2
        let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: inset, dy: inset))
        NSColor.red.withAlphaComponent(0.85).setFill()
        circle.fill()
        NSColor.white.setStroke()
        circle.lineWidth = 2
        circle.stroke()

        // 십자선
        let cx = bounds.midX
        let cy = bounds.midY
        let cross = NSBezierPath()
        cross.move(to: NSPoint(x: cx - 6, y: cy))
        cross.line(to: NSPoint(x: cx + 6, y: cy))
        cross.move(to: NSPoint(x: cx, y: cy - 6))
        cross.line(to: NSPoint(x: cx, y: cy + 6))
        NSColor.white.setStroke()
        cross.lineWidth = 1.5
        cross.stroke()
    }
}

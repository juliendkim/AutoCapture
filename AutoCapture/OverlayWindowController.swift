import AppKit
import SwiftUI

// MARK: - OverlayPhase
enum OverlayPhase {
    case selectRegion   // 영역 선택 단계
    case selectClick    // 클릭 위치 선택 단계
}

// MARK: - OverlayWindowController
class OverlayWindowController: NSObject {
    private var overlayWindows: [NSWindow] = []
    private var drawingWindow: OverlayDrawingWindow?
    // selectClick 단계에서 클릭이 대상 앱으로 새는 걸 막는 CGEvent tap
    private var eventTap: CFMachPort?

    var onRegionSelected: ((NSRect) -> Void)?
    var onClickSelected: ((NSPoint) -> Void)?
    var onCancelled: (() -> Void)?

    func show(phase: OverlayPhase) {
        cleanup()

        // 모든 스크린에 dim 윈도우 생성
        for screen in NSScreen.screens {
            let dimWin = createDimWindow(for: screen)
            overlayWindows.append(dimWin)
        }

        // selectClick 단계: CGEvent tap으로 클릭을 가로채서 대상 앱 전달 차단
        // tap 콜백에서 직접 reportClick 호출 → OverlayView.mouseUp은 사용 안 함
        if phase == .selectClick {
            installClickBlockTap { [weak self] point in
                self?.reportClick(point)
            }
        }

        // 드로잉 윈도우: controller를 init에서 직접 전달 (nil 방지)
        guard let mainScreen = NSScreen.main else { return }
        let drawWin = OverlayDrawingWindow(screen: mainScreen, controller: self, phase: phase)
        drawWin.makeKeyAndOrderFront(nil)
        self.drawingWindow = drawWin
    }

    /// selectClick 단계: CGEvent tap으로 클릭을 가로채서 대상 앱에 전달 차단,
    /// 오버레이에는 직접 좌표를 넘겨 처리
    func installClickBlockTap(onClickAt: @escaping (NSPoint) -> Void) {
        guard eventTap == nil else { return }

        let mask: CGEventMask = (1 << CGEventType.leftMouseUp.rawValue)

        // onClickAt 클로저를 힙에 보관
        let box = Box(onClickAt)
        let ptr = Unmanaged.passRetained(box).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo -> Unmanaged<CGEvent>? in
                guard type == .leftMouseUp, let userInfo else {
                    return Unmanaged.passRetained(event)
                }
                let b = Unmanaged<Box<(NSPoint) -> Void>>.fromOpaque(userInfo).takeRetainedValue()
                let loc = event.location  // CGPoint, y=0 상단
                // NSPoint(y=0 하단)으로 변환
                let screenH = NSScreen.screens.map { $0.frame.maxY }.max() ?? 768
                let nsPoint = NSPoint(x: loc.x, y: screenH - loc.y)
                DispatchQueue.main.async { b.value(nsPoint) }
                return nil  // 이벤트 소비 → 대상 앱에 전달 안 됨
            },
            userInfo: ptr
        ) else {
            Unmanaged<Box<(NSPoint) -> Void>>.fromOpaque(ptr).release()
            return
        }

        eventTap = tap
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    func removeClickBlockTap() {
        guard let tap = eventTap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        eventTap = nil
    }

    // 클로저를 힙에 보관하기 위한 래퍼
    private class Box<T> {
        let value: T
        init(_ v: T) { value = v }
    }


    private func createDimWindow(for screen: NSScreen) -> NSWindow {
        let win = NSWindow(
            contentRect: screen.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        win.backgroundColor = NSColor.black.withAlphaComponent(0.4)
        win.level = .screenSaver
        win.ignoresMouseEvents = true
        win.collectionBehavior = [.canJoinAllSpaces, .stationary]
        win.orderFront(nil)
        return win
    }

    func reportRegion(_ rect: NSRect) {
        cleanup()
        onRegionSelected?(rect)
    }

    func reportClick(_ point: NSPoint) {
        cleanup()
        onClickSelected?(point)
    }

    func cancel() {
        cleanup()
        onCancelled?()
    }

    func cleanup() {
        removeClickBlockTap()
        overlayWindows.forEach { $0.orderOut(nil) }
        overlayWindows.removeAll()
        drawingWindow?.orderOut(nil)
        drawingWindow = nil
    }
}

// MARK: - OverlayDrawingWindow
class OverlayDrawingWindow: NSWindow {

    // controller를 init 시점에 받아 strong으로 보관 → ARC 해제 방지
    private let overlayController: OverlayWindowController

    init(screen: NSScreen, controller: OverlayWindowController, phase: OverlayPhase) {
        self.overlayController = controller
        super.init(
            contentRect: screen.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        self.backgroundColor = .clear
        self.isOpaque = false
        self.level = .screenSaver + 1
        self.collectionBehavior = [.canJoinAllSpaces, .stationary]
        self.acceptsMouseMovedEvents = true
        self.ignoresMouseEvents = false

        // init 완료 후 self 사용 가능 → controller 정상 전달
        let view = OverlayView(frame: screen.frame, controller: controller, phase: phase)
        self.contentView = view
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

// MARK: - OverlayView
class OverlayView: NSView {

    // unowned: 뷰는 윈도우보다 먼저 사라지지 않으므로 안전
    private unowned let controller: OverlayWindowController
    private let currentPhase: OverlayPhase

    // 드래그 상태
    private var dragStart: NSPoint?       // 드래그 시작점 (항상 원본 유지)
    private var dragCurrent: NSPoint?     // 드래그 현재점 (항상 원본 유지)
    private var isDragging = false
    // 스페이스 이동: 원본을 건드리지 않고 offset만 관리
    private var spaceDownPoint: NSPoint?  // 스페이스 누른 시점의 마우스 위치
    private var moveOffset: NSPoint = .zero  // 현재 이동 누적 offset
    private var isSpaceDown = false

    init(frame: NSRect, controller: OverlayWindowController, phase: OverlayPhase) {
        self.controller = controller
        self.currentPhase = phase
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
    }

    // MARK: - Mouse Events

    override func mouseDragged(with event: NSEvent) {
        guard currentPhase == .selectRegion, isDragging else { return }
        let pt = convert(event.locationInWindow, from: nil)

        if isSpaceDown {
            // 원본 dragStart/dragCurrent는 절대 건드리지 않음
            // 스페이스 누른 시점 마우스 대비 얼마나 움직였는지만 offset으로 기록
            guard let anchor = spaceDownPoint else { return }
            moveOffset = NSPoint(x: pt.x - anchor.x, y: pt.y - anchor.y)
        } else {
            dragCurrent = pt
        }
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        switch currentPhase {
        case .selectRegion:
            let pt = convert(event.locationInWindow, from: nil)
            dragStart = pt
            dragCurrent = pt
            isDragging = true
            needsDisplay = true
        case .selectClick:
            // mouseDown 시점에 좌표 기록 — mouseUp까지 오버레이가 살아있어야
            // 대상 앱에 이벤트가 전달되지 않으므로 여기서 미리 저장만 함
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        switch currentPhase {
        case .selectRegion:
            guard isDragging, let start = dragStart, let current = dragCurrent else { return }
            isDragging = false
            isSpaceDown = false
            // offset 적용한 최종 rect 계산
            let finalStart   = NSPoint(x: start.x   + moveOffset.x, y: start.y   + moveOffset.y)
            let finalCurrent = NSPoint(x: current.x + moveOffset.x, y: current.y + moveOffset.y)
            moveOffset = .zero
            spaceDownPoint = nil
            let rect = makeRect(from: finalStart, to: finalCurrent)
            if rect.width > 10 && rect.height > 10 {
                controller.reportRegion(convertToScreen(rect))
            } else {
                dragStart = nil
                dragCurrent = nil
                needsDisplay = true
            }

        case .selectClick:
            let pt = convert(event.locationInWindow, from: nil)
            let screenPt = window?.convertPoint(toScreen: pt) ?? pt
            // mouseUp도 오버레이가 받은 뒤 reportClick → cleanup 순서 보장을 위해
            // 다음 런루프 틱에서 처리 (현재 mouseUp 이벤트 처리 완전히 끝난 후)
            DispatchQueue.main.async {
                self.controller.reportClick(screenPt)
            }
        }
    }

    // MARK: - Keyboard Events

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: // ESC
            controller.cancel()
        case 49: // Space — 드래그 중일 때만 이동 모드
            if currentPhase == .selectRegion && isDragging && !isSpaceDown {
                isSpaceDown = true
                // 키보드 이벤트에는 마우스 위치가 없으므로 NSEvent.mouseLocation 사용
                let screenPt = NSEvent.mouseLocation
                spaceDownPoint = convert(window?.convertPoint(fromScreen: screenPt) ?? screenPt, from: nil)
            }
        default:
            super.keyDown(with: event)
        }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 {
            // 스페이스를 뗄 때 offset을 원본에 반영하고 초기화
            if let s = dragStart, let c = dragCurrent {
                dragStart   = NSPoint(x: s.x + moveOffset.x, y: s.y + moveOffset.y)
                dragCurrent = NSPoint(x: c.x + moveOffset.x, y: c.y + moveOffset.y)
            }
            isSpaceDown = false
            spaceDownPoint = nil
            moveOffset = .zero
        }
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        let hint: String
        switch currentPhase {
        case .selectRegion:
            hint = isDragging
                ? "드래그하여 캡쳐 영역 지정  |  Space: 이동  |  ESC: 취소"
                : "드래그하여 캡쳐 영역을 선택하세요  |  ESC: 취소"
        case .selectClick:
            hint = "다음 페이지 버튼 위치를 클릭하세요  |  ESC: 취소"
        }

        let shadow = NSShadow()
        shadow.shadowBlurRadius = 4
        shadow.shadowColor = .black

        let hintAttrs: [NSAttributedString.Key: Any] = [
            .foregroundColor: NSColor.white,
            .font: NSFont.systemFont(ofSize: 15, weight: .medium),
            .shadow: shadow
        ]
        let hintStr = NSAttributedString(string: hint, attributes: hintAttrs)
        let hintSize = hintStr.size()
        hintStr.draw(at: NSPoint(x: (bounds.width - hintSize.width) / 2,
                                 y: bounds.height - 60))

        // 드래그 중 사각형 (스페이스 이동 중이면 offset 적용해서 그림)
        if currentPhase == .selectRegion, let start = dragStart, let current = dragCurrent {
            let drawStart   = NSPoint(x: start.x   + moveOffset.x, y: start.y   + moveOffset.y)
            let drawCurrent = NSPoint(x: current.x + moveOffset.x, y: current.y + moveOffset.y)
            let rect = makeRect(from: drawStart, to: drawCurrent)

            NSColor.white.withAlphaComponent(0.12).setFill()
            rect.fill()

            NSColor.white.setStroke()
            let border = NSBezierPath(rect: rect)
            border.lineWidth = 2
            border.stroke()

            // 크기 표시
            let sizeStr = NSAttributedString(
                string: "\(Int(rect.width)) × \(Int(rect.height))",
                attributes: [
                    .foregroundColor: NSColor.white,
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular),
                    .shadow: shadow
                ]
            )
            sizeStr.draw(at: NSPoint(x: rect.minX + 6, y: rect.minY + 6))
        }

        // 클릭 단계 추가 안내
        if currentPhase == .selectClick {
            let sub = NSAttributedString(
                string: "클릭할 위치에 마우스를 올리고 클릭하세요",
                attributes: [
                    .foregroundColor: NSColor.yellow,
                    .font: NSFont.systemFont(ofSize: 13),
                    .shadow: shadow
                ]
            )
            let subSize = sub.size()
            sub.draw(at: NSPoint(x: (bounds.width - subSize.width) / 2,
                                 y: bounds.height - 92))
        }
    }

    // MARK: - Helpers

    private func makeRect(from a: NSPoint, to b: NSPoint) -> NSRect {
        NSRect(x: min(a.x, b.x), y: min(a.y, b.y),
               width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    private func convertToScreen(_ rect: NSRect) -> NSRect {
        guard let win = window else { return rect }
        let origin = win.convertPoint(toScreen: rect.origin)
        return NSRect(origin: origin, size: rect.size)
    }
}

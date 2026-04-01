import AppKit
import SwiftUI

class ConfirmationWindowController: NSWindowController {

    var onConfirm: (() -> Void)?
    var onCancel: (() -> Void)?

    static func show(
        captureRect: NSRect,
        clickPoint: NSPoint,
        repeatCount: Int,
        delay: Double,
        autoStart: Bool = false,   // true = 카운트다운 자동 시작, false = 버튼 클릭
        onConfirm: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) -> ConfirmationWindowController {
        let ctrl = ConfirmationWindowController(
            captureRect: captureRect,
            clickPoint: clickPoint,
            repeatCount: repeatCount,
            delay: delay,
            autoStart: autoStart
        )
        ctrl.onConfirm = onConfirm
        ctrl.onCancel = onCancel
        ctrl.showWindow(nil)
        return ctrl
    }

    private init(captureRect: NSRect, clickPoint: NSPoint, repeatCount: Int, delay: Double, autoStart: Bool) {
        let win = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 230),
            styleMask: [.titled, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        win.title = "캡쳐 설정 확인"
        win.level = .floating
        win.isReleasedWhenClosed = false
        win.center()

        super.init(window: win)

        let view = ConfirmView(
            captureRect: captureRect,
            clickPoint: clickPoint,
            repeatCount: repeatCount,
            delay: delay,
            autoStart: autoStart,
            onConfirm: { [weak self] in
                self?.close()
                // 창이 완전히 닫히고 대상 앱이 안정화될 시간 확보
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    self?.onConfirm?()
                }
            },
            onCancel: { [weak self] in
                self?.close()
                self?.onCancel?()
            }
        )

        win.contentView = NSHostingView(rootView: view)
    }

    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - ConfirmView

private struct ConfirmView: View {
    let captureRect: NSRect
    let clickPoint: NSPoint
    let repeatCount: Int
    let delay: Double
    let autoStart: Bool
    let onConfirm: () -> Void
    let onCancel: () -> Void

    // autoStart(이전 설정): 3초, 새 캡처: 5초
    @State private var countdown: Int

    init(captureRect: NSRect, clickPoint: NSPoint, repeatCount: Int, delay: Double,
         autoStart: Bool, onConfirm: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.captureRect = captureRect
        self.clickPoint = clickPoint
        self.repeatCount = repeatCount
        self.delay = delay
        self.autoStart = autoStart
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        _countdown = State(initialValue: autoStart ? 3 : 5)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("설정을 확인하고 캡쳐를 시작하세요", systemImage: "checkmark.circle")
                .font(.headline)

            Text("⚠️ 캡쳐할 앱을 첫 페이지로 이동해 주세요")
                .font(.caption)
                .foregroundStyle(.orange)

            Divider()

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow {
                    Text("캡쳐 영역:")
                        .foregroundStyle(.secondary)
                    Text("(\(Int(captureRect.origin.x)), \(Int(captureRect.origin.y)))  \(Int(captureRect.width)) × \(Int(captureRect.height))")
                        .font(.monospaced(.body)())
                }
                GridRow {
                    Text("클릭 위치:")
                        .foregroundStyle(.secondary)
                    Text("(\(Int(clickPoint.x)), \(Int(clickPoint.y)))")
                        .font(.monospaced(.body)())
                }
                GridRow {
                    Text("반복 횟수:")
                        .foregroundStyle(.secondary)
                    Text("\(repeatCount) 회")
                }
                GridRow {
                    Text("캡쳐 딜레이:")
                        .foregroundStyle(.secondary)
                    Text(String(format: "%.1f 초", delay))
                }
            }

            Divider()

            HStack {
                Spacer()
                Button("취소") { onCancel() }
                    .keyboardShortcut(.escape, modifiers: [])

                Text("\(countdown)초 후 자동 시작...")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }
        }
        .padding(20)
        .frame(width: 320)
        .onAppear {
            startCountdown()
        }
    }

    private func startCountdown() {
        Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { timer in
            if countdown <= 1 {
                timer.invalidate()
                onConfirm()
            } else {
                countdown -= 1
            }
        }
    }
}

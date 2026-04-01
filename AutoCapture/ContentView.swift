import SwiftUI
import AppKit

struct ContentView: View {
    @StateObject private var captureManager = CaptureManager()

    // body 호출 때마다 새 인스턴스가 생성되지 않도록 상수로 선언
    private let delayFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.minimumFractionDigits = 1
        f.maximumFractionDigits = 1
        f.minimum = 0.1
        return f
    }()

    var body: some View {
        VStack(spacing: 20) {
            Text("Auto Capture")
                .font(.title)
                .bold()

            // 권한 상태
            HStack(spacing: 16) {
                PermissionBadge(
                    label: "접근성",
                    granted: captureManager.accessibilityGranted,
                    action: { captureManager.requestPermissions() }
                )
                PermissionBadge(
                    label: "화면 녹화",
                    granted: captureManager.screenRecordingGranted,
                    action: { captureManager.requestPermissions() }
                )
            }

            // 반복횟수 — Stepper(마우스 클릭) + TextField(직접 입력) + 화살표 키
            HStack(spacing: 8) {
                Text("반복 횟수:")
                    .frame(width: 100, alignment: .trailing)
                TextField("", value: $captureManager.repeatCount, formatter: NumberFormatter())
                    .frame(width: 70)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.center)
                    .onKeyPress(keys: [.upArrow, .rightArrow]) { _ in
                        DispatchQueue.main.async {
                            captureManager.repeatCount = min(captureManager.repeatCount + 1, 9999)
                        }
                        return .handled
                    }
                    .onKeyPress(keys: [.downArrow, .leftArrow]) { _ in
                        DispatchQueue.main.async {
                            captureManager.repeatCount = max(captureManager.repeatCount - 1, 1)
                        }
                        return .handled
                    }
                Stepper("", value: $captureManager.repeatCount, in: 1...9999, step: 1)
                    .labelsHidden()
            }

            // 딜레이
            HStack {
                Text("캡쳐 딜레이(초):")
                    .frame(width: 100, alignment: .trailing)
                HStack(spacing: 4) {
                    TextField("", value: $captureManager.captureDelay, formatter: delayFormatter)
                        .frame(width: 80)
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.center)
                        .onKeyPress(keys: [.upArrow, .rightArrow]) { _ in
                            DispatchQueue.main.async {
                                captureManager.captureDelay = min(
                                    ((captureManager.captureDelay + 0.1) * 10).rounded() / 10, 99.9
                                )
                            }
                            return .handled
                        }
                        .onKeyPress(keys: [.downArrow, .leftArrow]) { _ in
                            DispatchQueue.main.async {
                                captureManager.captureDelay = max(
                                    ((captureManager.captureDelay - 0.1) * 10).rounded() / 10, 0.1
                                )
                            }
                            return .handled
                        }
                    VStack(spacing: 0) {
                        Button {
                            captureManager.captureDelay = min(
                                ((captureManager.captureDelay + 0.1) * 10).rounded() / 10, 99.9
                            )
                        } label: {
                            Image(systemName: "chevron.up")
                                .font(.caption2)
                        }
                        .buttonStyle(.plain)
                        Button {
                            captureManager.captureDelay = max(
                                ((captureManager.captureDelay - 0.1) * 10).rounded() / 10, 0.1
                            )
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.caption2)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // 저장 폴더
            HStack {
                Text("저장 폴더:")
                    .frame(width: 100, alignment: .trailing)
                Text(captureManager.saveFolder?.path ?? "선택 안 됨")
                    .lineLimit(2)
                    .truncationMode(.head)
                    .frame(maxWidth: 220, alignment: .leading)
                    .foregroundStyle(captureManager.saveFolder == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                    .font(.caption)
                Button("선택...") {
                    captureManager.selectFolder()
                }
            }

            // PDF 파일명
            HStack {
                Text("PDF 파일명:")
                    .frame(width: 100, alignment: .trailing)
                TextField("예: output", text: $captureManager.pdfFileName)
                    .frame(width: 180)
                    .textFieldStyle(.roundedBorder)
                Text(".pdf")
                    .foregroundStyle(.secondary)
                    .font(.caption)
            }

            Divider()

            // 설정 상태 표시
            if captureManager.captureRect != nil || captureManager.clickPoint != nil {
                VStack(spacing: 4) {
                    if let rect = captureManager.captureRect {
                        Text("캡쳐 영역: (\(Int(rect.origin.x)), \(Int(rect.origin.y))) \(Int(rect.width))×\(Int(rect.height))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let pt = captureManager.clickPoint {
                        Text("클릭 위치: (\(Int(pt.x)), \(Int(pt.y)))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // 상태 메시지
            if !captureManager.statusMessage.isEmpty {
                Text(captureManager.statusMessage)
                    .foregroundStyle(captureManager.isError ? Color.red : Color.green)
                    .font(.callout)
                    .multilineTextAlignment(.center)
            }

            // 캡쳐 시작 버튼 그룹
            let canStart = captureManager.saveFolder != nil
                        && !captureManager.pdfFileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

            if captureManager.hasSavedSettings && !captureManager.isRunning && !captureManager.isBuildingPDF {
                // 이전 설정이 있을 때: 두 버튼 나란히
                HStack(spacing: 10) {
                    Button(action: {
                        captureManager.startCaptureWithSavedSettings()
                    }) {
                        Label("이전 설정으로 시작", systemImage: "arrow.clockwise")
                            .frame(minWidth: 150)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canStart)

                    Button(action: {
                        captureManager.startCapture()
                    }) {
                        Label("새로 설정", systemImage: "pencil")
                            .frame(minWidth: 90)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!canStart)
                }
            } else if !captureManager.isRunning && !captureManager.isBuildingPDF {
                // 저장된 설정 없을 때: 기존 버튼
                Button(action: {
                    captureManager.startCapture()
                }) {
                    Label("캡쳐 시작", systemImage: "camera.fill")
                        .frame(width: 160)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canStart)
            }

            if captureManager.isRunning || captureManager.isBuildingPDF {
                VStack(spacing: 8) {
                    if captureManager.isBuildingPDF {
                        ProgressView()
                            .progressViewStyle(.linear)
                            .frame(width: 240)
                        Text("PDF 생성 중...")
                            .font(.caption)
                    } else {
                        ProgressView(value: Double(captureManager.currentIndex), total: Double(captureManager.repeatCount))
                            .frame(width: 240)
                        Text("캡쳐 중... \(captureManager.currentIndex) / \(captureManager.repeatCount)")
                            .font(.caption)
                        Button("중단") {
                            captureManager.stopCapture()
                        }
                        .buttonStyle(.bordered)
                        .tint(.red)
                    }
                }
            }
        }
        .padding(28)
    }

}

// MARK: - PermissionBadge
private struct PermissionBadge: View {
    let label: String
    let granted: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(granted ? Color.green : Color.red)
                Text(label)
                    .font(.caption)
                    .foregroundStyle(granted ? Color.primary : Color.red)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(granted ? Color.green.opacity(0.1) : Color.red.opacity(0.1))
            )
        }
        .buttonStyle(.plain)
        .help(granted ? "\(label) 권한 허용됨" : "\(label) 권한 없음 — 클릭하여 요청")
    }
}

#Preview {
    ContentView()
}

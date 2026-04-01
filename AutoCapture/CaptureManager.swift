import Foundation
import AppKit
import ScreenCaptureKit
import CoreImage

@MainActor
class CaptureManager: ObservableObject {

    // MARK: - Published State
    @Published var repeatCount: Int = {
        let v = UserDefaults.standard.integer(forKey: "lastRepeatCount")
        return v > 0 ? v : 360
    }() {
        didSet { UserDefaults.standard.set(repeatCount, forKey: "lastRepeatCount") }
    }
    @Published var captureDelay: Double = {
        let v = UserDefaults.standard.double(forKey: "lastCaptureDelay")
        return v > 0 ? v : 0.5
    }() {
        didSet { UserDefaults.standard.set(captureDelay, forKey: "lastCaptureDelay") }
    }
    @Published var saveFolder: URL? {
        didSet {
            if let url = saveFolder {
                UserDefaults.standard.set(url.path, forKey: "lastSaveFolder")
            }
        }
    }
    @Published var captureRect: NSRect? {
        didSet { saveCaptureSettings() }
    }
    @Published var clickPoint: NSPoint? {
        didSet { saveCaptureSettings() }
    }

    // 이전 캡처 설정이 존재하는지 여부
    var hasSavedSettings: Bool {
        UserDefaults.standard.object(forKey: "lastCaptureRect") != nil &&
        UserDefaults.standard.object(forKey: "lastClickPoint") != nil
    }
    @Published var pdfFileName: String = {
        UserDefaults.standard.string(forKey: "lastPDFFileName") ?? ""
    }() {
        didSet {
            UserDefaults.standard.set(pdfFileName, forKey: "lastPDFFileName")
        }
    }
    @Published var isRunning = false
    @Published var isBuildingPDF = false
    @Published var currentIndex: Int = 0
    @Published var statusMessage: String = ""
    @Published var isError: Bool = false

    // MARK: - Private
    private var overlayController: OverlayWindowController?
    private var confirmController: ConfirmationWindowController?
    private var stopRequested = false
    private let ciContext = CIContext()   // 매 캡쳐마다 재생성하지 않도록 캐싱
    private var globalEscMonitor: Any?   // 캡처 중 시스템 와이드 ESC 감지
    private var mainWindow: NSWindow? {
        NSApp.windows.first(where: { $0.contentViewController != nil && !($0 is NSPanel) })
    }

    // MARK: - Permission State
    @Published var accessibilityGranted = false
    @Published var screenRecordingGranted = false

    // MARK: - Init
    init() {
        // 마지막 폴더 복원
        if let path = UserDefaults.standard.string(forKey: "lastSaveFolder") {
            let url = URL(fileURLWithPath: path)
            if FileManager.default.fileExists(atPath: path) {
                saveFolder = url
            }
        }
        // 마지막 캡처 설정 복원 (didSet은 init 중 호출 안 되므로 직접 저장 없이 복원만)
        loadCaptureSettings()
        requestPermissions()
    }

    // MARK: - Save / Load Capture Settings
    private func saveCaptureSettings() {
        if let rect = captureRect {
            UserDefaults.standard.set(NSStringFromRect(rect), forKey: "lastCaptureRect")
        }
        if let pt = clickPoint {
            UserDefaults.standard.set(NSStringFromPoint(pt), forKey: "lastClickPoint")
        }
    }

    private func loadCaptureSettings() {
        if let rectStr = UserDefaults.standard.string(forKey: "lastCaptureRect") {
            let rect = NSRectFromString(rectStr)
            if rect != .zero { captureRect = rect }
        }
        if let ptStr = UserDefaults.standard.string(forKey: "lastClickPoint") {
            let pt = NSPointFromString(ptStr)
            if pt != .zero { clickPoint = pt }
        }
    }

    // MARK: - Permission Request
    func requestPermissions() {
        // 1. 접근성 권한 — 없으면 시스템 다이얼로그 자동 표시
        accessibilityGranted = AXIsProcessTrustedWithOptions(
            [kAXTrustedCheckOptionPrompt.takeRetainedValue() as String: true] as CFDictionary
        )

        // 2. 화면 녹화 권한 — SCShareableContent를 한 번 호출하면 시스템이 권한 다이얼로그 표시
        Task {
            do {
                _ = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                await MainActor.run { self.screenRecordingGranted = true }
            } catch {
                await MainActor.run { self.screenRecordingGranted = false }
            }
        }
    }

    // MARK: - Folder Selection
    func selectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "선택"
        panel.message = "저장할 폴더를 선택하세요"
        if let current = saveFolder {
            panel.directoryURL = current
        }
        panel.begin { [weak self] response in
            guard let self else { return }
            if response == .OK, let url = panel.url {
                self.saveFolder = url
            }
        }
    }

    // MARK: - Start Flow
    func startCapture() {
        guard saveFolder != nil else {
            showError("저장 폴더를 먼저 선택하세요.")
            return
        }
        guard !pdfFileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showError("PDF 파일명을 입력하세요.")
            return
        }

        // 최신 권한 상태 재확인 (허용 후 재시작 없이 감지)
        accessibilityGranted = AXIsProcessTrustedWithOptions(nil)
        if !accessibilityGranted {
            showError("❌ 접근성 권한 없음. 시스템 설정 → 개인 정보 보호 → 접근성에서 허용 후 앱을 재시작하세요.")
            return
        }
        if !screenRecordingGranted {
            showError("❌ 화면 녹화 권한 없음. 시스템 설정 → 개인 정보 보호 → 화면 기록에서 허용 후 앱을 재시작하세요.")
            return
        }

        statusMessage = ""
        isError = false

        // 메인 창 최소화
        mainWindow?.miniaturize(nil)

        // 잠시 후 오버레이 표시 (창 최소화 애니메이션 대기)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            self.showRegionOverlay()
        }
    }

    /// 이전 설정을 그대로 사용해서 바로 확인창 표시
    func startCaptureWithSavedSettings() {
        guard saveFolder != nil else {
            showError("저장 폴더를 먼저 선택하세요.")
            return
        }
        guard captureRect != nil, clickPoint != nil else {
            showError("저장된 설정이 없습니다. 먼저 새로 설정해주세요.")
            return
        }
        guard !pdfFileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showError("PDF 파일명을 입력하세요.")
            return
        }

        accessibilityGranted = AXIsProcessTrustedWithOptions(nil)
        if !accessibilityGranted {
            showError("❌ 접근성 권한 없음. 시스템 설정 → 개인 정보 보호 → 접근성에서 허용 후 앱을 재시작하세요.")
            return
        }
        if !screenRecordingGranted {
            showError("❌ 화면 녹화 권한 없음. 시스템 설정 → 개인 정보 보호 → 화면 기록에서 허용 후 앱을 재시작하세요.")
            return
        }

        statusMessage = ""
        isError = false

        // 메인 창 최소화 후 바로 확인창으로 (카운트다운 자동 시작)
        mainWindow?.miniaturize(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            self.showConfirmation(autoStart: true)
        }
    }

    // MARK: - Region Overlay
    private func showRegionOverlay() {
        let ctrl = OverlayWindowController()
        ctrl.onRegionSelected = { [weak self] rect in
            guard let self else { return }
            self.captureRect = rect
            self.overlayController = nil
            // 잠시 후 클릭 위치 선택 단계
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                self.showClickOverlay()
            }
        }
        ctrl.onCancelled = { [weak self] in
            self?.overlayController = nil
            Task { await self?.restoreMainWindow() }
        }
        ctrl.show(phase: .selectRegion)
        overlayController = ctrl
    }

    // MARK: - Click Overlay
    private func showClickOverlay() {
        let ctrl = OverlayWindowController()
        ctrl.onClickSelected = { [weak self] point in
            guard let self else { return }
            self.clickPoint = point
            self.overlayController?.removeClickBlockTap()
            self.overlayController = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                self.showConfirmation()
            }
        }
        ctrl.onCancelled = { [weak self] in
            self?.overlayController = nil
            Task { await self?.restoreMainWindow() }
        }
        ctrl.show(phase: .selectClick)
        overlayController = ctrl
    }

    // MARK: - Confirmation
    private func showConfirmation(autoStart: Bool = false) {
        guard let rect = captureRect, let pt = clickPoint else { return }

        confirmController = ConfirmationWindowController.show(
            captureRect: rect,
            clickPoint: pt,
            repeatCount: repeatCount,
            delay: captureDelay,
            autoStart: autoStart,   // true: 이전 설정(3초), false: 새 캡처(5초)
            onConfirm: { [weak self] in
                guard let self else { return }
                self.confirmController = nil
                Task { await self.runCaptureLoop() }
            },
            onCancel: { [weak self] in
                self?.confirmController = nil
                Task { await self?.restoreMainWindow() }
            }
        )
    }

    // MARK: - Capture Loop
    func runCaptureLoop() async {
        guard let folder = saveFolder,
              let rect = captureRect,
              let clickPt = clickPoint else { return }

        // MainActor 상태 업데이트
        isRunning = true
        stopRequested = false
        currentIndex = 0

        // 시스템 와이드 ESC 키 감지 등록
        globalEscMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // ESC = keyCode 53
            if event.keyCode == 53 {
                self?.stopCapture()
            }
        }

        let total = repeatCount
        let delay = captureDelay
        // NSScreen.main.frame.height는 MainActor에서만 접근 가능 → 여기서 미리 읽어둠
        let screenHeight = NSScreen.screens.map { $0.frame.maxY }.max() ?? NSScreen.main?.frame.height ?? 768
        // Retina 스케일: 캡쳐 영역이 속한 NSScreen의 backingScaleFactor 사용
        let retinaScale: CGFloat = {
            let midX = rect.midX
            let midY = rect.midY
            return NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: midX, y: midY)) })?.backingScaleFactor
                ?? NSScreen.main?.backingScaleFactor
                ?? 2.0
        }()

        // 루프 자체는 백그라운드에서 실행 → MainActor 블로킹 없이 중단 버튼 응답 가능
        await Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }

            for i in 1...total {
                if await self.isStopped { break }

                await MainActor.run { self.currentIndex = i }

                // 클릭 → 딜레이 → 캡처 순서
                // 루프 시작 전 대상 앱이 이미 1페이지에 있다고 가정하지 않음
                // 클릭으로 페이지를 넘긴 뒤 딜레이 후 캡처
                self.simulateClick(at: clickPt, screenHeight: screenHeight)
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                if await self.isStopped { break }

                // 캡처
                let image = await self.captureScreen(rect: rect, retinaScale: retinaScale)

                // 저장
                let fileName = String(format: "%04d.png", i)
                let fileURL = folder.appendingPathComponent(fileName)
                if let data = image?.pngData() {
                    try? data.write(to: fileURL)
                }
            }

            let stopped = await self.isStopped
            let finalIndex = await MainActor.run { self.currentIndex }
            let capturedCount = stopped ? max(finalIndex - 1, 0) : total
            let pdfName = await MainActor.run { self.pdfFileName }

            await MainActor.run {
                self.isRunning = false
                self.isError = false
            }

            if stopped {
                // ESC로 중단 시 — PDF 생성·파일 이동 없이 바로 종료
                await MainActor.run {
                    self.statusMessage = capturedCount > 0
                        ? "캡쳐가 중단되었습니다. (\(capturedCount)장 캡쳐됨)"
                        : "캡쳐가 중단되었습니다. (0장 캡쳐됨)"
                }
            } else if capturedCount > 0 && !pdfName.isEmpty {
                // 정상 완료 — PDF 생성 및 이미지 폴더 이동
                await MainActor.run { self.isBuildingPDF = true }
                let pdfResult = await self.buildPDF(folder: folder, count: capturedCount, name: pdfName)
                await MainActor.run {
                    self.isBuildingPDF = false
                    switch pdfResult {
                    case .success(let pdfURL):
                        self.statusMessage = "✅ 완료! PDF 저장됨 (\(total)장) → \(pdfURL.lastPathComponent)"
                    case .failure(let err):
                        self.statusMessage = "⚠️ PDF 생성 실패: \(err.localizedDescription)"
                        self.isError = true
                    }
                }
            } else if capturedCount > 0 {
                // pdfFileName 비어있으면 PNG만 유지
                await MainActor.run {
                    self.statusMessage = "✅ 완료! \(total)장 저장됨 → \(folder.lastPathComponent)"
                }
            } else {
                await MainActor.run {
                    self.statusMessage = "캡쳐가 중단되었습니다. (0장 캡쳐됨)"
                }
            }

            // 시스템 와이드 ESC 모니터 해제
            await MainActor.run {
                if let monitor = self.globalEscMonitor {
                    NSEvent.removeMonitor(monitor)
                    self.globalEscMonitor = nil
                }
            }

            await self.restoreMainWindow()
        }.value
    }

    // MARK: - PDF Build
    private nonisolated func buildPDF(folder: URL, count: Int, name: String) async -> Result<URL, Error> {
        // 파일명 정리: .pdf 확장자 중복 방지, 슬래시 제거
        var safeName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        safeName = safeName.replacingOccurrences(of: "/", with: "-")
        if safeName.lowercased().hasSuffix(".pdf") {
            safeName = String(safeName.dropLast(4))
        }
        if safeName.isEmpty { safeName = "output" }

        let pdfURL = folder.appendingPathComponent("\(safeName).pdf")

        // PDFContext 생성
        guard let pdfContext = CGContext(pdfURL as CFURL, mediaBox: nil, nil) else {
            return .failure(NSError(domain: "AutoCapture", code: 1,
                                   userInfo: [NSLocalizedDescriptionKey: "PDF 컨텍스트 생성 실패"]))
        }

        var imgURLs: [URL] = []

        for i in 1...count {
            let fileName = String(format: "%04d.png", i)
            let fileURL = folder.appendingPathComponent(fileName)
            guard FileManager.default.fileExists(atPath: fileURL.path),
                  let img = NSImage(contentsOf: fileURL),
                  let cgImg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                continue
            }

            // 논리 크기(pt) — Retina @2x를 72dpi 기준 pt로 환산
            let pixelW = cgImg.width
            let pixelH = cgImg.height
            let scale  = img.size.width > 0 ? CGFloat(pixelW) / img.size.width : 1.0
            let ptW    = CGFloat(pixelW) / scale
            let ptH    = CGFloat(pixelH) / scale
            var mediaBox = CGRect(x: 0, y: 0, width: ptW, height: ptH)

            let bitmap = NSBitmapImageRep(cgImage: cgImg)
            let jpegData = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.80])

            pdfContext.beginPage(mediaBox: &mediaBox)
            if let jpegData,
               let jpegSrc = CGImageSourceCreateWithData(jpegData as CFData, nil),
               let jpegImg = CGImageSourceCreateImageAtIndex(jpegSrc, 0, nil) {
                pdfContext.draw(jpegImg, in: mediaBox)
            } else {
                pdfContext.draw(cgImg, in: mediaBox)
            }
            pdfContext.endPage()

            imgURLs.append(fileURL)
        }

        pdfContext.closePDF()

        // 이미지 파일을 PDF와 같은 이름의 폴더로 이동
        let imgFolder = folder.appendingPathComponent(safeName)
        try? FileManager.default.createDirectory(at: imgFolder, withIntermediateDirectories: true)
        for url in imgURLs {
            let dest = imgFolder.appendingPathComponent(url.lastPathComponent)
            try? FileManager.default.moveItem(at: url, to: dest)
        }

        return .success(pdfURL)
    }

    // stopRequested를 백그라운드에서 안전하게 읽기 위한 헬퍼
    private var isStopped: Bool { stopRequested }

    func stopCapture() {
        stopRequested = true
    }

    // MARK: - Screenshot (ScreenCaptureKit)
    // nonisolated: SCKit async 호출을 MainActor 밖에서 실행해 UI 스레드를 블로킹하지 않음
    private nonisolated func captureScreen(rect: NSRect, retinaScale: CGFloat) async -> NSImage? {
        do {
            // 캡쳐 영역이 속한 디스플레이 찾기
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { NSRect(cgRect: $0.frame).intersects(rect) })
                               ?? content.displays.first else { return nil }

            // 필터: 모든 앱 포함
            let filter = SCContentFilter(display: display, excludingWindows: [])

            // 캡쳐 설정
            // SCKit sourceRect: 디스플레이 로컬 좌표, Y=0이 상단
            // rect는 Quartz 전체 가상스크린 좌표(Y=0 하단)
            // 1) 디스플레이 로컬 X: rect.x - display.frame.x
            // 2) 디스플레이 로컬 Y(상단기준): display.frame.height - (rect.y - display.frame.y) - rect.height
            let localX = rect.origin.x - CGFloat(display.frame.origin.x)
            let localY = CGFloat(display.frame.height)
                       - (rect.origin.y - CGFloat(display.frame.origin.y))
                       - rect.height

            let config = SCStreamConfiguration()
            config.sourceRect = CGRect(x: localX, y: localY, width: rect.width, height: rect.height)
            // width/height는 픽셀 단위로 지정 (Retina: retinaScale = backingScaleFactor, 보통 2.0)
            config.width  = Int(rect.width  * retinaScale)
            config.height = Int(rect.height * retinaScale)
            config.scalesToFit = false
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.capturesAudio = false
            config.showsCursor = false

            // 스크린샷 캡쳐
            let sampleBuffer = try await SCScreenshotManager.captureSampleBuffer(
                contentFilter: filter,
                configuration: config
            )

            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return nil }
            let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
            // 캐싱된 CIContext 사용
            guard let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent) else { return nil }
            return NSImage(cgImage: cgImage, size: rect.size)

        } catch {
            print("SCScreenshotManager error: \(error)")
            return nil
        }
    }

    // MARK: - Mouse Click Simulation
    private nonisolated func simulateClick(at point: NSPoint, screenHeight: CGFloat) {
        // NSPoint(AppKit): y=0이 화면 하단 → CGEvent: y=0이 화면 상단
        let cgPoint = CGPoint(x: point.x, y: screenHeight - point.y)

        let src = CGEventSource(stateID: .hidSystemState)
        let mouseDown = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: cgPoint, mouseButton: .left)
        let mouseUp   = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp,   mouseCursorPosition: cgPoint, mouseButton: .left)
        mouseDown?.post(tap: .cgSessionEventTap)
        Thread.sleep(forTimeInterval: 0.05)
        mouseUp?.post(tap: .cgSessionEventTap)
        Thread.sleep(forTimeInterval: 0.05)

        // 클릭 위치 시각적 표시 (MainActor에서 실행)
        Task { @MainActor in
            ClickIndicatorWindow.show(at: point)
        }
    }

    // MARK: - Restore
    private nonisolated func restoreMainWindow() async {
        await MainActor.run {
            // mainWindow는 computed property라 MainActor에서 접근
            let win = NSApp.windows.first(where: { $0.contentViewController != nil && !($0 is NSPanel) })
            win?.deminiaturize(nil)
            NSApp.activate()
        }
    }

    private func showError(_ msg: String) {
        statusMessage = msg
        isError = true
    }
}

// MARK: - NSRect helper
private extension NSRect {
    init(cgRect: CGRect) { self.init(x: cgRect.origin.x, y: cgRect.origin.y, width: cgRect.width, height: cgRect.height) }
}

// MARK: - NSImage PNG extension
private extension NSImage {
    func pngData() -> Data? {
        guard let tiff = tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }
}

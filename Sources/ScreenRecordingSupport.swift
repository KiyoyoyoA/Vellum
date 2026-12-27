import Cocoa
import AVFoundation
import CoreGraphics
import QuartzCore
import ScreenCaptureKit

// MARK: - Recording Target Model

enum ScreenRecordMode {
    case fullScreen
    case window
    case region
}

enum ScreenRecordTarget {
    case fullScreen(screen: NSScreen)
    case window(windowID: CGWindowID, windowFrameCG: CGRect, displayID: CGDirectDisplayID, appName: String)
    case region(rectAppKit: NSRect, screen: NSScreen)

    var targetScreen: NSScreen? {
        switch self {
        case .fullScreen(let screen), .region(_, let screen):
            return screen
        case .window(_, _, let displayID, _):
            return NSScreen.screens.first { screenDisplayID($0) == displayID }
        }
    }
}

private func screenDisplayID(_ screen: NSScreen) -> CGDirectDisplayID {
    (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map {
        CGDirectDisplayID($0.uint32Value)
    } ?? CGMainDisplayID()
}

private func primaryScreenHeight() -> CGFloat {
    if let primary = NSScreen.screens.first(where: { $0.frame.origin == .zero }) {
        return primary.frame.height
    }
    return NSScreen.screens.first?.frame.height ?? 900.0
}

private func appKitPointToCG(_ pt: NSPoint) -> CGPoint {
    CGPoint(x: pt.x, y: primaryScreenHeight() - pt.y)
}

private func cgRectToAppKit(_ rect: CGRect) -> NSRect {
    NSRect(
        x: rect.origin.x,
        y: primaryScreenHeight() - rect.origin.y - rect.height,
        width: rect.width,
        height: rect.height
    )
}

// MARK: - ScreenCaptureKit Recording Engine (macOS 15+)

enum ScreenRecordingError: LocalizedError {
    case displayNotFound
    case windowNotFound
    case invalidCaptureRect
    case emptyOutputFile
    case failedToStart(String)

    var errorDescription: String? {
        switch self {
        case .displayNotFound: return "未找到目标显示器"
        case .windowNotFound: return "目标窗口已关闭或不可录制"
        case .invalidCaptureRect: return "录制区域尺寸无效"
        case .emptyOutputFile: return "录屏未生成有效文件，请检查屏幕录制权限"
        case .failedToStart(let msg): return "启动录屏失败：\(msg)"
        }
    }
}

@available(macOS 15.0, *)
final class ScreenRecordingEngine: NSObject, SCRecordingOutputDelegate, SCStreamDelegate {
    private static let windowBackdropColor = CGColor(srgbRed: 0.08, green: 0.08, blue: 0.09, alpha: 1.0)

    let probe = AudioProbe()
    let hud = AudioHUD()
    private var stream: SCStream?
    private var recordingOutput: SCRecordingOutput?
    private var stagingURL: URL?
    private var finalURL: URL?
    private var stopTimeoutWorkItem: DispatchWorkItem?
    private var onStarted: (() -> Void)?
    private var onFinished: ((Result<URL, Error>) -> Void)?
    private var didDeliverFinished = false
    private var didDeliverStarted = false

    private(set) var isRecording: Bool = false
    private(set) var isStopping: Bool = false

    func startRecording(
        target: ScreenRecordTarget,
        outputDir: URL,
        timestamp: String,
        canvasWindowNumber: Int,
        includeMic: Bool,
        includeSystemAudio: Bool,
        onStarted: @escaping () -> Void,
        onFinished: @escaping (Result<URL, Error>) -> Void
    ) {
        guard !isRecording && !isStopping else { return }

        self.onStarted = onStarted
        self.onFinished = onFinished
        self.didDeliverFinished = false
        self.didDeliverStarted = false
        self.isRecording = true
        self.isStopping = false

        try? FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        let destURL = outputDir.appendingPathComponent("screen-\(timestamp).mp4")
        let tempURL = outputDir.appendingPathComponent(".recording-screen-\(timestamp).mp4")
        try? FileManager.default.removeItem(at: tempURL)
        try? FileManager.default.removeItem(at: destURL)
        self.stagingURL = tempURL
        self.finalURL = destURL

        let myPID = ProcessInfo.processInfo.processIdentifier
        let canvasWID = CGWindowID(max(0, canvasWindowNumber))

        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                let myApp = content.applications.first(where: { $0.processID == myPID })
                let canvasSCWin = canvasWID > 0 ? content.windows.first(where: { $0.windowID == canvasWID }) : nil

                let filter: SCContentFilter
                let config = SCStreamConfiguration()
                config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
                config.showsCursor = true
                config.scalesToFit = false
                config.preservesAspectRatio = true
                config.capturesAudio = includeSystemAudio
                config.excludesCurrentProcessAudio = true
                config.captureMicrophone = includeMic
                if includeMic, let defaultMic = AVCaptureDevice.default(for: .audio) {
                    config.microphoneCaptureDeviceID = defaultMic.uniqueID
                }

                switch target {
                case .fullScreen(let screen):
                    let wantedID = screenDisplayID(screen)
                    guard let scDisplay = content.displays.first(where: { $0.displayID == wantedID }) ?? content.displays.first else {
                        throw ScreenRecordingError.displayNotFound
                    }
                    let excludedApps = myApp.map { [$0] } ?? []
                    let exceptedWins = canvasSCWin.map { [$0] } ?? []
                    filter = SCContentFilter(display: scDisplay, excludingApplications: excludedApps, exceptingWindows: exceptedWins)
                    filter.includeMenuBar = true
                    let scale = CGFloat(max(1.0, filter.pointPixelScale))
                    config.width = max(2, Int(round(CGFloat(scDisplay.width) * scale)) & ~1)
                    config.height = max(2, Int(round(CGFloat(scDisplay.height) * scale)) & ~1)

                case .region(let rectAppKit, let screen):
                    let wantedID = screenDisplayID(screen)
                    guard let scDisplay = content.displays.first(where: { $0.displayID == wantedID }) ?? content.displays.first else {
                        throw ScreenRecordingError.displayNotFound
                    }
                    let dispW = CGFloat(scDisplay.width)
                    let dispH = CGFloat(scDisplay.height)
                    let localX = max(0, min(dispW - 16, rectAppKit.origin.x - screen.frame.origin.x))
                    let localY = max(0, min(dispH - 16, screen.frame.maxY - rectAppKit.maxY))
                    let localW = max(16, min(dispW - localX, rectAppKit.width))
                    let localH = max(16, min(dispH - localY, rectAppKit.height))
                    guard localW >= 16, localH >= 16 else {
                        throw ScreenRecordingError.invalidCaptureRect
                    }
                    let excludedApps = myApp.map { [$0] } ?? []
                    let exceptedWins = canvasSCWin.map { [$0] } ?? []
                    filter = SCContentFilter(display: scDisplay, excludingApplications: excludedApps, exceptingWindows: exceptedWins)
                    filter.includeMenuBar = true
                    let scale = CGFloat(max(1.0, filter.pointPixelScale))
                    config.sourceRect = CGRect(x: localX, y: localY, width: localW, height: localH)
                    config.width = max(2, Int(round(localW * scale)) & ~1)
                    config.height = max(2, Int(round(localH * scale)) & ~1)

                case .window(let windowID, let fallbackFrameCG, let preferredDisplayID, _):
                    guard let targetWin = content.windows.first(where: { $0.windowID == windowID }) else {
                        throw ScreenRecordingError.windowNotFound
                    }
                    let winFrame = targetWin.frame.isEmpty ? fallbackFrameCG : targetWin.frame
                    let scDisplay: SCDisplay? = {
                        var best: SCDisplay?
                        var bestArea: CGFloat = 0
                        for d in content.displays {
                            let inter = winFrame.intersection(d.frame)
                            if !inter.isNull && !inter.isEmpty {
                                let area = inter.width * inter.height
                                if area > bestArea {
                                    bestArea = area
                                    best = d
                                }
                            }
                        }
                        return best
                            ?? content.displays.first(where: { $0.displayID == preferredDisplayID })
                            ?? content.displays.first
                    }()
                    guard let display = scDisplay else {
                        throw ScreenRecordingError.displayNotFound
                    }
                    let includedWins = canvasSCWin.map { [targetWin, $0] } ?? [targetWin]
                    filter = SCContentFilter(display: display, including: includedWins)
                    filter.includeMenuBar = false
                    let clamped = winFrame.intersection(display.frame)
                    guard !clamped.isNull, clamped.width >= 16, clamped.height >= 16 else {
                        throw ScreenRecordingError.invalidCaptureRect
                    }
                    let localX = max(0, clamped.origin.x - display.frame.origin.x)
                    let localY = max(0, clamped.origin.y - display.frame.origin.y)
                    let localW = max(16, min(CGFloat(display.width) - localX, clamped.width))
                    let localH = max(16, min(CGFloat(display.height) - localY, clamped.height))
                    let scale = CGFloat(max(1.0, filter.pointPixelScale))
                    config.sourceRect = CGRect(x: localX, y: localY, width: localW, height: localH)
                    config.width = max(2, Int(round(localW * scale)) & ~1)
                    config.height = max(2, Int(round(localH * scale)) & ~1)
                    config.backgroundColor = Self.windowBackdropColor
                }

                let recConfig = SCRecordingOutputConfiguration()
                recConfig.outputURL = tempURL
                recConfig.outputFileType = .mp4
                recConfig.videoCodecType = .h264
                if #available(macOS 27.0, *) {
                    recConfig.mixesAudioWithMicrophone = true
                }

                let recOutput = SCRecordingOutput(configuration: recConfig, delegate: self)
                let newStream = SCStream(filter: filter, configuration: config, delegate: self)
                if includeMic {
                    try newStream.addStreamOutput(self.probe, type: .microphone, sampleHandlerQueue: self.probe.queue)
                }
                if includeSystemAudio {
                    try newStream.addStreamOutput(self.probe, type: .audio, sampleHandlerQueue: self.probe.queue)
                }
                try newStream.addRecordingOutput(recOutput)

                await MainActor.run {
                    self.stream = newStream
                    self.recordingOutput = recOutput
                }

                try await newStream.startCapture()

                await MainActor.run {
                    self.deliverStartedIfNeeded()
                }
            } catch {
                await MainActor.run {
                    self.finalizeWithError(error)
                }
            }
        }
    }

    func stopRecording() {
        guard isRecording, !isStopping else { return }
        isStopping = true

        stopTimeoutWorkItem?.cancel()
        let timeoutItem = DispatchWorkItem { [weak self] in
            guard let self = self, !self.didDeliverFinished else { return }
            self.forceTearDownAfterTimeout()
        }
        stopTimeoutWorkItem = timeoutItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0, execute: timeoutItem)

        if let s = stream, let output = recordingOutput {
            do {
                try s.removeRecordingOutput(output)
            } catch {
                Task {
                    try? await s.stopCapture()
                    await MainActor.run {
                        self.finalizeRecordingOutput(error: nil)
                    }
                }
            }
        } else if let s = stream {
            Task {
                try? await s.stopCapture()
                await MainActor.run {
                    self.finalizeRecordingOutput(error: nil)
                }
            }
        } else {
            finalizeWithError(ScreenRecordingError.emptyOutputFile)
        }
    }

    // MARK: - SCRecordingOutputDelegate

    func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        DispatchQueue.main.async { [weak self] in
            self?.deliverStartedIfNeeded()
        }
    }

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        DispatchQueue.main.async { [weak self] in
            self?.finalizeRecordingOutput(error: nil)
        }
    }

    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
        DispatchQueue.main.async { [weak self] in
            self?.finalizeRecordingOutput(error: error)
        }
    }

    // MARK: - SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, !self.didDeliverFinished else { return }
            self.finalizeRecordingOutput(error: error)
        }
    }

    // MARK: - Internal Finalization

    private func deliverStartedIfNeeded() {
        guard !didDeliverStarted, !didDeliverFinished else { return }
        didDeliverStarted = true
        onStarted?()
    }

    private func forceTearDownAfterTimeout() {
        let activeStream = stream
        Task {
            try? await activeStream?.stopCapture()
            await MainActor.run {
                self.finalizeRecordingOutput(error: nil)
            }
        }
    }

    private func finalizeRecordingOutput(error: Error?) {
        guard !didDeliverFinished else { return }
        didDeliverFinished = true
        stopTimeoutWorkItem?.cancel()
        stopTimeoutWorkItem = nil

        let activeStream = stream
        stream = nil
        recordingOutput = nil
        isRecording = false
        isStopping = false

        if let s = activeStream {
            Task { try? await s.stopCapture() }
        }

        let fm = FileManager.default
        let tempURL = stagingURL
        let destURL = finalURL
        stagingURL = nil
        finalURL = nil

        let callback = onFinished
        onFinished = nil
        onStarted = nil

        if let tempURL = tempURL, fm.fileExists(atPath: tempURL.path) {
            let size = (try? fm.attributesOfItem(atPath: tempURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            if size > 0 {
                var publishedURL = tempURL
                if let destURL = destURL, destURL != tempURL {
                    try? fm.removeItem(at: destURL)
                    do {
                        try fm.moveItem(at: tempURL, to: destURL)
                        publishedURL = destURL
                    } catch {
                        // Fallback to staging URL if atomic rename fails
                    }
                }
                callback?(.success(publishedURL))
                return
            }
            try? fm.removeItem(at: tempURL)
        }

        callback?(.failure(error ?? ScreenRecordingError.emptyOutputFile))
    }

    private func finalizeWithError(_ error: Error) {
        finalizeRecordingOutput(error: error)
    }
}

// MARK: - Window Picker Session (macOS ⌘⇧5-style Hover Highlight)

private struct PickableWindowInfo {
    let windowID: CGWindowID
    let frameCG: CGRect
    let frameAppKit: NSRect
    let displayID: CGDirectDisplayID
    let appName: String
    let title: String
    let icon: NSImage?
}

final class WindowPickerSession {
    private let onSelect: (ScreenRecordTarget) -> Void
    private let onCancel: () -> Void
    private var overlays: [WindowPickerOverlayPanel] = []
    private var candidates: [PickableWindowInfo] = []
    private var hoveredWindow: PickableWindowInfo?
    private var localKeyMonitor: Any?
    private var globalKeyMonitor: Any?
    private var isActive = false

    init(onSelect: @escaping (ScreenRecordTarget) -> Void, onCancel: @escaping () -> Void) {
        self.onSelect = onSelect
        self.onCancel = onCancel
    }

    func begin() {
        guard !isActive else { return }
        isActive = true

        let myPID = ProcessInfo.processInfo.processIdentifier

        for screen in NSScreen.screens {
            let panel = WindowPickerOverlayPanel(screen: screen)
            panel.pickerView.onMouseMoved = { [weak self] globalPt in
                self?.updateHover(atAppKitPoint: globalPt)
            }
            panel.pickerView.onLeftClick = { [weak self] globalPt in
                self?.handleClick(atAppKitPoint: globalPt)
            }
            panel.pickerView.onRightClick = { [weak self] in
                self?.cancel()
            }
            panel.orderFrontRegardless()
            overlays.append(panel)
        }

        overlays.first?.makeKey()
        NSCursor.pointingHand.push()

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Escape
                self?.cancel()
                return nil
            }
            return event
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                DispatchQueue.main.async { self?.cancel() }
            }
        }

        Task {
            let loaded = await Self.loadPickableWindows(excludingPID: myPID)
            await MainActor.run {
                guard self.isActive else { return }
                self.candidates = loaded
                self.updateHover(atAppKitPoint: NSEvent.mouseLocation)
            }
        }
    }

    func cancel() {
        guard isActive else { return }
        tearDown()
        onCancel()
    }

    private func tearDown() {
        isActive = false
        NSCursor.pop()
        NSCursor.arrow.set()
        if let m = localKeyMonitor { NSEvent.removeMonitor(m); localKeyMonitor = nil }
        if let m = globalKeyMonitor { NSEvent.removeMonitor(m); globalKeyMonitor = nil }
        for panel in overlays {
            panel.orderOut(nil)
            panel.close()
        }
        overlays.removeAll()
        candidates.removeAll()
        hoveredWindow = nil
    }

    private func updateHover(atAppKitPoint pt: NSPoint) {
        guard isActive else { return }
        let cgPt = appKitPointToCG(pt)
        let hit = candidates.first { $0.frameCG.contains(cgPt) }
        if hit?.windowID == hoveredWindow?.windowID { return }
        hoveredWindow = hit
        for panel in overlays {
            panel.pickerView.hoveredWindow = hit
        }
    }

    private func handleClick(atAppKitPoint pt: NSPoint) {
        guard isActive else { return }
        updateHover(atAppKitPoint: pt)
        guard let target = hoveredWindow else { return }
        tearDown()
        onSelect(.window(
            windowID: target.windowID,
            windowFrameCG: target.frameCG,
            displayID: target.displayID,
            appName: target.appName
        ))
    }

    private static func loadPickableWindows(excludingPID: pid_t) async -> [PickableWindowInfo] {
        // Strict front-to-back z-order from WindowServer
        var zOrder: [CGWindowID: Int] = [:]
        if let rawList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for (idx, info) in rawList.enumerated() {
                if let num = info[kCGWindowNumber as String] as? NSNumber {
                    zOrder[CGWindowID(num.uint32Value)] = idx
                }
            }
        }

        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else {
            return []
        }

        let displays = content.displays
        var results: [(Int, PickableWindowInfo)] = []

        for win in content.windows {
            guard win.isOnScreen,
                  win.windowLayer == 0,
                  win.frame.width >= 60,
                  win.frame.height >= 60 else { continue }
            guard let app = win.owningApplication, app.processID != excludingPID else { continue }
            // Skip invisible system helper windows without name
            let appName = app.applicationName.trimmingCharacters(in: .whitespacesAndNewlines)
            if appName.isEmpty { continue }

            let rank = zOrder[win.windowID] ?? Int.max
            var bestDisplayID = CGMainDisplayID()
            var bestArea: CGFloat = 0
            for d in displays {
                let inter = win.frame.intersection(d.frame)
                if !inter.isNull && !inter.isEmpty {
                    let area = inter.width * inter.height
                    if area > bestArea {
                        bestArea = area
                        bestDisplayID = d.displayID
                    }
                }
            }

            let icon = NSRunningApplication(processIdentifier: app.processID)?.icon
            let info = PickableWindowInfo(
                windowID: win.windowID,
                frameCG: win.frame,
                frameAppKit: cgRectToAppKit(win.frame),
                displayID: bestDisplayID,
                appName: appName,
                title: (win.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                icon: icon
            )
            results.append((rank, info))
        }

        return results.sorted { $0.0 < $1.0 }.map { $0.1 }
    }
}

private final class WindowPickerOverlayPanel: NSPanel {
    let targetScreen: NSScreen
    let pickerView: WindowPickerOverlayView

    init(screen: NSScreen) {
        self.targetScreen = screen
        self.pickerView = WindowPickerOverlayView(frame: NSRect(origin: .zero, size: screen.frame.size), screen: screen)
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        acceptsMouseMovedEvents = true
        ignoresMouseEvents = false
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 5)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        contentView = pickerView
    }

    override var canBecomeKey: Bool { true }
}

private final class WindowPickerOverlayView: NSView {
    let screen: NSScreen
    var onMouseMoved: ((NSPoint) -> Void)?
    var onLeftClick: ((NSPoint) -> Void)?
    var onRightClick: (() -> Void)?

    var hoveredWindow: PickableWindowInfo? {
        didSet { needsDisplay = true }
    }

    private var trackingAreaRef: NSTrackingArea?

    init(frame: NSRect, screen: NSScreen) {
        self.screen = screen
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = trackingAreaRef { removeTrackingArea(old) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseMoved(with event: NSEvent) {
        onMouseMoved?(NSEvent.mouseLocation)
    }

    override func mouseDown(with event: NSEvent) {
        onLeftClick?(NSEvent.mouseLocation)
    }

    override func rightMouseDown(with event: NSEvent) {
        onRightClick?()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // Compute local cut-out rect if hovered window intersects this screen
        var localCutout: NSRect?
        if let hw = hoveredWindow {
            let inter = hw.frameAppKit.intersection(screen.frame)
            if !inter.isNull && !inter.isEmpty {
                localCutout = NSRect(
                    x: inter.origin.x - screen.frame.origin.x,
                    y: inter.origin.y - screen.frame.origin.y,
                    width: inter.width,
                    height: inter.height
                )
            }
        }

        // Scrim with even-odd cut-out
        ctx.saveGState()
        let scrimPath = CGMutablePath()
        scrimPath.addRect(bounds)
        if let cut = localCutout {
            scrimPath.addPath(CGPath(roundedRect: cut, cornerWidth: 10, cornerHeight: 10, transform: nil))
        }
        ctx.addPath(scrimPath)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.18).cgColor)
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()

        guard let hw = hoveredWindow, let cut = localCutout else { return }

        // Crisp Apple blue highlight border around window
        let borderRect = cut.insetBy(dx: 1.25, dy: 1.25)
        let borderPath = NSBezierPath(roundedRect: borderRect, xRadius: 10, yRadius: 10)
        NSColor(srgbRed: 0.04, green: 0.52, blue: 1.0, alpha: 0.95).setStroke()
        borderPath.lineWidth = 2.5
        borderPath.stroke()

        // Inner subtle white hairline for high contrast on dark windows
        let innerRect = cut.insetBy(dx: 3.0, dy: 3.0)
        if innerRect.width > 12 && innerRect.height > 12 {
            let innerPath = NSBezierPath(roundedRect: innerRect, xRadius: 8.5, yRadius: 8.5)
            NSColor.white.withAlphaComponent(0.45).setStroke()
            innerPath.lineWidth = 0.8
            innerPath.stroke()
        }

        // Compact frosted pill badge showing App Icon + App Name (· Window Title)
        let labelText: String = {
            if !hw.title.isEmpty && hw.title != hw.appName {
                let combined = "\(hw.appName) · \(hw.title)"
                return combined.count > 36 ? String(combined.prefix(35)) + "…" : combined
            }
            return hw.appName
        }()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let textSize = (labelText as NSString).size(withAttributes: attrs)
        let iconSize: CGFloat = hw.icon != nil ? 16.0 : 0.0
        let iconGap: CGFloat = hw.icon != nil ? 6.0 : 0.0
        let padX: CGFloat = 12.0
        let pillW = min(max(cut.width - 24, 96), padX * 2 + iconSize + iconGap + ceil(textSize.width))
        let pillH: CGFloat = 28.0
        let pillX = round(cut.midX - pillW * 0.5)
        let pillY = round(min(bounds.maxY - pillH - 12, max(bounds.minY + 12, cut.maxY - pillH - 14)))
        let pillRect = NSRect(x: pillX, y: pillY, width: pillW, height: pillH)

        ctx.saveGState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.32)
        shadow.shadowBlurRadius = 10
        shadow.shadowOffset = NSSize(width: 0, height: -2)
        shadow.set()

        let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: pillH * 0.5, yRadius: pillH * 0.5)
        NSColor(srgbRed: 0.11, green: 0.11, blue: 0.13, alpha: 0.84).setFill()
        pillPath.fill()
        ctx.restoreGState()

        NSColor.white.withAlphaComponent(0.18).setStroke()
        pillPath.lineWidth = 0.8
        pillPath.stroke()

        var cursorX = pillRect.minX + padX
        if let icon = hw.icon {
            let iconRect = NSRect(x: cursorX, y: round(pillRect.midY - iconSize * 0.5), width: iconSize, height: iconSize)
            icon.draw(in: iconRect)
            cursorX += iconSize + iconGap
        }
        let availableTextW = max(20, pillRect.maxX - padX - cursorX)
        let textRect = NSRect(x: cursorX, y: round(pillRect.midY - textSize.height * 0.5) - 0.5, width: availableTextW, height: textSize.height + 2)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        var drawAttrs = attrs
        drawAttrs[.paragraphStyle] = style
        (labelText as NSString).draw(in: textRect, withAttributes: drawAttrs)
    }
}

// MARK: - Region Picker Session (macOS ⌘⇧5-style Drag, Adjust & Start)

final class RegionPickerSession {
    private let onSelect: (ScreenRecordTarget) -> Void
    private let onCancel: () -> Void
    private var overlays: [RegionPickerOverlayPanel] = []
    private var activeScreen: NSScreen?
    private var selectionRectLocal: NSRect?
    private var localKeyMonitor: Any?
    private var globalKeyMonitor: Any?
    private var isActive = false

    init(onSelect: @escaping (ScreenRecordTarget) -> Void, onCancel: @escaping () -> Void) {
        self.onSelect = onSelect
        self.onCancel = onCancel
    }

    func begin() {
        guard !isActive else { return }
        isActive = true

        for screen in NSScreen.screens {
            let panel = RegionPickerOverlayPanel(screen: screen)
            panel.regionView.onSelectionChanged = { [weak self, weak panel] rectLocal in
                guard let self = self, let panel = panel else { return }
                self.activeScreen = panel.targetScreen
                self.selectionRectLocal = rectLocal
                // Clear any stale selection on other displays
                for other in self.overlays where other !== panel {
                    other.regionView.clearSelection()
                }
            }
            panel.regionView.onConfirm = { [weak self] in
                self?.confirmSelection()
            }
            panel.regionView.onCancel = { [weak self] in
                self?.cancel()
            }
            panel.orderFrontRegardless()
            overlays.append(panel)
        }

        overlays.first?.makeKey()
        NSCursor.crosshair.push()

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self else { return event }
            switch event.keyCode {
            case 53: // Escape
                self.cancel()
                return nil
            case 36, 76, 49: // Return, Enter, Space
                if self.selectionRectLocal != nil {
                    self.confirmSelection()
                    return nil
                }
            default:
                break
            }
            return event
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                DispatchQueue.main.async { self?.cancel() }
            }
        }
    }

    func cancel() {
        guard isActive else { return }
        tearDown()
        onCancel()
    }

    private func confirmSelection() {
        guard isActive, let screen = activeScreen, let localRect = selectionRectLocal,
              localRect.width >= 32, localRect.height >= 32 else { return }
        let globalAppKit = NSRect(
            x: screen.frame.origin.x + localRect.origin.x,
            y: screen.frame.origin.y + localRect.origin.y,
            width: localRect.width,
            height: localRect.height
        )
        tearDown()
        onSelect(.region(rectAppKit: globalAppKit, screen: screen))
    }

    private func tearDown() {
        isActive = false
        NSCursor.pop()
        NSCursor.arrow.set()
        if let m = localKeyMonitor { NSEvent.removeMonitor(m); localKeyMonitor = nil }
        if let m = globalKeyMonitor { NSEvent.removeMonitor(m); globalKeyMonitor = nil }
        for panel in overlays {
            panel.orderOut(nil)
            panel.close()
        }
        overlays.removeAll()
        activeScreen = nil
        selectionRectLocal = nil
    }
}

private final class RegionPickerOverlayPanel: NSPanel {
    let targetScreen: NSScreen
    let regionView: RegionPickerOverlayView

    init(screen: NSScreen) {
        self.targetScreen = screen
        self.regionView = RegionPickerOverlayView(frame: NSRect(origin: .zero, size: screen.frame.size), screen: screen)
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        acceptsMouseMovedEvents = true
        ignoresMouseEvents = false
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 5)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        contentView = regionView
    }

    override var canBecomeKey: Bool { true }
}

private final class RegionPickerOverlayView: NSView {
    private enum DragMode {
        case none
        case creating(anchor: NSPoint)
        case moving(startMouse: NSPoint, startRect: NSRect)
        case resizing(handle: ResizeHandle, startMouse: NSPoint, startRect: NSRect)
    }

    private enum ResizeHandle: CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    }

    let screen: NSScreen
    var onSelectionChanged: ((NSRect?) -> Void)?
    var onConfirm: (() -> Void)?
    var onCancel: (() -> Void)?

    private var selectionRect: NSRect?
    private var dragMode: DragMode = .none
    private var isFinalizedSelection = false
    private var startButtonRect: NSRect = .zero
    private var cancelButtonRect: NSRect = .zero
    private var actionBarRect: NSRect = .zero
    private var hoveredButton: Int = 0 // 0 = none, 1 = start, 2 = cancel
    private var trackingAreaRef: NSTrackingArea?

    private let minSide: CGFloat = 32.0

    init(frame: NSRect, screen: NSScreen) {
        self.screen = screen
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func clearSelection() {
        selectionRect = nil
        isFinalizedSelection = false
        dragMode = .none
        actionBarRect = .zero
        startButtonRect = .zero
        cancelButtonRect = .zero
        hoveredButton = 0
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = trackingAreaRef { removeTrackingArea(old) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let prevHover = hoveredButton
        if isFinalizedSelection && startButtonRect.contains(pt) {
            hoveredButton = 1
            NSCursor.pointingHand.set()
        } else if isFinalizedSelection && cancelButtonRect.contains(pt) {
            hoveredButton = 2
            NSCursor.pointingHand.set()
        } else {
            hoveredButton = 0
            if let rect = selectionRect, isFinalizedSelection {
                if let handle = hitTestHandle(at: pt, in: rect) {
                    cursor(for: handle).set()
                } else if rect.contains(pt) {
                    NSCursor.openHand.set()
                } else {
                    NSCursor.crosshair.set()
                }
            } else {
                NSCursor.crosshair.set()
            }
        }
        if prevHover != hoveredButton {
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        let pt = convert(event.locationInWindow, from: nil)

        if isFinalizedSelection {
            if startButtonRect.contains(pt) {
                onConfirm?()
                return
            }
            if cancelButtonRect.contains(pt) {
                onCancel?()
                return
            }
            if let rect = selectionRect {
                if let handle = hitTestHandle(at: pt, in: rect) {
                    dragMode = .resizing(handle: handle, startMouse: pt, startRect: rect)
                    return
                }
                if rect.contains(pt) {
                    dragMode = .moving(startMouse: pt, startRect: rect)
                    NSCursor.closedHand.set()
                    return
                }
            }
        }

        isFinalizedSelection = false
        dragMode = .creating(anchor: pt)
        selectionRect = NSRect(origin: pt, size: .zero)
        onSelectionChanged?(nil)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = clampPoint(convert(event.locationInWindow, from: nil))
        switch dragMode {
        case .none:
            return
        case .creating(let anchor):
            let x = min(anchor.x, pt.x)
            let y = min(anchor.y, pt.y)
            let w = abs(pt.x - anchor.x)
            let h = abs(pt.y - anchor.y)
            selectionRect = NSRect(x: round(x), y: round(y), width: round(w), height: round(h))
            needsDisplay = true
        case .moving(let startMouse, let startRect):
            let dx = pt.x - startMouse.x
            let dy = pt.y - startMouse.y
            let nx = max(bounds.minX, min(bounds.maxX - startRect.width, startRect.origin.x + dx))
            let ny = max(bounds.minY, min(bounds.maxY - startRect.height, startRect.origin.y + dy))
            selectionRect = NSRect(x: round(nx), y: round(ny), width: startRect.width, height: startRect.height)
            onSelectionChanged?(selectionRect)
            needsDisplay = true
        case .resizing(let handle, let startMouse, let startRect):
            let dx = pt.x - startMouse.x
            let dy = pt.y - startMouse.y
            var minX = startRect.minX
            var maxX = startRect.maxX
            var minY = startRect.minY
            var maxY = startRect.maxY

            switch handle {
            case .topLeft:
                minX = min(maxX - minSide, max(bounds.minX, startRect.minX + dx))
                maxY = max(minY + minSide, min(bounds.maxY, startRect.maxY + dy))
            case .top:
                maxY = max(minY + minSide, min(bounds.maxY, startRect.maxY + dy))
            case .topRight:
                maxX = max(minX + minSide, min(bounds.maxX, startRect.maxX + dx))
                maxY = max(minY + minSide, min(bounds.maxY, startRect.maxY + dy))
            case .right:
                maxX = max(minX + minSide, min(bounds.maxX, startRect.maxX + dx))
            case .bottomRight:
                maxX = max(minX + minSide, min(bounds.maxX, startRect.maxX + dx))
                minY = min(maxY - minSide, max(bounds.minY, startRect.minY + dy))
            case .bottom:
                minY = min(maxY - minSide, max(bounds.minY, startRect.minY + dy))
            case .bottomLeft:
                minX = min(maxX - minSide, max(bounds.minX, startRect.minX + dx))
                minY = min(maxY - minSide, max(bounds.minY, startRect.minY + dy))
            case .left:
                minX = min(maxX - minSide, max(bounds.minX, startRect.minX + dx))
            }

            selectionRect = NSRect(x: round(minX), y: round(minY), width: round(maxX - minX), height: round(maxY - minY))
            onSelectionChanged?(selectionRect)
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        switch dragMode {
        case .creating:
            if let rect = selectionRect, rect.width >= minSide, rect.height >= minSide {
                isFinalizedSelection = true
                onSelectionChanged?(rect)
            } else {
                selectionRect = nil
                isFinalizedSelection = false
                onSelectionChanged?(nil)
            }
        case .moving, .resizing:
            isFinalizedSelection = (selectionRect != nil)
            onSelectionChanged?(selectionRect)
            NSCursor.openHand.set()
        case .none:
            break
        }
        dragMode = .none
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancel?()
    }

    private func clampPoint(_ pt: NSPoint) -> NSPoint {
        NSPoint(
            x: max(bounds.minX, min(bounds.maxX, pt.x)),
            y: max(bounds.minY, min(bounds.maxY, pt.y))
        )
    }

    private func handleCenter(_ handle: ResizeHandle, in r: NSRect) -> NSPoint {
        switch handle {
        case .topLeft: return NSPoint(x: r.minX, y: r.maxY)
        case .top: return NSPoint(x: r.midX, y: r.maxY)
        case .topRight: return NSPoint(x: r.maxX, y: r.maxY)
        case .right: return NSPoint(x: r.maxX, y: r.midY)
        case .bottomRight: return NSPoint(x: r.maxX, y: r.minY)
        case .bottom: return NSPoint(x: r.midX, y: r.minY)
        case .bottomLeft: return NSPoint(x: r.minX, y: r.minY)
        case .left: return NSPoint(x: r.minX, y: r.midY)
        }
    }

    private func hitTestHandle(at pt: NSPoint, in rect: NSRect) -> ResizeHandle? {
        let radius: CGFloat = 10.0
        for handle in ResizeHandle.allCases {
            let c = handleCenter(handle, in: rect)
            if hypot(pt.x - c.x, pt.y - c.y) <= radius {
                return handle
            }
        }
        return nil
    }

    private func cursor(for handle: ResizeHandle) -> NSCursor {
        switch handle {
        case .left, .right: return .resizeLeftRight
        case .top, .bottom: return .resizeUpDown
        case .topLeft, .bottomRight, .topRight, .bottomLeft: return .crosshair
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // Dim scrim with even-odd cut-out
        ctx.saveGState()
        let scrim = CGMutablePath()
        scrim.addRect(bounds)
        if let rect = selectionRect, rect.width > 1, rect.height > 1 {
            scrim.addRect(rect)
        }
        ctx.addPath(scrim)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.28).cgColor)
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()

        guard let rect = selectionRect, rect.width > 1, rect.height > 1 else {
            actionBarRect = .zero
            startButtonRect = .zero
            cancelButtonRect = .zero
            return
        }

        // Crisp dark outline + dashed white border (high visibility on any wallpaper)
        let strokeRect = rect.insetBy(dx: -0.75, dy: -0.75)
        let darkBorder = NSBezierPath(rect: strokeRect)
        NSColor.black.withAlphaComponent(0.42).setStroke()
        darkBorder.lineWidth = 1.6
        darkBorder.stroke()

        let dashBorder = NSBezierPath(rect: strokeRect)
        dashBorder.setLineDash([5.0, 4.0], count: 2, phase: 0)
        NSColor.white.withAlphaComponent(0.95).setStroke()
        dashBorder.lineWidth = 1.5
        dashBorder.stroke()

        // 8 resize handles
        for handle in ResizeHandle.allCases {
            let c = handleCenter(handle, in: rect)
            let dotRect = NSRect(x: c.x - 4.0, y: c.y - 4.0, width: 8.0, height: 8.0)
            let dot = NSBezierPath(ovalIn: dotRect)
            NSColor.white.setFill()
            dot.fill()
            NSColor.black.withAlphaComponent(0.38).setStroke()
            dot.lineWidth = 1.0
            dot.stroke()
        }

        // Compact live dimension badge above top-left of selection (flips inside if near top edge)
        let scale = screen.backingScaleFactor
        let pxW = Int(round(rect.width * scale))
        let pxH = Int(round(rect.height * scale))
        let sizeText = "\(pxW) × \(pxH)"
        let sizeAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11.0, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let ts = (sizeText as NSString).size(withAttributes: sizeAttrs)
        let badgeW = ceil(ts.width) + 14.0
        let badgeH: CGFloat = 22.0
        let badgeX = min(bounds.maxX - badgeW - 8, max(bounds.minX + 8, rect.minX))
        let preferredAboveY = rect.maxY + 8
        let badgeY = (preferredAboveY + badgeH <= bounds.maxY - 8)
            ? preferredAboveY
            : max(bounds.minY + 8, rect.maxY - badgeH - 8)
        let badgeRect = NSRect(x: round(badgeX), y: round(badgeY), width: badgeW, height: badgeH)
        let badgePath = NSBezierPath(roundedRect: badgeRect, xRadius: 6, yRadius: 6)
        NSColor(srgbRed: 0.10, green: 0.10, blue: 0.12, alpha: 0.78).setFill()
        badgePath.fill()
        (sizeText as NSString).draw(
            at: NSPoint(x: badgeRect.minX + 7, y: round(badgeRect.midY - ts.height * 0.5)),
            withAttributes: sizeAttrs
        )

        // Minimal 2-button action pill when finalized
        if isFinalizedSelection {
            let barW: CGFloat = 140.0
            let barH: CGFloat = 36.0
            let gap: CGFloat = 10.0

            var barX = round(rect.midX - barW * 0.5)
            barX = max(bounds.minX + 12, min(bounds.maxX - barW - 12, barX))

            let barY: CGFloat
            if rect.minY - gap - barH >= bounds.minY + 12 {
                barY = round(rect.minY - gap - barH)
            } else if rect.maxY + gap + barH <= bounds.maxY - 12 {
                barY = round(rect.maxY + gap)
            } else {
                barY = round(max(bounds.minY + 12, rect.minY + 12))
            }

            actionBarRect = NSRect(x: barX, y: barY, width: barW, height: barH)
            startButtonRect = NSRect(x: barX + 5, y: barY + 4, width: 96, height: 28)
            cancelButtonRect = NSRect(x: barX + 107, y: barY + 4, width: 28, height: 28)

            ctx.saveGState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.36)
            shadow.shadowBlurRadius = 12
            shadow.shadowOffset = NSSize(width: 0, height: -2)
            shadow.set()

            let barPath = NSBezierPath(roundedRect: actionBarRect, xRadius: barH * 0.5, yRadius: barH * 0.5)
            NSColor(srgbRed: 0.11, green: 0.11, blue: 0.13, alpha: 0.88).setFill()
            barPath.fill()
            ctx.restoreGState()

            NSColor.white.withAlphaComponent(0.18).setStroke()
            barPath.lineWidth = 0.8
            barPath.stroke()

            // Start button (red pill)
            let startPath = NSBezierPath(roundedRect: startButtonRect, xRadius: 14, yRadius: 14)
            let startRed = hoveredButton == 1
                ? NSColor(srgbRed: 0.94, green: 0.23, blue: 0.23, alpha: 1.0)
                : NSColor(srgbRed: 0.86, green: 0.16, blue: 0.16, alpha: 1.0)
            startRed.setFill()
            startPath.fill()

            let startAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
            let startLabel = "开始录制"
            let slSize = (startLabel as NSString).size(withAttributes: startAttrs)
            let symCfg = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .semibold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
            let symImg = NSImage(systemSymbolName: "record.circle", accessibilityDescription: nil)?
                .withSymbolConfiguration(symCfg)
            let symW: CGFloat = symImg != nil ? 13.0 : 0.0
            let totalStartW = symW + (symW > 0 ? 4.5 : 0) + slSize.width
            var sx = round(startButtonRect.midX - totalStartW * 0.5)
            if let img = symImg {
                let imgRect = NSRect(x: sx, y: round(startButtonRect.midY - symW * 0.5), width: symW, height: symW)
                img.draw(in: imgRect)
                sx += symW + 4.5
            }
            (startLabel as NSString).draw(
                at: NSPoint(x: sx, y: round(startButtonRect.midY - slSize.height * 0.5)),
                withAttributes: startAttrs
            )

            // Cancel button (circular ✕)
            let cancelPath = NSBezierPath(ovalIn: cancelButtonRect)
            NSColor.white.withAlphaComponent(hoveredButton == 2 ? 0.22 : 0.10).setFill()
            cancelPath.fill()

            let xCfg = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [NSColor.white.withAlphaComponent(0.92)]))
            if let xImg = NSImage(systemSymbolName: "xmark", accessibilityDescription: "取消")?
                .withSymbolConfiguration(xCfg) {
                let sz = xImg.size
                xImg.draw(in: NSRect(
                    x: round(cancelButtonRect.midX - sz.width * 0.5),
                    y: round(cancelButtonRect.midY - sz.height * 0.5),
                    width: sz.width,
                    height: sz.height
                ))
            }
        } else {
            actionBarRect = .zero
            startButtonRect = .zero
            cancelButtonRect = .zero
        }
    }
}

// MARK: - Subtle Non-Captured Recording Border Overlay (Region Recording Only)

final class RecordingBorderOverlay {
    private var panel: NSPanel?
    private let rectAppKit: NSRect

    init(rectAppKit: NSRect) {
        self.rectAppKit = rectAppKit
    }

    func show() {
        close()
        let pad: CGFloat = 4.0
        let frame = rectAppKit.insetBy(dx: -pad, dy: -pad)
        let p = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.ignoresMouseEvents = true
        p.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.contentView = RecordingBorderView(frame: NSRect(origin: .zero, size: frame.size), inset: pad - 1.5)
        p.orderFrontRegardless()
        panel = p
    }

    func close() {
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
    }
}

private final class RecordingBorderView: NSView {
    private let inset: CGFloat

    init(frame: NSRect, inset: CGFloat) {
        self.inset = inset
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: inset, dy: inset)

        let outer = NSBezierPath(rect: r)
        NSColor.black.withAlphaComponent(0.32).setStroke()
        outer.lineWidth = 2.0
        outer.stroke()

        let inner = NSBezierPath(rect: r)
        inner.setLineDash([6.0, 5.0], count: 2, phase: 0)
        NSColor(srgbRed: 0.96, green: 0.30, blue: 0.30, alpha: 0.92).setStroke()
        inner.lineWidth = 1.5
        inner.stroke()
    }
}

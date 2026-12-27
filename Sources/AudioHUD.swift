import Cocoa

// Each column is one 100 ms peak. The newest value enters on the right.
private final class RecordingWaveform: NSView {
    private var history = Array(repeating: CGFloat.zero, count: 10)
    private var status = ""
    private let source: String
    private let icon: NSImageView
    private let enabled: Bool

    init(x: CGFloat, mic: Bool, enabled: Bool) {
        self.enabled = enabled
        source = mic ? "麦克风" : "系统声音"
        let symbol = mic ? (enabled ? "mic" : "mic.slash") : (enabled ? "speaker.wave.2" : "speaker.slash")
        icon = NSImageView(frame: NSRect(x: 0, y: 8, width: 18, height: 18))
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: source)
        icon.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        super.init(frame: NSRect(x: x, y: 0, width: 70, height: 34))
        addSubview(icon)
        setAccessibilityElement(true)
        setAccessibilityLabel(source)
        setAccessibilityRole(.levelIndicator)
        alphaValue = enabled ? 1 : 0.42
        update(peak: 0, message: "")
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(peak: Float, message: String) {
        let db = 20 * log10(max(0.0001, Double(peak)))
        let value = enabled ? CGFloat(min(1, max(0, (db + 80) / 80))) : 0
        let changed = status != message || history.contains(where: { $0 != value })
        status = message
        history.removeFirst()
        history.append(value)
        setAccessibilityValue(!enabled ? "已关" : message.isEmpty ? String(Int(value * 100)) + "%" : message)
        if changed { needsDisplay = true }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let ink = primaryGlassInk(self)
        icon.contentTintColor = status.isEmpty ? ink : .systemOrange
        if !status.isEmpty {
            (status as NSString).draw(at: NSPoint(x: 24, y: 10), withAttributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: ink
            ])
            return
        }
        for (i, value) in history.enumerated() {
            let h = 3 + (value * 16).rounded()
            let x = CGFloat(24 + i * 5)
            let color = value == 0 ? ink.withAlphaComponent(0.26)
                : NSColor.systemRed.withAlphaComponent(0.64 + CGFloat(i) * 0.04)
            color.setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: 17 - h / 2, width: 3, height: h),
                         xRadius: 1.5, yRadius: 1.5).fill()
        }
    }
}

@available(macOS 15.0, *)
final class AudioHUD {
    private var panel: NSPanel?
    private var timer: Timer?
    private var waves = [RecordingWaveform]()
    private var rebuild: (() -> Void)?
    func refreshGlass() { rebuild?() }
    private var lastFrame = [0.0, 0.0]
    private var lastSound = 0.0
    private var warned = false
    private var sawData = [false, false]
    private var sawSound = [false, false]
    func stop() {
        if timer != nil {
            NSLog("Vellum recording [mic, system] buffers=%@ signal=%@", String(describing: sawData), String(describing: sawSound))
        }
        timer?.invalidate()
        timer = nil
        panel?.orderOut(nil)
        panel = nil
        rebuild = nil
        waves.removeAll()
    }
    deinit { stop() }

    func show(probe: AudioProbe, anchor: NSWindow, screen: NSScreen?, mic: Bool, system: Bool,
              makeGlass: @escaping (NSRect) -> (NSView, NSView)?, warning: @escaping () -> Void) {
        guard mic || system else { return }
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 206, height: 54),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel = p
        p.isOpaque = false
        p.backgroundColor = .clear
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.level = anchor.level
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.hasShadow = false
        let enabled = [mic, system]
        waves = [RecordingWaveform(x: 12, mic: true, enabled: mic),
                 RecordingWaveform(x: 104, mic: false, enabled: system)]
        rebuild = { [weak self, weak anchor, weak p] in
            guard let self, let p, let anchor,
                  let (glass, holder) = makeGlass(NSRect(x: 10, y: 10, width: 186, height: 34)) else { return }
            p.appearance = anchor.appearance
            let wrapper = NSView(frame: NSRect(origin: .zero, size: p.frame.size))
            wrapper.addSubview(glass)
            let divider = NSBox(frame: NSRect(x: 92, y: 9, width: 2, height: 16))
            divider.boxType = .separator
            holder.addSubview(divider)
            for wave in self.waves {
                wave.removeFromSuperview()
                holder.addSubview(wave)
                wave.needsDisplay = true
            }
            p.contentView = wrapper
        }
        refreshGlass()
        let start = ProcessInfo.processInfo.systemUptime
        lastSound = start
        lastFrame = [start, start]
        let tick = Timer(timeInterval: 0.1, repeats: true) { [weak self, weak anchor] _ in
            guard let self, let anchor else { return }
            let (peaks, frames) = probe.drain()
            let now = ProcessInfo.processInfo.systemUptime
            if peaks[0] > 0.0001 { self.lastSound = now; self.warned = false }
            for i in 0...1 {
                if frames[i] { self.lastFrame[i] = now; self.sawData[i] = true }
                if peaks[i] > 0.0001 { self.sawSound[i] = true }
                let missing = now - self.lastFrame[i] > 2
                let quiet = i == 0 && now - self.lastSound > 10
                let state = !enabled[i] ? "" : missing ? "无数据" : quiet ? "无信号" : ""
                self.waves[i].update(peak: peaks[i], message: state)
            }
            if mic && !self.warned && now - self.lastSound > 10 {
                self.warned = true
                warning()
            }
            let a = anchor.frame
            let display = screen.flatMap { target in NSScreen.screens.first { $0 == target } } ?? anchor.screen
            guard let v = display?.visibleFrame else { return }
            let w = p.frame.width, h = p.frame.height
            var rect = NSRect(x: round(v.midX - w / 2), y: v.maxY - h, width: w, height: h)
            if anchor.isVisible && rect.insetBy(dx: 6, dy: 6).intersects(a) {
                rect.origin.y = max(v.minY, a.minY - h + 10)
            }
            let origin = rect.origin
            if p.frame.origin != origin { p.setFrameOrigin(origin) }
            if !p.isVisible { p.orderFrontRegardless() }
        }
        timer = tick
        RunLoop.main.add(tick, forMode: .common)
    }
}

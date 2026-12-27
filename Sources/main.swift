import Cocoa
import AVFoundation
import CoreGraphics
import Darwin
import QuartzCore
import ScreenCaptureKit

// MARK: - Data Models

enum BoardMode: Int {
    case passThrough = 0
    case annotate = 1
    case whiteboard = 2
}

enum DrawTool: Int {
    case pen = 0
    case highlighter = 1
    case arrow = 2
    case eraser = 3
    case hand = 4

    var displayName: String {
        switch self {
        case .hand: return "点按模式"
        case .pen: return "水笔"
        case .highlighter: return "荧光笔"
        case .arrow: return "箭头"
        case .eraser: return "橡皮"
        }
    }

    var isDrawingTool: Bool {
        self == .pen || self == .highlighter || self == .arrow
    }
}

enum GlassPalette: Int, CaseIterable {
    case clearLiquid = 0
    case oatCream = 1
    case mistyBlue = 2
    case driedRose = 3
    case sageGreen = 4
    case duskLavender = 5

    func tintColor(isDark: Bool) -> NSColor {
        if isDark {
            switch self {
            case .clearLiquid: return NSColor(srgbRed: 0.14, green: 0.14, blue: 0.16, alpha: 1.0)
            case .oatCream: return NSColor(srgbRed: 0.24, green: 0.22, blue: 0.19, alpha: 1.0)
            case .mistyBlue: return NSColor(srgbRed: 0.16, green: 0.21, blue: 0.26, alpha: 1.0)
            case .driedRose: return NSColor(srgbRed: 0.26, green: 0.18, blue: 0.20, alpha: 1.0)
            case .sageGreen: return NSColor(srgbRed: 0.17, green: 0.23, blue: 0.19, alpha: 1.0)
            case .duskLavender: return NSColor(srgbRed: 0.21, green: 0.19, blue: 0.26, alpha: 1.0)
            }
        } else {
            switch self {
            case .clearLiquid: return .white
            case .oatCream: return NSColor(srgbRed: 0.94, green: 0.91, blue: 0.86, alpha: 1.0)
            case .mistyBlue: return NSColor(srgbRed: 0.82, green: 0.87, blue: 0.91, alpha: 1.0)
            case .driedRose: return NSColor(srgbRed: 0.92, green: 0.83, blue: 0.84, alpha: 1.0)
            case .sageGreen: return NSColor(srgbRed: 0.83, green: 0.88, blue: 0.84, alpha: 1.0)
            case .duskLavender: return NSColor(srgbRed: 0.87, green: 0.85, blue: 0.91, alpha: 1.0)
            }
        }
    }
}

struct Stroke {
    let tool: DrawTool
    let color: NSColor
    var points: [NSPoint]
    var isSnapped: Bool = false

    var baseLineWidth: CGFloat {
        switch tool {
        case .pen, .arrow: return 4.2
        case .highlighter: return 18.0
        case .eraser, .hand: return 0.0
        }
    }

    var strokeAlpha: CGFloat {
        tool == .highlighter ? 0.36 : 1.0
    }
}

enum CanvasAction {
    case addStroke(Stroke)
    case removeStroke(Stroke, Int)
    case clearAll([Stroke])
}

// MARK: - Helpers & Bounded Caches

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1.0) {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        self.init(srgbRed: r, green: g, blue: b, alpha: alpha)
    }
}

private enum SymbolImageCache {
    struct CachedSymbol {
        let image: NSImage
        let inkCenterOffset: NSPoint
        let inkSize: NSSize
    }

    private struct InkMetrics {
        let centerOffset: NSPoint
        let size: NSSize
    }

    private static var cache: [String: CachedSymbol] = [:]
    private static var metricsCache: [String: InkMetrics] = [:]
    private static let maxEntries = 64

    static func symbol(name: String, pointSize: CGFloat, weight: NSFont.Weight, color: NSColor) -> CachedSymbol? {
        let srgb = color.usingColorSpace(.sRGB) ?? color
        let r = Int(round(srgb.redComponent * 255))
        let g = Int(round(srgb.greenComponent * 255))
        let b = Int(round(srgb.blueComponent * 255))
        let a = Int(round(srgb.alphaComponent * 255))
        let ptKey = Int(round(pointSize * 10))
        let wtKey = Int(round(weight.rawValue * 100))
        let key = "\(name)|\(ptKey)|\(wtKey)|\(r),\(g),\(b),\(a)"
        if let hit = cache[key] {
            return hit
        }
        if cache.count >= maxEntries {
            cache.removeAll(keepingCapacity: true)
        }
        let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
            .applying(NSImage.SymbolConfiguration(paletteColors: [srgb]))
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg) else {
            return nil
        }

        let metricsKey = "\(name)|\(ptKey)|\(wtKey)"
        let metrics: InkMetrics
        if let cachedMetrics = metricsCache[metricsKey] {
            metrics = cachedMetrics
        } else {
            if metricsCache.count >= maxEntries {
                metricsCache.removeAll(keepingCapacity: true)
            }
            metrics = measureInkMetrics(of: img)
            metricsCache[metricsKey] = metrics
        }

        let entry = CachedSymbol(image: img, inkCenterOffset: metrics.centerOffset, inkSize: metrics.size)
        cache[key] = entry
        return entry
    }

    static func inkSize(name: String, pointSize: CGFloat, weight: NSFont.Weight) -> NSSize {
        let ptKey = Int(round(pointSize * 10))
        let wtKey = Int(round(weight.rawValue * 100))
        let metricsKey = "\(name)|\(ptKey)|\(wtKey)"
        if let hit = metricsCache[metricsKey] {
            return hit.size
        }
        return symbol(name: name, pointSize: pointSize, weight: weight, color: .black)?.inkSize ?? .zero
    }

    private static func measureInkMetrics(of image: NSImage) -> InkMetrics {
        let sz = image.size
        guard sz.width > 0.5, sz.height > 0.5 else {
            return InkMetrics(centerOffset: .zero, size: sz)
        }
        return autoreleasepool {
            let scale: CGFloat = 4.0
            let pw = max(1, Int(ceil(sz.width * scale)))
            let ph = max(1, Int(ceil(sz.height * scale)))
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pw,
                pixelsHigh: ph,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else {
                return InkMetrics(centerOffset: .zero, size: sz)
            }
            rep.size = sz

            let prevCtx = NSGraphicsContext.current
            NSGraphicsContext.saveGraphicsState()
            if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                NSGraphicsContext.current = ctx
                image.draw(in: NSRect(origin: .zero, size: sz), from: .zero, operation: .sourceOver, fraction: 1.0)
                ctx.flushGraphics()
            }
            NSGraphicsContext.restoreGraphicsState()
            NSGraphicsContext.current = prevCtx

            var minX = pw, maxX = -1, minY = ph, maxY = -1
            if let data = rep.bitmapData {
                let bpr = rep.bytesPerRow
                for py in 0..<ph {
                    let row = data + py * bpr
                    for px in 0..<pw {
                        if row[px * 4 + 3] > 14 {
                            let cocoaY = ph - 1 - py
                            if px < minX { minX = px }
                            if px > maxX { maxX = px }
                            if cocoaY < minY { minY = cocoaY }
                            if cocoaY > maxY { maxY = cocoaY }
                        }
                    }
                }
            }
            guard maxX >= minX, maxY >= minY else {
                return InkMetrics(centerOffset: .zero, size: sz)
            }
            let inkMidX = (CGFloat(minX) + CGFloat(maxX + 1)) * 0.5 / scale
            let inkMidY = (CGFloat(minY) + CGFloat(maxY + 1)) * 0.5 / scale
            let inkW = CGFloat(maxX - minX + 1) / scale
            let inkH = CGFloat(maxY - minY + 1) / scale
            return InkMetrics(
                centerOffset: NSPoint(x: sz.width * 0.5 - inkMidX, y: sz.height * 0.5 - inkMidY),
                size: NSSize(width: inkW, height: inkH)
            )
        }
    }
}

private func makeStrokeCGPath(for stroke: Stroke) -> CGPath {
    let pts = stroke.points
    let path = CGMutablePath()
    guard !pts.isEmpty else { return path }

    if stroke.tool == .arrow {
        guard pts.count >= 2 else { return path }
        let start = pts[0]
        let end = pts[1]
        let dx = end.x - start.x
        let dy = end.y - start.y
        guard hypot(dx, dy) >= 2.0 else { return path }

        let wingLength: CGFloat = 16.0
        let wingAngle: CGFloat = 28.0 * .pi / 180.0
        let angle = atan2(dy, dx)

        path.move(to: start)
        path.addLine(to: end)

        let wing1 = CGPoint(
            x: end.x - wingLength * cos(angle - wingAngle),
            y: end.y - wingLength * sin(angle - wingAngle)
        )
        let wing2 = CGPoint(
            x: end.x - wingLength * cos(angle + wingAngle),
            y: end.y - wingLength * sin(angle + wingAngle)
        )
        path.move(to: wing1)
        path.addLine(to: end)
        path.addLine(to: wing2)
        return path
    }

    if pts.count == 1 {
        let p = pts[0]
        path.move(to: p)
        path.addLine(to: CGPoint(x: p.x + 0.01, y: p.y))
        return path
    }

    path.move(to: pts[0])
    let smooth = !stroke.isSnapped
    if !smooth || pts.count == 2 {
        for i in 1..<pts.count {
            path.addLine(to: pts[i])
        }
    } else {
        for i in 1..<(pts.count - 1) {
            let mid = CGPoint(
                x: (pts[i].x + pts[i + 1].x) * 0.5,
                y: (pts[i].y + pts[i + 1].y) * 0.5
            )
            path.addQuadCurve(to: mid, control: pts[i])
        }
        if let last = pts.last {
            path.addLine(to: last)
        }
    }
    return path
}

private func makeCenteredScaleTransform(bounds: CGRect, scale: CGFloat) -> CATransform3D {
    let cx = bounds.midX
    let cy = bounds.midY
    var t = CATransform3DIdentity
    t = CATransform3DTranslate(t, cx, cy, 0)
    t = CATransform3DScale(t, scale, scale, 1.0)
    t = CATransform3DTranslate(t, -cx, -cy, 0)
    return t
}

private func animateLayerPressBounce(_ layer: CALayer?, bounds: CGRect, pressed: Bool, pressScale: CGFloat = 0.91) {
    guard let layer = layer else { return }
    let target = pressed ? makeCenteredScaleTransform(bounds: bounds, scale: pressScale) : CATransform3DIdentity
    if pressed {
        let anim = CABasicAnimation(keyPath: "transform")
        anim.fromValue = layer.presentation()?.transform ?? layer.transform
        anim.toValue = target
        anim.duration = 0.08
        anim.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 1.0, 0.5, 1.0)
        layer.transform = target
        layer.add(anim, forKey: "pressScale")
    } else {
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = layer.presentation()?.transform ?? layer.transform
        spring.toValue = target
        spring.mass = 1.0
        spring.stiffness = 440.0
        spring.damping = 24.0
        spring.duration = spring.settlingDuration
        layer.transform = target
        layer.add(spring, forKey: "pressScale")
    }
}

private func pointToSegmentDistance(_ p: NSPoint, _ a: NSPoint, _ b: NSPoint) -> CGFloat {
    let dx = b.x - a.x
    let dy = b.y - a.y
    let lenSq = dx * dx + dy * dy
    if lenSq < 1e-6 {
        return hypot(p.x - a.x, p.y - a.y)
    }
    let t = max(0.0, min(1.0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq))
    let projX = a.x + t * dx
    let projY = a.y + t * dy
    return hypot(p.x - projX, p.y - projY)
}

private func pointToLineDistance(_ p: NSPoint, _ a: NSPoint, _ b: NSPoint) -> CGFloat {
    let len = hypot(b.x - a.x, b.y - a.y)
    guard len > 1e-6 else { return hypot(p.x - a.x, p.y - a.y) }
    return abs((b.y - a.y) * p.x - (b.x - a.x) * p.y + b.x * a.y - b.y * a.x) / len
}

private func rdpSimplify(_ points: [NSPoint], epsilon: CGFloat) -> [NSPoint] {
    guard points.count >= 3 else { return points }
    let first = points[0]
    let last = points[points.count - 1]
    var maxDist: CGFloat = 0.0
    var maxIdx = 0
    for i in 1..<(points.count - 1) {
        let d = pointToSegmentDistance(points[i], first, last)
        if d > maxDist {
            maxDist = d
            maxIdx = i
        }
    }
    if maxDist > epsilon {
        let left = rdpSimplify(Array(points[0...maxIdx]), epsilon: epsilon)
        let right = rdpSimplify(Array(points[maxIdx..<points.count]), epsilon: epsilon)
        return Array(left.dropLast()) + right
    }
    return [first, last]
}

// MARK: - Shared Tool Glyph Renderer (Strict Geometric Centering, Zero lockFocus)

private func isDarkEffectiveAppearance(_ view: NSView? = nil) -> Bool {
    let app = view?.effectiveAppearance ?? NSApp.effectiveAppearance
    return app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
}

func primaryGlassInk(_ view: NSView? = nil) -> NSColor {
    isDarkEffectiveAppearance(view)
        ? NSColor(srgbRed: 0.94, green: 0.93, blue: 0.91, alpha: 0.96)
        : NSColor(hex: 0x1D1D1F)
}

enum ToolGlyphRenderer {
    static func draw(tool: DrawTool, inkColor: NSColor, in box: NSRect, isDark: Bool = isDarkEffectiveAppearance()) {
        let cx = box.midX
        let cy = box.midY
        let s = box.width / 26.0
        let ink = isDark
            ? NSColor(srgbRed: 0.94, green: 0.93, blue: 0.91, alpha: 0.96)
            : NSColor(hex: 0x1D1D1F)

        switch tool {
        case .pen:
            // Optical vertical centering: balance tall nib (+9.3s) against lower wave (-8.35s)
            let py = cy - 0.45 * s
            ink.setStroke()
            ink.setFill()

            let nib = NSBezierPath()
            nib.lineWidth = 1.6 * s
            nib.lineCapStyle = .round
            nib.lineJoinStyle = .round
            nib.move(to: NSPoint(x: cx - 3.1 * s, y: py + 8.5 * s))
            nib.line(to: NSPoint(x: cx - 3.1 * s, y: py + 4.2 * s))
            nib.line(to: NSPoint(x: cx, y: py - 1.5 * s))
            nib.line(to: NSPoint(x: cx + 3.1 * s, y: py + 4.2 * s))
            nib.line(to: NSPoint(x: cx + 3.1 * s, y: py + 8.5 * s))
            nib.stroke()

            let collar = NSBezierPath()
            collar.lineWidth = 1.35 * s
            collar.lineCapStyle = .round
            collar.move(to: NSPoint(x: cx - 3.1 * s, y: py + 4.2 * s))
            collar.line(to: NSPoint(x: cx + 3.1 * s, y: py + 4.2 * s))
            collar.stroke()

            let slit = NSBezierPath()
            slit.lineWidth = 1.15 * s
            slit.lineCapStyle = .round
            slit.move(to: NSPoint(x: cx, y: py - 1.2 * s))
            slit.line(to: NSPoint(x: cx, y: py + 2.2 * s))
            slit.stroke()

            let holeR = 0.95 * s
            NSBezierPath(ovalIn: NSRect(x: cx - holeR, y: py + 2.2 * s - holeR, width: holeR * 2, height: holeR * 2)).fill()

            let wave = NSBezierPath()
            wave.lineWidth = 2.2 * s
            wave.lineCapStyle = .round
            wave.move(to: NSPoint(x: cx - 7.2 * s, y: py - 6.2 * s))
            wave.curve(
                to: NSPoint(x: cx + 7.2 * s, y: py - 6.2 * s),
                controlPoint1: NSPoint(x: cx - 2.4 * s, y: py - 2.6 * s),
                controlPoint2: NSPoint(x: cx + 2.4 * s, y: py - 9.8 * s)
            )
            inkColor.setStroke()
            wave.stroke()

        case .highlighter:
            // Optical balance: match .pen baseline & compensate slight left-leaning chisel tip
            let hx = cx + 0.10 * s
            let hy = cy - 0.45 * s
            ink.setStroke()
            let body = NSBezierPath()
            body.lineWidth = 1.6 * s
            body.lineCapStyle = .round
            body.lineJoinStyle = .round
            body.move(to: NSPoint(x: hx - 3.3 * s, y: hy + 8.5 * s))
            body.line(to: NSPoint(x: hx - 3.3 * s, y: hy + 3.2 * s))
            body.line(to: NSPoint(x: hx + 3.3 * s, y: hy + 3.2 * s))
            body.line(to: NSPoint(x: hx + 3.3 * s, y: hy + 8.5 * s))
            body.stroke()

            let tip = NSBezierPath()
            tip.lineWidth = 1.55 * s
            tip.lineCapStyle = .round
            tip.lineJoinStyle = .round
            tip.move(to: NSPoint(x: hx - 2.2 * s, y: hy + 3.2 * s))
            tip.line(to: NSPoint(x: hx - 2.2 * s, y: hy - 1.2 * s))
            tip.line(to: NSPoint(x: hx + 2.2 * s, y: hy + 0.6 * s))
            tip.line(to: NSPoint(x: hx + 2.2 * s, y: hy + 3.2 * s))
            tip.stroke()

            let ribbon = NSBezierPath()
            ribbon.move(to: NSPoint(x: hx - 7.5 * s, y: hy - 8.5 * s))
            ribbon.line(to: NSPoint(x: hx + 5.7 * s, y: hy - 8.5 * s))
            ribbon.line(to: NSPoint(x: hx + 7.5 * s, y: hy - 3.6 * s))
            ribbon.line(to: NSPoint(x: hx - 5.7 * s, y: hy - 3.6 * s))
            ribbon.close()
            inkColor.withAlphaComponent(0.75).setFill()
            ribbon.fill()

        case .arrow:
            // Optical balance: heavy arrowhead mass sits in upper-right (+1.32s, +1.32s); pull down-left
            let ax = cx - 0.62 * s
            let ay = cy - 0.62 * s
            let start = NSPoint(x: ax - 6.2 * s, y: ay - 6.2 * s)
            let end = NSPoint(x: ax + 6.2 * s, y: ay + 6.2 * s)
            let wingLen = 6.2 * s
            let angle = atan2(end.y - start.y, end.x - start.x)
            let wingAngle: CGFloat = 38.0 * .pi / 180.0

            let arrow = NSBezierPath()
            arrow.lineWidth = 2.35 * s
            arrow.lineCapStyle = .round
            arrow.lineJoinStyle = .round
            arrow.move(to: start)
            arrow.line(to: end)

            let wing1 = NSPoint(
                x: end.x - wingLen * cos(angle - wingAngle),
                y: end.y - wingLen * sin(angle - wingAngle)
            )
            let wing2 = NSPoint(
                x: end.x - wingLen * cos(angle + wingAngle),
                y: end.y - wingLen * sin(angle + wingAngle)
            )
            arrow.move(to: wing1)
            arrow.line(to: end)
            arrow.line(to: wing2)
            inkColor.setStroke()
            arrow.stroke()

        case .eraser:
            // Optical balance: solid grip cap sits in top-left; gently nudge down-right
            NSGraphicsContext.saveGraphicsState()
            let t = NSAffineTransform()
            t.translateX(by: cx + 0.32 * s, yBy: cy - 0.28 * s)
            t.rotate(byDegrees: 42)
            t.concat()

            let w = 8.6 * s
            let h = 16.4 * s
            let fullRect = NSRect(x: -w * 0.5, y: -h * 0.5, width: w, height: h)
            let gripRect = NSRect(x: -w * 0.5, y: -0.4 * s, width: w, height: h * 0.5 + 0.4 * s)

            (isDark ? NSColor(srgbRed: 0.28, green: 0.30, blue: 0.34, alpha: 0.92) : NSColor.white.withAlphaComponent(0.94)).setFill()
            NSBezierPath(roundedRect: fullRect, xRadius: 2.2 * s, yRadius: 2.2 * s).fill()

            ink.setFill()
            NSBezierPath(roundedRect: gripRect, xRadius: 2.0 * s, yRadius: 2.0 * s).fill()

            ink.setStroke()
            let outline = NSBezierPath(roundedRect: fullRect, xRadius: 2.2 * s, yRadius: 2.2 * s)
            outline.lineWidth = 1.55 * s
            outline.stroke()

            NSGraphicsContext.restoreGraphicsState()

        case .hand:
            if let sym = SymbolImageCache.symbol(name: "hand.point.up.left", pointSize: 15.0 * s, weight: .medium, color: ink) {
                let sz = sym.image.size
                // Optical center for hollow outline hand: fat rounded palm sits lower-right, so pull up-left
                let drawRect = NSRect(
                    x: cx - sz.width * 0.5 + sym.inkCenterOffset.x - 0.65 * s,
                    y: cy - sz.height * 0.5 + sym.inkCenterOffset.y + 0.35 * s,
                    width: sz.width,
                    height: sz.height
                )
                sym.image.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
            }
        }
    }
}

// MARK: - Custom Application Intercepting Apple Pencil Double-Tap (.changeMode)

final class VellumApplication: NSApplication {
    var onPencilDoubleTap: ((NSEvent) -> Void)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .changeMode {
            onPencilDoubleTap?(event)
            return
        }
        super.sendEvent(event)
    }
}

// MARK: - Panel Supporting Dynamic Key Focus & Pencil Double-Tap Forwarding

final class InteractivePanel: NSPanel {
    var allowsKeyFocus: Bool = false
    var bypassFrameConstraint: Bool = false
    var onPencilDoubleTap: ((NSEvent) -> Void)?

    override var canBecomeKey: Bool { allowsKeyFocus }
    override var canBecomeMain: Bool { allowsKeyFocus }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        bypassFrameConstraint ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }

    override func changeMode(with event: NSEvent) {
        onPencilDoubleTap?(event)
    }
}

// MARK: - Pure GPU Layer-Hosted CanvasView (Zero Full-Screen IOSurface!)

final class CanvasView: NSView {
    private static let dotSpacing: CGFloat = 24.0
    private static let maxUndoActions = 80
    private static let paperBGColor = CGColor(srgbRed: 0.969, green: 0.961, blue: 0.941, alpha: 1.0)
    private static let paperDotColor = CGColor(srgbRed: 0.85, green: 0.83, blue: 0.79, alpha: 0.8)
    private static let annotateHitColor = CGColor(gray: 0.0, alpha: 0.006)

    var mode: BoardMode = .annotate {
        didSet {
            if oldValue != mode {
                updateLayerSceneForMode()
                updateTrackingAreas()
            }
        }
    }
    var currentTool: DrawTool = .pen {
        didSet {
            if currentTool != .eraser {
                setEraserCursorPoint(nil)
            }
            if (oldValue == .eraser) != (currentTool == .eraser) {
                updateTrackingAreas()
            }
        }
    }
    var currentColor: NSColor = NSColor(hex: 0x2563EB)
    var onPencilDoubleTap: ((NSEvent) -> Void)?
    var onAnnotateScrollBegan: ((NSEvent) -> Void)?
    var onAnnotateFingerPassThrough: ((NSEvent) -> Void)?
    var onStrokesEmptyChanged: ((Bool) -> Void)?

    private(set) var strokes: [Stroke] = []
    private var strokeLayers: [CAShapeLayer] = []
    private var undoStack: [CanvasAction] = []
    private var activeStroke: Stroke?

    // Pure GPU scene graph layers (zero override draw(_:) -> 0-byte full-screen backing store!)
    private let rootLayer = CALayer()
    private let backgroundLayer = CALayer()
    private let dotGridClipLayer = CALayer()
    private let dotGridRowRep = CAReplicatorLayer()
    private let dotGridColRep = CAReplicatorLayer()
    private let dotUnitLayer = CALayer()
    private let strokesContainerLayer = CALayer()
    private let activeStrokeLayer = CAShapeLayer()
    private let eraserCursorLayer = CAShapeLayer()

    private var whiteboardOffset: NSPoint = .zero
    private var isPanningWhiteboard = false
    private var panLastViewPoint: NSPoint?

    private var hasSeenApplePencil = false
    private var isPencilInProximity = false

    private var eraserCursorPoint: NSPoint?
    private var lastEraserPoint: NSPoint?
    private var trackingAreaRef: NSTrackingArea?

    private var holdSnapTimer: Timer?
    private var snapAnchorPoint: NSPoint?
    private var isCurrentStrokeSnapped = false
    private var isSnappedStraightLine = false
    private var snappedLineStart: NSPoint?

    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupSceneGraph()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupSceneGraph()
    }

    private func setupSceneGraph() {
        wantsLayer = true
        rootLayer.frame = bounds
        rootLayer.masksToBounds = false
        self.layer = rootLayer

        backgroundLayer.frame = bounds
        rootLayer.addSublayer(backgroundLayer)

        dotGridClipLayer.frame = bounds
        dotGridClipLayer.masksToBounds = true
        dotGridClipLayer.isHidden = true

        dotUnitLayer.bounds = CGRect(x: 0, y: 0, width: 2.0, height: 2.0)
        dotUnitLayer.position = .zero
        dotUnitLayer.cornerRadius = 1.0
        dotUnitLayer.backgroundColor = CanvasView.paperDotColor

        dotGridColRep.instanceTransform = CATransform3DMakeTranslation(CanvasView.dotSpacing, 0, 0)
        dotGridColRep.addSublayer(dotUnitLayer)

        dotGridRowRep.instanceTransform = CATransform3DMakeTranslation(0, CanvasView.dotSpacing, 0)
        dotGridRowRep.addSublayer(dotGridColRep)

        dotGridClipLayer.addSublayer(dotGridRowRep)
        rootLayer.addSublayer(dotGridClipLayer)

        strokesContainerLayer.frame = bounds
        rootLayer.addSublayer(strokesContainerLayer)

        activeStrokeLayer.fillColor = nil
        activeStrokeLayer.lineCap = .round
        activeStrokeLayer.lineJoin = .round
        activeStrokeLayer.isHidden = true
        strokesContainerLayer.addSublayer(activeStrokeLayer)

        let r: CGFloat = 12.0
        eraserCursorLayer.bounds = CGRect(x: 0, y: 0, width: r * 2, height: r * 2)
        eraserCursorLayer.path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: r * 2, height: r * 2), transform: nil)
        eraserCursorLayer.fillColor = CGColor(gray: 1.0, alpha: 0.25)
        eraserCursorLayer.strokeColor = CGColor(gray: 0.45, alpha: 0.72)
        eraserCursorLayer.lineWidth = 1.4
        eraserCursorLayer.isHidden = true
        rootLayer.addSublayer(eraserCursorLayer)

        rebuildDotGridCounts()
        updateLayerSceneForMode()
    }

    private var lastLayoutSize: NSSize = .zero

    override func layout() {
        super.layout()
        guard bounds.size != lastLayoutSize else { return }
        lastLayoutSize = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backgroundLayer.frame = bounds
        dotGridClipLayer.frame = bounds
        strokesContainerLayer.frame = bounds
        rebuildDotGridCounts()
        updateDotGridTransform()
        CATransaction.commit()
    }

    private func rebuildDotGridCounts() {
        let cols = max(1, Int(ceil(bounds.width / CanvasView.dotSpacing)) + 3)
        let rows = max(1, Int(ceil(bounds.height / CanvasView.dotSpacing)) + 3)
        dotGridColRep.instanceCount = cols
        dotGridRowRep.instanceCount = rows
    }

    private func updateDotGridTransform() {
        let spacing = CanvasView.dotSpacing
        let ox = ((whiteboardOffset.x.truncatingRemainder(dividingBy: spacing)) + spacing).truncatingRemainder(dividingBy: spacing) - spacing
        let oy = ((whiteboardOffset.y.truncatingRemainder(dividingBy: spacing)) + spacing).truncatingRemainder(dividingBy: spacing) - spacing
        dotGridRowRep.position = CGPoint(x: ox, y: oy)
    }

    private func updateLayerSceneForMode() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        switch mode {
        case .whiteboard:
            backgroundLayer.backgroundColor = CanvasView.paperBGColor
            dotGridClipLayer.isHidden = false
            updateDotGridTransform()
            strokesContainerLayer.transform = CATransform3DMakeTranslation(whiteboardOffset.x, whiteboardOffset.y, 0)
        case .annotate:
            backgroundLayer.backgroundColor = CanvasView.annotateHitColor
            dotGridClipLayer.isHidden = true
            strokesContainerLayer.transform = CATransform3DIdentity
        case .passThrough:
            backgroundLayer.backgroundColor = nil
            dotGridClipLayer.isHidden = true
            strokesContainerLayer.transform = CATransform3DIdentity
            eraserCursorLayer.isHidden = true
        }
        CATransaction.commit()
    }

    private func updateWhiteboardPanGPU() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateDotGridTransform()
        strokesContainerLayer.transform = CATransform3DMakeTranslation(whiteboardOffset.x, whiteboardOffset.y, 0)
        CATransaction.commit()
    }

    private func makeShapeLayer(for stroke: Stroke) -> CAShapeLayer {
        let layer = CAShapeLayer()
        layer.fillColor = nil
        layer.strokeColor = stroke.color.withAlphaComponent(stroke.strokeAlpha).cgColor
        layer.lineWidth = stroke.baseLineWidth
        layer.lineCap = .round
        layer.lineJoin = .round
        layer.path = makeStrokeCGPath(for: stroke)
        return layer
    }

    private func updateActiveStrokeLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        guard let stroke = activeStroke, !stroke.points.isEmpty else {
            activeStrokeLayer.isHidden = true
            activeStrokeLayer.path = nil
            CATransaction.commit()
            return
        }
        activeStrokeLayer.isHidden = false
        activeStrokeLayer.strokeColor = stroke.color.withAlphaComponent(stroke.strokeAlpha).cgColor
        activeStrokeLayer.lineWidth = stroke.baseLineWidth
        activeStrokeLayer.path = makeStrokeCGPath(for: stroke)
        CATransaction.commit()
    }

    private func playSnapLockFeedback(baseWidth: CGFloat) {
        let pulse = CASpringAnimation(keyPath: "lineWidth")
        pulse.fromValue = baseWidth * 1.42
        pulse.toValue = baseWidth
        pulse.mass = 0.8
        pulse.stiffness = 380.0
        pulse.damping = 19.0
        pulse.duration = pulse.settlingDuration
        activeStrokeLayer.lineWidth = baseWidth
        activeStrokeLayer.add(pulse, forKey: "snapPulse")
    }

    private func setEraserCursorPoint(_ pt: NSPoint?) {
        eraserCursorPoint = pt
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let p = pt, mode != .passThrough, currentTool == .eraser {
            eraserCursorLayer.isHidden = false
            eraserCursorLayer.position = p
        } else {
            eraserCursorLayer.isHidden = true
        }
        CATransaction.commit()
    }

    private func appendUndo(_ action: CanvasAction) {
        undoStack.append(action)
        if undoStack.count > CanvasView.maxUndoActions {
            undoStack.removeFirst(undoStack.count - CanvasView.maxUndoActions)
        }
    }

    private func commitStroke(_ stroke: Stroke) {
        let wasEmpty = strokes.isEmpty
        strokes.append(stroke)
        let shapeLayer = makeShapeLayer(for: stroke)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        strokesContainerLayer.insertSublayer(shapeLayer, below: activeStrokeLayer)
        CATransaction.commit()
        strokeLayers.append(shapeLayer)
        appendUndo(.addStroke(stroke))
        if wasEmpty {
            onStrokesEmptyChanged?(false)
        }
    }

    func markApplePencilDetected() {
        hasSeenApplePencil = true
    }

    override func tabletProximity(with event: NSEvent) {
        hasSeenApplePencil = true
        isPencilInProximity = event.isEnteringProximity
    }

    private func isPointOnSidecarScreen(_ screenPoint: NSPoint) -> Bool {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(screenPoint) }) else {
            return false
        }
        let name = screen.localizedName.lowercased()
        return name.contains("ipad") || name.contains("sidecar")
    }

    private func isApplePencilEvent(_ event: NSEvent) -> Bool {
        if event.subtype == .tabletPoint || event.subtype == .tabletProximity {
            hasSeenApplePencil = true
            return true
        }
        return isPencilInProximity
    }

    private func canvasPoint(from viewPoint: NSPoint) -> NSPoint {
        guard mode == .whiteboard else { return viewPoint }
        return NSPoint(x: viewPoint.x - whiteboardOffset.x, y: viewPoint.y - whiteboardOffset.y)
    }

    override func scrollWheel(with event: NSEvent) {
        if mode == .whiteboard {
            let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1.0 : 10.0
            whiteboardOffset.x += event.scrollingDeltaX * scale
            whiteboardOffset.y -= event.scrollingDeltaY * scale
            updateWhiteboardPanGPU()
            return
        }
        if mode == .annotate {
            onAnnotateScrollBegan?(event)
            return
        }
        super.scrollWheel(with: event)
    }

    override func changeMode(with event: NSEvent) {
        onPencilDoubleTap?(event)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
            trackingAreaRef = nil
        }
        // Only register mouseMoved tracking when eraser preview is actually active (0 idle mouse events!)
        guard mode != .passThrough, currentTool == .eraser else { return }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseMoved(with event: NSEvent) {
        guard mode != .passThrough, currentTool == .eraser else {
            if eraserCursorPoint != nil {
                setEraserCursorPoint(nil)
            }
            return
        }
        setEraserCursorPoint(convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        if eraserCursorPoint != nil {
            setEraserCursorPoint(nil)
        }
    }

    func undo() {
        guard let action = undoStack.popLast() else { return }
        let wasEmpty = strokes.isEmpty
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        switch action {
        case .addStroke:
            if !strokes.isEmpty {
                strokes.removeLast()
                strokeLayers.popLast()?.removeFromSuperlayer()
            }
        case .removeStroke(let stroke, let index):
            let safeIdx = min(max(0, index), strokes.count)
            strokes.insert(stroke, at: safeIdx)
            let layer = makeShapeLayer(for: stroke)
            if safeIdx < strokeLayers.count {
                strokesContainerLayer.insertSublayer(layer, below: strokeLayers[safeIdx])
            } else {
                strokesContainerLayer.insertSublayer(layer, below: activeStrokeLayer)
            }
            strokeLayers.insert(layer, at: safeIdx)
        case .clearAll(let previous):
            for layer in strokeLayers { layer.removeFromSuperlayer() }
            strokeLayers.removeAll(keepingCapacity: true)
            strokes = previous
            for s in strokes {
                let layer = makeShapeLayer(for: s)
                strokesContainerLayer.insertSublayer(layer, below: activeStrokeLayer)
                strokeLayers.append(layer)
            }
        }
        CATransaction.commit()
        if wasEmpty != strokes.isEmpty {
            onStrokesEmptyChanged?(strokes.isEmpty)
        }
    }

    func clear() {
        let wasEmpty = strokes.isEmpty
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if !strokes.isEmpty {
            appendUndo(.clearAll(strokes))
            strokes.removeAll(keepingCapacity: false)
            for layer in strokeLayers { layer.removeFromSuperlayer() }
            strokeLayers.removeAll(keepingCapacity: false)
        }
        if mode == .whiteboard {
            whiteboardOffset = .zero
            updateDotGridTransform()
            strokesContainerLayer.transform = CATransform3DIdentity
        }
        activeStroke = nil
        activeStrokeLayer.isHidden = true
        activeStrokeLayer.path = nil
        CATransaction.commit()
        cancelHoldSnapTimer()
        if !wasEmpty {
            onStrokesEmptyChanged?(true)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard mode != .passThrough else { return }
        let isPencil = isApplePencilEvent(event)
        let screenPt = window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
        let treatAsFinger = isPointOnSidecarScreen(screenPt) && !isPencil

        if mode == .annotate && treatAsFinger {
            onAnnotateFingerPassThrough?(event)
            return
        }

        NSApp.activate(ignoringOtherApps: true)
        window?.makeKey()
        window?.makeFirstResponder(self)
        let viewPt = convert(event.locationInWindow, from: nil)

        if mode == .whiteboard && (currentTool == .hand || treatAsFinger) {
            isPanningWhiteboard = true
            panLastViewPoint = viewPt
            NSCursor.closedHand.set()
            return
        }

        let pt = canvasPoint(from: viewPt)

        if currentTool == .eraser {
            setEraserCursorPoint(viewPt)
            lastEraserPoint = pt
            eraseAlongSegment(from: pt, to: pt)
            return
        }

        isCurrentStrokeSnapped = false
        isSnappedStraightLine = false
        snappedLineStart = nil
        snapAnchorPoint = pt
        activeStroke = Stroke(tool: currentTool, color: currentColor, points: [pt], isSnapped: false)
        updateActiveStrokeLayer()

        if currentTool == .pen || currentTool == .highlighter {
            scheduleHoldSnapTimer()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard mode != .passThrough else { return }
        let viewPt = convert(event.locationInWindow, from: nil)

        if isPanningWhiteboard {
            if let prev = panLastViewPoint {
                whiteboardOffset.x += viewPt.x - prev.x
                whiteboardOffset.y += viewPt.y - prev.y
                panLastViewPoint = viewPt
                updateWhiteboardPanGPU()
            }
            return
        }

        let pt = canvasPoint(from: viewPt)

        if currentTool == .eraser {
            let prev = lastEraserPoint ?? pt
            setEraserCursorPoint(viewPt)
            eraseAlongSegment(from: prev, to: pt)
            lastEraserPoint = pt
            return
        }

        guard var stroke = activeStroke else { return }
        if stroke.tool == .arrow {
            if stroke.points.count == 1 {
                stroke.points.append(pt)
            } else {
                stroke.points[1] = pt
            }
            activeStroke = stroke
            updateActiveStrokeLayer()
            return
        }

        if isCurrentStrokeSnapped && isSnappedStraightLine, let start = snappedLineStart {
            stroke.points = [start, pt]
            stroke.isSnapped = true
            activeStroke = stroke
            updateActiveStrokeLayer()
            return
        }

        if isCurrentStrokeSnapped {
            return
        }

        if let last = stroke.points.last {
            if hypot(pt.x - last.x, pt.y - last.y) >= 1.5 {
                stroke.points.append(pt)
            }
        } else {
            stroke.points.append(pt)
        }
        activeStroke = stroke
        updateActiveStrokeLayer()

        if let anchor = snapAnchorPoint, hypot(pt.x - anchor.x, pt.y - anchor.y) > 3.5 {
            snapAnchorPoint = pt
            scheduleHoldSnapTimer()
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard mode != .passThrough else { return }
        cancelHoldSnapTimer()

        if isPanningWhiteboard {
            isPanningWhiteboard = false
            panLastViewPoint = nil
            NSCursor.arrow.set()
            return
        }

        let viewPt = convert(event.locationInWindow, from: nil)
        if currentTool == .eraser {
            lastEraserPoint = nil
            setEraserCursorPoint(viewPt)
            return
        }

        guard var stroke = activeStroke else { return }
        let pt = canvasPoint(from: viewPt)

        if stroke.tool == .arrow {
            if stroke.points.count == 1 {
                stroke.points.append(pt)
            } else {
                stroke.points[1] = pt
            }
            if stroke.points.count == 2,
               hypot(stroke.points[1].x - stroke.points[0].x, stroke.points[1].y - stroke.points[0].y) >= 3.0 {
                commitStroke(stroke)
            }
        } else {
            if stroke.points.isEmpty {
                stroke.points.append(pt)
            }
            commitStroke(stroke)
        }

        activeStroke = nil
        isCurrentStrokeSnapped = false
        isSnappedStraightLine = false
        snappedLineStart = nil
        snapAnchorPoint = nil
        updateActiveStrokeLayer()
    }

    // MARK: - Eraser Hit-Testing

    private func eraseAlongSegment(from a: NSPoint, to b: NSPoint) {
        guard !strokes.isEmpty else { return }
        let eraserRadius: CGFloat = 12.0
        let dist = hypot(b.x - a.x, b.y - a.y)
        let steps = max(1, Int(ceil(dist / 6.0)))
        var samplePoints: [NSPoint] = []
        samplePoints.reserveCapacity(steps + 1)
        for s in 0...steps {
            let t = CGFloat(s) / CGFloat(steps)
            samplePoints.append(NSPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
        }

        var didRemoveAny = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for idx in stride(from: strokes.count - 1, through: 0, by: -1) {
            let stroke = strokes[idx]
            let threshold = eraserRadius + stroke.baseLineWidth * 0.5
            var hit = false
            for sp in samplePoints {
                if strokeHitsPoint(stroke, point: sp, threshold: threshold) {
                    hit = true
                    break
                }
            }
            if hit {
                let removed = strokes.remove(at: idx)
                let removedLayer = strokeLayers.remove(at: idx)
                removedLayer.removeFromSuperlayer()
                appendUndo(.removeStroke(removed, idx))
                didRemoveAny = true
            }
        }
        CATransaction.commit()
        if didRemoveAny && strokes.isEmpty {
            onStrokesEmptyChanged?(true)
        }
    }

    private func strokeHitsPoint(_ stroke: Stroke, point: NSPoint, threshold: CGFloat) -> Bool {
        let pts = stroke.points
        guard !pts.isEmpty else { return false }
        if pts.count == 1 {
            return hypot(point.x - pts[0].x, point.y - pts[0].y) <= threshold
        }
        for i in 0..<(pts.count - 1) {
            if pointToSegmentDistance(point, pts[i], pts[i + 1]) <= threshold {
                return true
            }
        }
        if stroke.tool == .arrow, pts.count >= 2 {
            let start = pts[0]
            let end = pts[1]
            let angle = atan2(end.y - start.y, end.x - start.x)
            let wingLength: CGFloat = 16.0
            let wingAngle: CGFloat = 28.0 * .pi / 180.0
            let wing1 = NSPoint(x: end.x - wingLength * cos(angle - wingAngle), y: end.y - wingLength * sin(angle - wingAngle))
            let wing2 = NSPoint(x: end.x - wingLength * cos(angle + wingAngle), y: end.y - wingLength * sin(angle + wingAngle))
            if pointToSegmentDistance(point, wing1, end) <= threshold
                || pointToSegmentDistance(point, wing2, end) <= threshold {
                return true
            }
        }
        return false
    }

    // MARK: - Hold-to-Snap Geometric Fitting

    private func scheduleHoldSnapTimer() {
        cancelHoldSnapTimer()
        holdSnapTimer = Timer.scheduledTimer(withTimeInterval: 0.42, repeats: false) { [weak self] _ in
            self?.attemptHoldToSnap()
        }
    }

    private func cancelHoldSnapTimer() {
        holdSnapTimer?.invalidate()
        holdSnapTimer = nil
    }

    private func attemptHoldToSnap() {
        guard !isCurrentStrokeSnapped, var stroke = activeStroke else { return }
        guard stroke.tool == .pen || stroke.tool == .highlighter else { return }
        let pts = stroke.points
        guard pts.count >= 3 else { return }

        var totalLength: CGFloat = 0.0
        var minX = pts[0].x, maxX = pts[0].x
        var minY = pts[0].y, maxY = pts[0].y
        for i in 0..<pts.count {
            minX = min(minX, pts[i].x)
            maxX = max(maxX, pts[i].x)
            minY = min(minY, pts[i].y)
            maxY = max(maxY, pts[i].y)
            if i > 0 {
                totalLength += hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y)
            }
        }
        guard totalLength > 40.0 else { return }

        let W = maxX - minX
        let H = maxY - minY
        let D = hypot(W, H)
        let pStart = pts[0]
        let pEnd = pts[pts.count - 1]
        let dClose = hypot(pEnd.x - pStart.x, pEnd.y - pStart.y)

        if dClose > max(34.0, 0.24 * totalLength) {
            var maxPerp: CGFloat = 0.0
            for p in pts {
                maxPerp = max(maxPerp, pointToLineDistance(p, pStart, pEnd))
            }
            if dClose > 1e-3 && maxPerp < 0.13 * dClose {
                stroke.points = [pStart, pEnd]
                stroke.isSnapped = true
                isSnappedStraightLine = true
                snappedLineStart = pStart
            } else {
                let simplified = rdpSimplify(pts, epsilon: 0.09 * D)
                if simplified.count == 3 || simplified.count == 4 {
                    stroke.points = simplified
                    stroke.isSnapped = true
                } else {
                    stroke.points = fitQuadraticBezierArc(points: pts, totalLength: totalLength, samples: 32)
                    stroke.isSnapped = true
                }
            }
        } else if W > 18.0 && H > 18.0 {
            let boxArea = W * H
            var signedArea: CGFloat = 0.0
            for i in 0..<pts.count {
                let a = pts[i]
                let b = pts[(i + 1) % pts.count]
                signedArea += (a.x * b.y - b.x * a.y)
            }
            let polyArea = abs(signedArea) * 0.5
            if let tri = detectClosedTriangle(points: pts, diagonal: D), polyArea / boxArea < 0.66 {
                stroke.points = [tri[0], tri[1], tri[2], tri[0]]
                stroke.isSnapped = true
            } else {
                let rx = max(W * 0.5, 1.0)
                let ry = max(H * 0.5, 1.0)
                let cx = minX + rx
                let cy = minY + ry
                var errEllipse: CGFloat = 0.0
                var errRect: CGFloat = 0.0
                for p in pts {
                    let u = (p.x - cx) / rx
                    let v = (p.y - cy) / ry
                    errEllipse += abs(hypot(u, v) - 1.0)
                    errRect += abs(max(abs(u), abs(v)) - 1.0)
                }
                let n = CGFloat(pts.count)
                errEllipse /= n
                errRect /= n

                if errEllipse < errRect {
                    var sampled: [NSPoint] = []
                    sampled.reserveCapacity(65)
                    if abs(W - H) / max(W, H) < 0.18 {
                        let r = (W + H) * 0.25
                        for i in 0...64 {
                            let theta = (CGFloat(i) / 64.0) * 2.0 * .pi
                            sampled.append(NSPoint(x: cx + r * cos(theta), y: cy + r * sin(theta)))
                        }
                    } else {
                        for i in 0...64 {
                            let theta = (CGFloat(i) / 64.0) * 2.0 * .pi
                            sampled.append(NSPoint(x: cx + rx * cos(theta), y: cy + ry * sin(theta)))
                        }
                    }
                    stroke.points = sampled
                    stroke.isSnapped = true
                } else {
                    stroke.points = makeRoundedRectPoints(rect: NSRect(x: minX, y: minY, width: W, height: H))
                    stroke.isSnapped = true
                }
            }
        } else {
            return
        }

        isCurrentStrokeSnapped = true
        activeStroke = stroke
        updateActiveStrokeLayer()
        playSnapLockFeedback(baseWidth: stroke.baseLineWidth)
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    private func fitQuadraticBezierArc(points: [NSPoint], totalLength: CGFloat, samples: Int) -> [NSPoint] {
        let p0 = points[0]
        let p2 = points[points.count - 1]
        guard totalLength > 1e-3, points.count >= 3 else { return [p0, p2] }

        var cumLen: CGFloat = 0.0
        var numX: CGFloat = 0.0
        var numY: CGFloat = 0.0
        var denom: CGFloat = 0.0

        for i in 1..<(points.count - 1) {
            cumLen += hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)
            let t = cumLen / totalLength
            let oneMinusT = 1.0 - t
            let weight = 2.0 * t * oneMinusT
            let resX = points[i].x - (oneMinusT * oneMinusT * p0.x + t * t * p2.x)
            let resY = points[i].y - (oneMinusT * oneMinusT * p0.y + t * t * p2.y)
            numX += weight * resX
            numY += weight * resY
            denom += weight * weight
        }

        let ctrl = denom > 1e-6
            ? NSPoint(x: numX / denom, y: numY / denom)
            : NSPoint(x: (p0.x + p2.x) * 0.5, y: (p0.y + p2.y) * 0.5)

        var result: [NSPoint] = []
        result.reserveCapacity(samples)
        for i in 0..<samples {
            let t = CGFloat(i) / CGFloat(samples - 1)
            let omt = 1.0 - t
            let x = omt * omt * p0.x + 2.0 * omt * t * ctrl.x + t * t * p2.x
            let y = omt * omt * p0.y + 2.0 * omt * t * ctrl.y + t * t * p2.y
            result.append(NSPoint(x: x, y: y))
        }
        return result
    }

    private func detectClosedTriangle(points: [NSPoint], diagonal: CGFloat) -> [NSPoint]? {
        guard points.count >= 6 else { return nil }
        let p0 = points[0]
        var idxA = 0
        var maxDistA: CGFloat = -1
        for i in 0..<points.count {
            let d = hypot(points[i].x - p0.x, points[i].y - p0.y)
            if d > maxDistA { maxDistA = d; idxA = i }
        }
        var idxB = 0
        var maxDistB: CGFloat = -1
        for i in 0..<points.count {
            let d = hypot(points[i].x - points[idxA].x, points[i].y - points[idxA].y)
            if d > maxDistB { maxDistB = d; idxB = i }
        }
        guard idxA != idxB else { return nil }
        let i1 = min(idxA, idxB)
        let i2 = max(idxA, idxB)

        let half1 = rdpSimplify(Array(points[i1...i2]), epsilon: 0.10 * diagonal)
        let half2 = rdpSimplify(Array(points[i2..<points.count]) + Array(points[0...i1]), epsilon: 0.10 * diagonal)
        var combined = Array(half1.dropLast()) + Array(half2.dropLast())

        var deduped: [NSPoint] = []
        for v in combined {
            if let last = deduped.last, hypot(v.x - last.x, v.y - last.y) < max(10.0, 0.08 * diagonal) {
                continue
            }
            deduped.append(v)
        }
        if deduped.count > 1,
           let first = deduped.first,
           let last = deduped.last,
           hypot(first.x - last.x, first.y - last.y) < max(10.0, 0.08 * diagonal) {
            deduped.removeLast()
        }
        combined = deduped

        if combined.count > 3 {
            var filtered: [NSPoint] = []
            let count = combined.count
            for i in 0..<count {
                let prev = combined[(i - 1 + count) % count]
                let curr = combined[i]
                let next = combined[(i + 1) % count]
                if pointToSegmentDistance(curr, prev, next) >= 0.08 * diagonal {
                    filtered.append(curr)
                }
            }
            combined = filtered
        }

        return combined.count == 3 ? combined : nil
    }

    private func makeRoundedRectPoints(rect: NSRect) -> [NSPoint] {
        let r = min(6.0, min(rect.width, rect.height) * 0.08)
        if r < 1.5 {
            let bl = NSPoint(x: rect.minX, y: rect.minY)
            let br = NSPoint(x: rect.maxX, y: rect.minY)
            let tr = NSPoint(x: rect.maxX, y: rect.maxY)
            let tl = NSPoint(x: rect.minX, y: rect.maxY)
            return [bl, br, tr, tl, bl]
        }
        var pts: [NSPoint] = []
        let corners: [(NSPoint, CGFloat, CGFloat)] = [
            (NSPoint(x: rect.maxX - r, y: rect.minY + r), -.pi * 0.5, 0.0),
            (NSPoint(x: rect.maxX - r, y: rect.maxY - r), 0.0, .pi * 0.5),
            (NSPoint(x: rect.minX + r, y: rect.maxY - r), .pi * 0.5, .pi),
            (NSPoint(x: rect.minX + r, y: rect.minY + r), .pi, .pi * 1.5)
        ]
        for (center, startA, endA) in corners {
            for s in 0...4 {
                let a = startA + (endA - startA) * (CGFloat(s) / 4.0)
                pts.append(NSPoint(x: center.x + r * cos(a), y: center.y + r * sin(a)))
            }
        }
        if let first = pts.first {
            pts.append(first)
        }
        return pts
    }

    // MARK: - On-Demand Vector PNG Export (Immediate Memory Release via autoreleasepool)

    func exportPNG(to url: URL, forcePaperFallback: Bool) -> Bool {
        autoreleasepool {
            let size = bounds.size
            guard size.width > 0, size.height > 0 else { return false }
            let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
            let pixelW = Int(size.width * scale)
            let pixelH = Int(size.height * scale)

            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pixelW,
                pixelsHigh: pixelH,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else { return false }
            rep.size = size

            NSGraphicsContext.saveGraphicsState()
            guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
                NSGraphicsContext.restoreGraphicsState()
                return false
            }
            NSGraphicsContext.current = nsCtx
            let cg = nsCtx.cgContext
            cg.setAllowsAntialiasing(true)
            cg.setShouldAntialias(true)

            if mode == .whiteboard || forcePaperFallback {
                cg.setFillColor(CanvasView.paperBGColor)
                cg.fill(bounds)

                cg.setFillColor(CanvasView.paperDotColor)
                let spacing = CanvasView.dotSpacing
                let startX = (mode == .whiteboard)
                    ? ((whiteboardOffset.x.truncatingRemainder(dividingBy: spacing) + spacing).truncatingRemainder(dividingBy: spacing))
                    : spacing
                let startY = (mode == .whiteboard)
                    ? ((whiteboardOffset.y.truncatingRemainder(dividingBy: spacing) + spacing).truncatingRemainder(dividingBy: spacing))
                    : spacing
                var y = startY
                while y < bounds.height {
                    var x = startX
                    while x < bounds.width {
                        cg.fillEllipse(in: CGRect(x: x - 1.0, y: y - 1.0, width: 2.0, height: 2.0))
                        x += spacing
                    }
                    y += spacing
                }
            }

            cg.saveGState()
            if mode == .whiteboard {
                cg.translateBy(x: whiteboardOffset.x, y: whiteboardOffset.y)
            }
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            for stroke in strokes {
                cg.addPath(makeStrokeCGPath(for: stroke))
                cg.setStrokeColor(stroke.color.withAlphaComponent(stroke.strokeAlpha).cgColor)
                cg.setLineWidth(stroke.baseLineWidth)
                cg.strokePath()
            }
            if let active = activeStroke {
                cg.addPath(makeStrokeCGPath(for: active))
                cg.setStrokeColor(active.color.withAlphaComponent(active.strokeAlpha).cgColor)
                cg.setLineWidth(active.baseLineWidth)
                cg.strokePath()
            }
            cg.restoreGState()
            nsCtx.flushGraphics()
            NSGraphicsContext.restoreGraphicsState()

            guard let data = rep.representation(using: .png, properties: [:]) else { return false }
            do {
                try data.write(to: url, options: .atomic)
                return true
            } catch {
                return false
            }
        }
    }
}

// MARK: - Pure GPU Specular Glass Rim (Zero CPU draw(_:) / Zero Backing Store!)

final class GlassRimView: NSView {
    var cornerRadius: CGFloat {
        didSet {
            if abs(oldValue - cornerRadius) > 0.05 {
                updateGeometry()
            }
        }
    }
    var palette: GlassPalette = .clearLiquid {
        didSet { if oldValue != palette { updateColors() } }
    }
    var opacityLevel: CGFloat = 0.08 {
        didSet { if abs(oldValue - opacityLevel) > 0.001 { updateColors() } }
    }
    var onAppearanceChange: (() -> Void)?

    private let hostLayer = CALayer()
    private let fallbackFillLayer = CAGradientLayer()
    private let specularGradientLayer = CAGradientLayer()
    private let specularMaskLayer = CAShapeLayer()
    private let lightHairlineLayer = CAShapeLayer()

    init(cornerRadius: CGFloat, palette: GlassPalette = .clearLiquid, opacityLevel: CGFloat = 0.08) {
        self.cornerRadius = cornerRadius
        self.palette = palette
        self.opacityLevel = opacityLevel
        super.init(frame: .zero)
        setupLayers()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupLayers() {
        wantsLayer = true
        self.layer = hostLayer

        if #unavailable(macOS 26.0) {
            fallbackFillLayer.startPoint = CGPoint(x: 0.0, y: 1.0)
            fallbackFillLayer.endPoint = CGPoint(x: 1.0, y: 0.0)
            fallbackFillLayer.cornerCurve = .continuous
            hostLayer.addSublayer(fallbackFillLayer)
        }

        specularGradientLayer.startPoint = CGPoint(x: 0.0, y: 1.0)
        specularGradientLayer.endPoint = CGPoint(x: 1.0, y: 0.0)
        specularMaskLayer.fillColor = nil
        specularMaskLayer.strokeColor = NSColor.white.cgColor
        specularMaskLayer.lineWidth = 1.0
        specularGradientLayer.mask = specularMaskLayer
        hostLayer.addSublayer(specularGradientLayer)

        lightHairlineLayer.fillColor = nil
        lightHairlineLayer.strokeColor = CGColor(gray: 0.0, alpha: 0.13)
        lightHairlineLayer.lineWidth = 0.75
        hostLayer.addSublayer(lightHairlineLayer)

        updateColors()
        updateGeometry()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        updateGeometry()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
        onAppearanceChange?()
    }

    private var lastGeometrySize: NSSize = .zero
    private var lastGeometryCornerRadius: CGFloat = -1

    func updateGeometry(for targetBounds: NSRect? = nil) {
        let b = targetBounds ?? bounds
        guard b.width > 1, b.height > 1 else { return }
        if abs(b.width - lastGeometrySize.width) < 0.05,
           abs(b.height - lastGeometrySize.height) < 0.05,
           abs(cornerRadius - lastGeometryCornerRadius) < 0.05 {
            return
        }
        lastGeometrySize = b.size
        lastGeometryCornerRadius = cornerRadius
        let insetRect = b.insetBy(dx: 0.5, dy: 0.5)
        let r = max(0, min(cornerRadius - 0.5, min(insetRect.width, insetRect.height) * 0.5))
        let ringRect = insetRect.insetBy(dx: 0.5, dy: 0.5)
        let ringR = max(0, min(r - 0.5, min(ringRect.width, ringRect.height) * 0.5))

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        specularGradientLayer.frame = b
        specularMaskLayer.frame = b
        specularMaskLayer.path = CGPath(roundedRect: ringRect, cornerWidth: ringR, cornerHeight: ringR, transform: nil)
        lightHairlineLayer.frame = b
        lightHairlineLayer.path = CGPath(roundedRect: insetRect, cornerWidth: r, cornerHeight: r, transform: nil)
        if #unavailable(macOS 26.0) {
            fallbackFillLayer.frame = insetRect
            fallbackFillLayer.cornerRadius = r
        }
        CATransaction.commit()
    }

    func updateColors(isDarkOverride: Bool? = nil, animated: Bool = false) {
        let isDark = isDarkOverride ?? isDarkEffectiveAppearance(self)
        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(0.16)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1.0))
        } else {
            CATransaction.setDisableActions(true)
        }
        if #available(macOS 26.0, *) {
            specularGradientLayer.colors = [
                CGColor(gray: 1.0, alpha: isDark ? 0.34 : 0.85),
                CGColor(gray: 1.0, alpha: isDark ? 0.14 : 0.35)
            ]
            lightHairlineLayer.isHidden = isDark
        } else {
            let base = palette.tintColor(isDark: isDark)
            let topAlpha = min(0.82, opacityLevel * (isDark ? 0.56 : 0.62))
            let bottomAlpha = min(0.72, max(0.10, (opacityLevel - 0.10) * (isDark ? 0.42 : 0.44)))
            fallbackFillLayer.colors = [
                base.withAlphaComponent(topAlpha).cgColor,
                base.withAlphaComponent(bottomAlpha).cgColor
            ]
            specularGradientLayer.colors = [
                CGColor(gray: 1.0, alpha: isDark ? 0.28 : 0.78),
                CGColor(gray: 1.0, alpha: isDark ? 0.08 : 0.24)
            ]
            lightHairlineLayer.isHidden = true
        }
        CATransaction.commit()
    }
}

// MARK: - Toolbar Controls (GPU Press Springs + Cached SF Symbols)

final class DragHandleView: NSView {
    var isVerticalLayout: Bool = false {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    var onDragDelta: ((CGFloat, CGFloat) -> Void)?
    var onDragEnd: (() -> Void)?
    private var lastScreenPoint: NSPoint?

    override var intrinsicContentSize: NSSize {
        isVerticalLayout ? NSSize(width: 30, height: 16) : NSSize(width: 16, height: 30)
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if let win = window {
            lastScreenPoint = win.convertPoint(toScreen: event.locationInWindow)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let win = window, let prev = lastScreenPoint else { return }
        let curr = win.convertPoint(toScreen: event.locationInWindow)
        let dx = curr.x - prev.x
        let dy = curr.y - prev.y
        lastScreenPoint = curr
        onDragDelta?(dx, dy)
    }

    override func mouseUp(with event: NSEvent) {
        if lastScreenPoint != nil {
            lastScreenPoint = nil
            onDragEnd?()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = isDarkEffectiveAppearance(self)
        (isDark ? NSColor(white: 1.0, alpha: 0.42) : NSColor(white: 0.0, alpha: 0.30)).setFill()
        let dotSize: CGFloat = 2.8
        let r = dotSize * 0.5
        let midX = bounds.midX
        let midY = bounds.midY
        if isVerticalLayout {
            let colOffsets: [CGFloat] = [-5.4, 0.0, 5.4]
            let rowOffsets: [CGFloat] = [-2.6, 2.6]
            for dy in rowOffsets {
                for dx in colOffsets {
                    NSBezierPath(ovalIn: NSRect(x: midX + dx - r, y: midY + dy - r, width: dotSize, height: dotSize)).fill()
                }
            }
        } else {
            let colOffsets: [CGFloat] = [-2.6, 2.6]
            let rowOffsets: [CGFloat] = [-5.4, 0.0, 5.4]
            for dy in rowOffsets {
                for dx in colOffsets {
                    NSBezierPath(ovalIn: NSRect(x: midX + dx - r, y: midY + dy - r, width: dotSize, height: dotSize)).fill()
                }
            }
        }
    }
}

final class DividerView: NSView {
    var isVerticalLayout: Bool = false {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    override var intrinsicContentSize: NSSize {
        isVerticalLayout ? NSSize(width: 18, height: 1) : NSSize(width: 1, height: 18)
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = isDarkEffectiveAppearance(self)
        (isDark ? NSColor(white: 1.0, alpha: 0.18) : NSColor(white: 0.0, alpha: 0.15)).setFill()
        bounds.fill()
    }
}

final class PillButton: NSView {
    var titleText: String {
        didSet {
            if oldValue != titleText {
                invalidateIntrinsicContentSize()
                needsDisplay = true
            }
        }
    }
    var symbolName: String? {
        didSet {
            if oldValue != symbolName {
                invalidateIntrinsicContentSize()
                needsDisplay = true
            }
        }
    }
    var font: NSFont {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    var symbolPointSize: CGFloat
    var symbolWeight: NSFont.Weight
    var horizontalPadding: CGFloat
    var fixedHeight: CGFloat
    var minWidth: CGFloat
    var pillCornerRadius: CGFloat
    var bgColor: NSColor {
        didSet { needsDisplay = true }
    }
    var textColor: NSColor {
        didSet { needsDisplay = true }
    }
    var usesDynamicGlassInk: Bool = false {
        didSet { needsDisplay = true }
    }
    var symbolOpticalOffset: NSPoint = .zero {
        didSet { needsDisplay = true }
    }
    var contentOpticalOffset: NSPoint = .zero {
        didSet { needsDisplay = true }
    }
    var highlightsOnHover: Bool = false {
        didSet { needsDisplay = true }
    }
    var onClick: (() -> Void)?

    private var hoverTrackingArea: NSTrackingArea?
    private var isHovered = false {
        didSet {
            if oldValue != isHovered { needsDisplay = true }
        }
    }
    private var isPressed = false {
        didSet {
            if oldValue != isPressed {
                animateLayerPressBounce(layer, bounds: bounds, pressed: isPressed)
                needsDisplay = true
            }
        }
    }

    init(
        title: String = "",
        symbolName: String? = nil,
        symbolPointSize: CGFloat = 13.5,
        symbolWeight: NSFont.Weight = .medium,
        font: NSFont = .systemFont(ofSize: 13, weight: .medium),
        horizontalPadding: CGFloat = 10,
        height: CGFloat = 30,
        minWidth: CGFloat = 0,
        cornerRadius: CGFloat = 15,
        bgColor: NSColor = .clear,
        textColor: NSColor = .labelColor,
        onClick: (() -> Void)? = nil
    ) {
        self.titleText = title
        self.symbolName = symbolName
        self.symbolPointSize = symbolPointSize
        self.symbolWeight = symbolWeight
        self.font = font
        self.horizontalPadding = horizontalPadding
        self.fixedHeight = height
        self.minWidth = minWidth
        self.pillCornerRadius = cornerRadius
        self.bgColor = bgColor
        self.textColor = textColor
        self.onClick = onClick
        super.init(frame: .zero)
        wantsLayer = true
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = hoverTrackingArea { removeTrackingArea(old) }
        guard highlightsOnHover else { hoverTrackingArea = nil; return }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        if highlightsOnHover { isHovered = true }
    }

    override func mouseExited(with event: NSEvent) {
        if highlightsOnHover { isHovered = false }
    }

    override var intrinsicContentSize: NSSize {
        var contentW: CGFloat = 0
        if let sym = symbolName {
            contentW += SymbolImageCache.inkSize(name: sym, pointSize: symbolPointSize, weight: symbolWeight).width
        }
        if !titleText.isEmpty {
            let textSize = (titleText as NSString).size(withAttributes: [.font: font])
            if contentW > 0 { contentW += 4.5 }
            contentW += ceil(textSize.width)
        }
        let width = max(minWidth, contentW + horizontalPadding * 2)
        return NSSize(width: width, height: fixedHeight)
    }

    override func mouseDown(with event: NSEvent) { isPressed = true }
    override func mouseDragged(with event: NSEvent) { isPressed = bounds.contains(convert(event.locationInWindow, from: nil)) }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        if inside { onClick?() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = isDarkEffectiveAppearance(self)
        let baseBg: NSColor = bgColor
        let baseText: NSColor = usesDynamicGlassInk ? primaryGlassInk(self) : textColor
        var concreteText = baseText
        effectiveAppearance.performAsCurrentDrawingAppearance {
            concreteText = baseText.usingColorSpace(.sRGB) ?? baseText
        }

        let effectiveBg: NSColor
        if isPressed && baseBg == .clear {
            effectiveBg = isDark ? NSColor(white: 1.0, alpha: 0.16) : NSColor(white: 0.0, alpha: 0.10)
        } else if isPressed {
            let blendTarget: NSColor = isDark ? .white : .black
            effectiveBg = baseBg.blended(withFraction: 0.14, of: blendTarget) ?? baseBg
        } else if highlightsOnHover && isHovered && baseBg == .clear {
            effectiveBg = isDark ? NSColor(white: 1.0, alpha: 0.11) : NSColor(white: 0.0, alpha: 0.065)
        } else {
            effectiveBg = baseBg
        }

        if effectiveBg.alphaComponent > 0.001 {
            let path = NSBezierPath(roundedRect: bounds, xRadius: pillCornerRadius, yRadius: pillCornerRadius)
            effectiveBg.setFill()
            path.fill()
        }

        let cachedSym: SymbolImageCache.CachedSymbol? = symbolName.flatMap {
            SymbolImageCache.symbol(name: $0, pointSize: symbolPointSize, weight: symbolWeight, color: concreteText)
        }
        let attrStr: NSAttributedString? = titleText.isEmpty ? nil : NSAttributedString(
            string: titleText,
            attributes: [.font: font, .foregroundColor: concreteText]
        )

        if let sym = cachedSym, let str = attrStr {
            let gap: CGFloat = 4.5
            let txtW = ceil(str.size().width)
            let totalW = sym.inkSize.width + gap + txtW
            let startX = (bounds.width - totalW) * 0.5 + contentOpticalOffset.x
            let symCenterX = startX + sym.inkSize.width * 0.5
            let sz = sym.image.size
            let symRect = NSRect(
                x: symCenterX - sz.width * 0.5 + sym.inkCenterOffset.x + symbolOpticalOffset.x,
                y: bounds.midY - sz.height * 0.5 + sym.inkCenterOffset.y + symbolOpticalOffset.y + contentOpticalOffset.y,
                width: sz.width,
                height: sz.height
            )
            sym.image.draw(in: symRect, from: .zero, operation: .sourceOver, fraction: 1.0)

            let capCenterFromBottom = -font.descender + font.capHeight * 0.5
            let textY = bounds.midY - capCenterFromBottom + contentOpticalOffset.y
            str.draw(at: NSPoint(x: startX + sym.inkSize.width + gap, y: textY))
        } else if let sym = cachedSym {
            let sz = sym.image.size
            let drawRect = NSRect(
                x: bounds.midX - sz.width * 0.5 + sym.inkCenterOffset.x + symbolOpticalOffset.x + contentOpticalOffset.x,
                y: bounds.midY - sz.height * 0.5 + sym.inkCenterOffset.y + symbolOpticalOffset.y + contentOpticalOffset.y,
                width: sz.width,
                height: sz.height
            )
            sym.image.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
        } else if let str = attrStr {
            let txtW = str.size().width
            let capCenterFromBottom = -font.descender + font.capHeight * 0.5
            str.draw(at: NSPoint(
                x: (bounds.width - txtW) * 0.5 + contentOpticalOffset.x,
                y: bounds.midY - capCenterFromBottom + contentOpticalOffset.y
            ))
        }
    }
}

final class ToolIconButton: NSView {
    let tool: DrawTool
    var inkColor: NSColor = NSColor(hex: 0x2563EB) {
        didSet { needsDisplay = true }
    }
    var isSelected: Bool = false {
        didSet {
            if oldValue != isSelected {
                needsDisplay = true
            }
        }
    }
    // Selection highlight is rendered by the shared GPU sliding capsule behind the 5 tools
    var usesExternalSlidingHighlight: Bool = true
    var onClick: (() -> Void)?

    private var isPressed = false {
        didSet {
            if oldValue != isPressed {
                animateLayerPressBounce(layer, bounds: bounds, pressed: isPressed, pressScale: 0.89)
                needsDisplay = true
            }
        }
    }

    init(tool: DrawTool, onClick: (() -> Void)? = nil) {
        self.tool = tool
        self.onClick = onClick
        super.init(frame: NSRect(x: 0, y: 0, width: 30, height: 30))
        wantsLayer = true
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize { NSSize(width: 30, height: 30) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) { isPressed = true }
    override func mouseDragged(with event: NSEvent) { isPressed = bounds.contains(convert(event.locationInWindow, from: nil)) }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        if inside { onClick?() }
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = isDarkEffectiveAppearance(self)
        if !usesExternalSlidingHighlight && isSelected {
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9.5, yRadius: 9.5)
            (isDark ? NSColor(white: 1.0, alpha: 0.16) : NSColor(white: 1.0, alpha: 0.55)).setFill()
            path.fill()
            (isDark ? NSColor(white: 1.0, alpha: 0.24) : NSColor(white: 0.0, alpha: 0.14)).setStroke()
            path.lineWidth = 0.8
            path.stroke()
        } else if isPressed && !isSelected {
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9.5, yRadius: 9.5)
            (isDark ? NSColor(white: 1.0, alpha: 0.10) : NSColor(white: 0.0, alpha: 0.08)).setFill()
            path.fill()
        }

        let box = NSRect(x: (bounds.width - 25) * 0.5, y: (bounds.height - 25) * 0.5, width: 25, height: 25)
        ToolGlyphRenderer.draw(tool: tool, inkColor: inkColor, in: box, isDark: isDark)
    }
}

final class ColorDotButton: NSView {
    let swatchColor: NSColor
    var isSelected: Bool = false {
        didSet {
            if oldValue != isSelected {
                needsDisplay = true
                if isSelected, let layer = layer {
                    let pop = CASpringAnimation(keyPath: "transform")
                    pop.fromValue = makeCenteredScaleTransform(bounds: bounds, scale: 0.84)
                    pop.toValue = CATransform3DIdentity
                    pop.mass = 0.8
                    pop.stiffness = 460.0
                    pop.damping = 20.0
                    pop.duration = pop.settlingDuration
                    layer.add(pop, forKey: "selectPop")
                }
            }
        }
    }
    var onClick: (() -> Void)?

    private var isPressed = false {
        didSet {
            if oldValue != isPressed {
                animateLayerPressBounce(layer, bounds: bounds, pressed: isPressed, pressScale: 0.86)
            }
        }
    }

    init(color: NSColor, onClick: (() -> Void)? = nil) {
        self.swatchColor = color
        self.onClick = onClick
        super.init(frame: NSRect(x: 0, y: 0, width: 22, height: 22))
        wantsLayer = true
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize { NSSize(width: 22, height: 22) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) { isPressed = true }
    override func mouseDragged(with event: NSEvent) { isPressed = bounds.contains(convert(event.locationInWindow, from: nil)) }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        if inside { onClick?() }
    }

    override func draw(_ dirtyRect: NSRect) {
        let dotRect = NSRect(x: (bounds.width - 16) * 0.5, y: (bounds.height - 16) * 0.5, width: 16, height: 16)
        if isSelected {
            let ringRect = bounds.insetBy(dx: 1.1, dy: 1.1)
            let ringPath = NSBezierPath(ovalIn: ringRect)
            ringPath.lineWidth = 1.8
            primaryGlassInk(self).setStroke()
            ringPath.stroke()

            let innerDot = dotRect.insetBy(dx: 1.1, dy: 1.1)
            swatchColor.setFill()
            NSBezierPath(ovalIn: innerDot).fill()
        } else {
            swatchColor.setFill()
            NSBezierPath(ovalIn: dotRect).fill()
        }
    }
}

final class WhiteboardIconButton: NSView {
    var isSelected: Bool = false {
        didSet {
            if oldValue != isSelected {
                needsDisplay = true
            }
        }
    }
    var onClick: (() -> Void)?

    private var isPressed = false {
        didSet {
            if oldValue != isPressed {
                animateLayerPressBounce(layer, bounds: bounds, pressed: isPressed, pressScale: 0.90)
                needsDisplay = true
            }
        }
    }

    init(onClick: (() -> Void)? = nil) {
        self.onClick = onClick
        super.init(frame: NSRect(x: 0, y: 0, width: 30, height: 30))
        wantsLayer = true
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize { NSSize(width: 30, height: 30) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) { isPressed = true }
    override func mouseDragged(with event: NSEvent) { isPressed = bounds.contains(convert(event.locationInWindow, from: nil)) }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        if inside { onClick?() }
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = isDarkEffectiveAppearance(self)
        if isSelected {
            let bg = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9.5, yRadius: 9.5)
            (isDark ? NSColor(white: 1.0, alpha: 0.18) : NSColor(white: 1.0, alpha: 0.62)).setFill()
            bg.fill()
            (isDark ? NSColor(white: 1.0, alpha: 0.28) : NSColor(white: 0.0, alpha: 0.16)).setStroke()
            bg.lineWidth = 0.8
            bg.stroke()
        } else if isPressed {
            let bg = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9.5, yRadius: 9.5)
            (isDark ? NSColor(white: 1.0, alpha: 0.10) : NSColor(white: 0.0, alpha: 0.08)).setFill()
            bg.fill()
        }

        let ink = primaryGlassInk(self)
        let w: CGFloat = 15.6
        let h: CGFloat = 12.4
        let boardRect = NSRect(x: bounds.midX - w * 0.5, y: bounds.midY - h * 0.5, width: w, height: h)
        let framePath = NSBezierPath(roundedRect: boardRect, xRadius: 2.8, yRadius: 2.8)
        if isSelected {
            (isDark ? NSColor(srgbRed: 0.96, green: 0.95, blue: 0.93, alpha: 0.22) : NSColor(srgbRed: 0.97, green: 0.96, blue: 0.94, alpha: 0.92)).setFill()
            framePath.fill()
        }
        ink.setStroke()
        framePath.lineWidth = 1.45
        framePath.stroke()

        ink.withAlphaComponent(isSelected ? 0.85 : 0.58).setFill()
        let cols: [CGFloat] = [-3.6, 0.0, 3.6]
        let rows: [CGFloat] = [-2.1, 2.1]
        let dotR: CGFloat = 0.85
        for dy in rows {
            for dx in cols {
                let r = NSRect(x: bounds.midX + dx - dotR, y: bounds.midY + dy - dotR, width: dotR * 2, height: dotR * 2)
                NSBezierPath(ovalIn: r).fill()
            }
        }
    }
}

final class QuickToolGlyphView: NSView {
    var tool: DrawTool = .pen { didSet { needsDisplay = true } }
    var inkColor: NSColor = NSColor(hex: 0x2563EB) { didSet { needsDisplay = true } }
    var isHovered: Bool = false { didSet { if oldValue != isHovered { needsDisplay = true } } }
    var onTap: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onTap?()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = isDarkEffectiveAppearance(self)
        if isHovered {
            let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 1.5, dy: 1.5))
            (isDark ? NSColor(white: 1.0, alpha: 0.20) : NSColor(white: 1.0, alpha: 0.55)).setFill()
            ring.fill()
            (isDark ? NSColor(white: 1.0, alpha: 0.48) : NSColor(white: 0.0, alpha: 0.20)).setStroke()
            ring.lineWidth = 1.2
            ring.stroke()
        }
        let side = max(12.0, bounds.width * (21.0 / 36.0))
        let box = NSRect(x: (bounds.width - side) * 0.5, y: (bounds.height - side) * 0.5, width: side, height: side)
        ToolGlyphRenderer.draw(tool: tool, inkColor: inkColor, in: box, isDark: isDark)
    }
}

final class QuickMenuPassThroughHostView: NSView {
    var hitTargets: [NSView] = []

    override func hitTest(_ point: NSPoint) -> NSView? {
        for target in hitTargets where !target.isHidden && target.alphaValue > 0.05 {
            let local = convert(point, to: target)
            if target.bounds.contains(local), let hit = target.hitTest(local) {
                return hit
            }
        }
        return nil
    }
}

final class BallView: NSView {
    var currentTool: DrawTool = .pen {
        didSet { needsDisplay = true }
    }
    var inkColor: NSColor = NSColor(hex: 0x2563EB) {
        didSet { needsDisplay = true }
    }
    var onDragDelta: ((CGFloat, CGFloat) -> Void)?
    var onDragEnd: (() -> Void)?
    var onTap: (() -> Void)?
    var onLongPressStart: (() -> Void)?
    var onLongPressDrag: ((NSPoint) -> Void)?
    var onLongPressEnd: ((NSPoint) -> Void)?

    private var downScreenPoint: NSPoint?
    private var didDrag = false
    private var didLongPress = false
    private var longPressTimer: Timer?
    private var isPressed = false {
        didSet {
            if oldValue != isPressed {
                animateLayerPressBounce(layer, bounds: bounds, pressed: isPressed, pressScale: 0.92)
                needsDisplay = true
            }
        }
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 48, height: 48) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func cancelLongPressTimer() {
        longPressTimer?.invalidate()
        longPressTimer = nil
    }

    override func mouseDown(with event: NSEvent) {
        guard let win = window else { return }
        downScreenPoint = win.convertPoint(toScreen: event.locationInWindow)
        didDrag = false
        didLongPress = false
        isPressed = true

        cancelLongPressTimer()
        let timer = Timer(timeInterval: 0.55, repeats: false) { [weak self] _ in
            guard let self = self, self.isPressed, !self.didDrag else { return }
            self.didLongPress = true
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            self.onLongPressStart?()
        }
        RunLoop.main.add(timer, forMode: .common)
        longPressTimer = timer
    }

    override func mouseDragged(with event: NSEvent) {
        guard let win = window, let prev = downScreenPoint else { return }
        let curr = win.convertPoint(toScreen: event.locationInWindow)
        if didLongPress {
            onLongPressDrag?(curr)
            return
        }
        let dx = curr.x - prev.x
        let dy = curr.y - prev.y
        if !didDrag {
            if hypot(dx, dy) > 4.0 {
                cancelLongPressTimer()
                didDrag = true
                isPressed = false
                downScreenPoint = curr
                onDragDelta?(dx, dy)
            }
        } else {
            downScreenPoint = curr
            onDragDelta?(dx, dy)
        }
    }

    override func mouseUp(with event: NSEvent) {
        cancelLongPressTimer()
        let wasDrag = didDrag
        let wasLongPress = didLongPress
        let upScreenPt = window?.convertPoint(toScreen: event.locationInWindow) ?? downScreenPoint ?? .zero
        isPressed = false
        downScreenPoint = nil
        didDrag = false
        didLongPress = false

        if wasLongPress {
            onLongPressEnd?(upScreenPt)
            return
        }
        if wasDrag {
            onDragEnd?()
            return
        }
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onTap?()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if isPressed {
            NSColor(white: 0.0, alpha: 0.06).setFill()
            NSBezierPath(ovalIn: bounds).fill()
        }

        let box = NSRect(x: (bounds.width - 28) * 0.5, y: (bounds.height - 28) * 0.5, width: 28, height: 28)
        ToolGlyphRenderer.draw(tool: currentTool, inkColor: inkColor, in: box, isDark: isDarkEffectiveAppearance(self))
    }
}

// MARK: - Apple WWDC23 Fluid Spring Physics (Analytical Damped Harmonic Oscillator)

private struct FluidSpring {
    let duration: Double
    let bounce: Double

    private var omega0: Double { (2.0 * .pi) / max(0.05, duration) }
    private var zeta: Double { max(0.2, min(1.0, 1.0 - bounce)) }

    func evaluate(elapsed t: Double, from start: CGFloat, to target: CGFloat, initialVelocity v0: CGFloat) -> (value: CGFloat, velocity: CGFloat) {
        let x0 = Double(start - target)
        let vel0 = Double(v0)
        let w0 = omega0
        let z = zeta
        let decay = exp(-z * w0 * t)

        if z < 0.9999 {
            let wd = w0 * sqrt(1.0 - z * z)
            let a = x0
            let b = (vel0 + z * w0 * x0) / wd
            let cosT = cos(wd * t)
            let sinT = sin(wd * t)
            let x = decay * (a * cosT + b * sinT)
            let v = decay * ((-a * z * w0 + b * wd) * cosT + (-b * z * w0 - a * wd) * sinT)
            return (target + CGFloat(x), CGFloat(v))
        } else {
            let a = x0
            let b = vel0 + w0 * x0
            let x = decay * (a + b * t)
            let v = decay * (b - w0 * (a + b * t))
            return (target + CGFloat(x), CGFloat(v))
        }
    }
}

private func smoothstep(_ x: CGFloat) -> CGFloat {
    let t = max(0.0, min(1.0, x))
    return t * t * (3.0 - 2.0 * t)
}

// MARK: - App Controller

final class VellumController: NSObject, AVCaptureFileOutputRecordingDelegate {
    private enum PrefKey {
        static let tool = "vellum.tool"
        static let nonEraserTool = "vellum.nonEraserTool"
        static let whiteboard = "vellum.whiteboard"
        static let colorPen = "vellum.color.pen"
        static let colorHighlighter = "vellum.color.highlighter"
        static let colorArrow = "vellum.color.arrow"
        static let glassPalette = "vellum.glassPalette"
        static let glassOpacityLevel = "vellum.glassOpacityLevel"
        static let toolbarVertical = "vellum.toolbarVertical"
        static let recordSystemAudio = "vellum.recordSystemAudio"
    }

    private static let sharedColorSpace = CGColorSpaceCreateDeviceRGB()
    private static let timestampFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyyMMdd-HHmmss"
        return fmt
    }()

    private let baseDir: URL
    private let outputDir: URL

    // Transparent inset around NSGlassEffectView so its optical rim & soft shadow never clip
    private let glassEdgeInset: CGFloat = 10.0

    // Cached-filter real-time drag + activity-gated Liquid Glass luminance adaptation (0.0% idle CPU!)
    private var backdropDebounceWorkItem: DispatchWorkItem?
    private var activityBackdropTimer: Timer?
    private var cachedSCDisplayID: CGDirectDisplayID = 0
    private var cachedSCFilter: AnyObject?
    private var isSamplingBackdrop: Bool = false
    private var pendingBackdropResample: Bool = false
    private var pendingBackdropForce: Bool = false
    private var lastBackdropSampleTime: CFTimeInterval = 0
    private var adaptedBackdropIsDark: Bool? = nil

    private var canvasPanel: InteractivePanel!
    private var canvasView: CanvasView!
    private var toolbarPanel: InteractivePanel!
    private var toolbarWrapperView: NSView!
    private var toolbarGlassAnyView: NSView!
    private var toolbarContentHolder: NSView!
    private var toolbarRimView: GlassRimView!
    private var stackView: NSStackView!
    private var ballView: BallView!
    private var isVerticalToolbar: Bool = false
    private var toolbarDividers: [DividerView] = []
    private var dragHandleView: DragHandleView!
    private var horizontalStackConstraints: [NSLayoutConstraint] = []
    private var verticalStackConstraints: [NSLayoutConstraint] = []
    private var orientationMenuItems: [NSMenuItem] = []
    private var recordMicMenuItem: NSMenuItem?
    private var recordMic = UserDefaults.standard.object(forKey: "vellum.recordMic") as? Bool ?? true
    private var recordSystemAudioMenuItem: NSMenuItem?
    private var recordSystemAudio: Bool = true

    // Sliding GPU liquid-glass selection capsule behind the 5 tool icons
    private let toolSelectionPillLayer = CALayer()
    private var hasPositionedToolPill = false

    // Zero-Window-Resize VSync Liquid Glass morph state (0 = expanded toolbar, 1 = 48x48 ball)
    private var isCollapsed: Bool = false
    private var isMorphing: Bool = false
    private var morphProgress: CGFloat = 0.0
    private var morphTarget: CGFloat = 0.0
    private var morphStartValue: CGFloat = 0.0
    private var morphInitialVelocity: CGFloat = 0.0
    private var morphStartTime: CFTimeInterval = 0.0
    private var morphSpring: FluidSpring = FluidSpring(duration: 0.36, bounce: 0.14)
    private var morphDisplayLink: CADisplayLink?
    private var morphEnvelopeFrame: NSRect = .zero
    private var morphExpandedPanelFrame: NSRect = .zero
    private var morphCollapsedPanelFrame: NSRect = .zero
    private var morphExpandedGlassLocal: NSRect = .zero
    private var morphCollapsedGlassLocal: NSRect = .zero

    // Single-panel Liquid Glass 4-bubble quick-switch menu (zero per-frame setFrame IPC!)
    private final class QuickBubbleSlot {
        let tool: DrawTool
        let rootView: NSView
        let rimView: GlassRimView
        let glyphView: QuickToolGlyphView
        let originLocal: CGPoint
        let targetLocal: CGPoint
        let unitDir: CGPoint
        let targetCenterScreen: NSPoint
        let stagger: Double

        var hoverValue: CGFloat = 0.0
        var hoverStart: CGFloat = 0.0
        var hoverTarget: CGFloat = 0.0
        var hoverVelocity: CGFloat = 0.0
        var hoverStartTime: CFTimeInterval = 0.0
        var hoverSettled: Bool = true

        init(
            tool: DrawTool,
            rootView: NSView,
            rimView: GlassRimView,
            glyphView: QuickToolGlyphView,
            originLocal: CGPoint,
            targetLocal: CGPoint,
            unitDir: CGPoint,
            targetCenterScreen: NSPoint,
            stagger: Double
        ) {
            self.tool = tool
            self.rootView = rootView
            self.rimView = rimView
            self.glyphView = glyphView
            self.originLocal = originLocal
            self.targetLocal = targetLocal
            self.unitDir = unitDir
            self.targetCenterScreen = targetCenterScreen
            self.stagger = stagger
        }
    }
    private var quickMenuPanel: NSPanel?
    private var quickMenuHostView: QuickMenuPassThroughHostView?
    private var quickMenuSlots: [QuickBubbleSlot] = []
    private var isQuickMenuOpen: Bool = false
    private var isQuickMenuClosing: Bool = false
    private var quickMenuStartTime: CFTimeInterval = 0.0
    private var quickMenuSpring: FluidSpring = FluidSpring(duration: 0.34, bounce: 0.26)
    private var quickMenuHoverSpring: FluidSpring = FluidSpring(duration: 0.24, bounce: 0.28)
    private var quickMenuDisplayLink: CADisplayLink?
    private var quickMenuHoveredIndex: Int? = nil
    private var quickMenuGlobalClickMonitor: Any?
    private var quickMenuLocalClickMonitor: Any?

    private var statusItem: NSStatusItem?
    private var opacityButton: PillButton!
    private var opacityPopover: NSPopover?
    private var opacityPercentLabel: NSTextField?
    private var opacitySlider: NSSlider?

    private var toastPanel: NSPanel?
    private var toastBgView: NSView?
    private var toastLabel: NSTextField?
    private var toastHideWorkItem: DispatchWorkItem?
    private var sharedContextMenu: NSMenu?

    private var toolButtons: [ToolIconButton] = []
    private var colorButtons: [ColorDotButton] = []
    private var whiteboardButton: WhiteboardIconButton!
    private var screenRecordButton: PillButton!
    private var screenshotButton: PillButton!
    private var clearOutputDirButton: PillButton!
    private var isClearingOutputDir: Bool = false

    private var isWhiteboardActive: Bool = false
    private var currentMode: BoardMode = .annotate
    private var currentTool: DrawTool = .pen
    private var lastNonEraserTool: DrawTool = .pen

    private var toolColorIndex: [DrawTool: Int] = [
        .pen: 2,          // 深海蓝 #2563EB
        .highlighter: 1,  // 琥珀黄 #F59E0B
        .arrow: 0         // 朱砂红 #E53935
    ]

    private var glassPalette: GlassPalette = .clearLiquid
    private var glassOpacityLevel: CGFloat = 0.35

    private let palette: [NSColor] = [
        NSColor(hex: 0xE53935), // 朱砂红
        NSColor(hex: 0xF59E0B), // 琥珀黄
        NSColor(hex: 0x2563EB), // 深海蓝
        NSColor(hex: 0x10B981)  // 翡翠绿
    ]

    // Screen + Microphone + Optional System Audio Recording
    private var captureSession: AVCaptureSession?
    private var movieFileOutput: AVCaptureMovieFileOutput?
    private var scRecordingEngine: AnyObject?
    private var windowPickerSession: WindowPickerSession?
    private var regionPickerSession: RegionPickerSession?
    private var recordingBorderOverlay: RecordingBorderOverlay?
    private var recordPickerPanel: NSPanel?
    private var recordPickerGlassView: NSView?
    private var recordPickerRimView: GlassRimView?
    private var recordPickerGlobalClickMonitor: Any?
    private var recordPickerLocalClickMonitor: Any?
    private var recordPickerKeyMonitor: Any?
    private var pendingRecordingFinalURL: URL?
    private var recordedSeconds: Int = 0
    private var isRecordingScreen: Bool = false
    private var isStoppingRecording: Bool = false
    private var recordTimer: Timer?

    // Pencil double-tap deduplication (local + global + NSApp.sendEvent)
    private var localChangeModeMonitor: Any?
    private var globalChangeModeMonitor: Any?
    private var lastChangeModeTimestamp: TimeInterval = -1

    // Two-finger scroll & single-finger pass-through while annotating on screen
    private var scrollPassThroughTimer: Timer?
    private var scrollPassThroughMonitor: Any?
    private var fingerPassThroughTimer: Timer?
    private var fingerPassThroughMonitor: Any?

    init(baseDir: URL) {
        self.baseDir = baseDir
        if let customDir = ProcessInfo.processInfo.environment["VELLUM_OUTPUT_DIR"], !customDir.isEmpty {
            let expanded = (customDir as NSString).expandingTildeInPath
            self.outputDir = URL(fileURLWithPath: expanded, isDirectory: true)
        } else {
            let picturesURL = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures", isDirectory: true)
            self.outputDir = picturesURL.appendingPathComponent("Vellum", isDirectory: true)
        }
        super.init()
        try? FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        loadPreferences()
    }

    deinit {
        backdropDebounceWorkItem?.cancel()
        activityBackdropTimer?.invalidate()
        morphDisplayLink?.invalidate()
        quickMenuDisplayLink?.invalidate()
        scrollPassThroughTimer?.invalidate()
        fingerPassThroughTimer?.invalidate()
        recordTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
        if let m = scrollPassThroughMonitor { NSEvent.removeMonitor(m) }
        if let m = fingerPassThroughMonitor { NSEvent.removeMonitor(m) }
        if let m = quickMenuGlobalClickMonitor { NSEvent.removeMonitor(m) }
        if let m = quickMenuLocalClickMonitor { NSEvent.removeMonitor(m) }
        if let m = recordPickerGlobalClickMonitor { NSEvent.removeMonitor(m) }
        if let m = recordPickerLocalClickMonitor { NSEvent.removeMonitor(m) }
        if let m = recordPickerKeyMonitor { NSEvent.removeMonitor(m) }
        recordingBorderOverlay?.close()
        windowPickerSession?.cancel()
        regionPickerSession?.cancel()
        if let m = localChangeModeMonitor { NSEvent.removeMonitor(m) }
        if let m = globalChangeModeMonitor { NSEvent.removeMonitor(m) }
    }

    private func loadPreferences() {
        let ud = UserDefaults.standard
        if ud.object(forKey: PrefKey.nonEraserTool) != nil,
           let raw = DrawTool(rawValue: ud.integer(forKey: PrefKey.nonEraserTool)),
           raw.isDrawingTool {
            lastNonEraserTool = raw
        }
        if ud.object(forKey: PrefKey.tool) != nil,
           let raw = DrawTool(rawValue: ud.integer(forKey: PrefKey.tool)) {
            currentTool = raw
            if raw.isDrawingTool { lastNonEraserTool = raw }
        }
        if ud.object(forKey: PrefKey.whiteboard) != nil {
            isWhiteboardActive = ud.bool(forKey: PrefKey.whiteboard)
        }
        if isWhiteboardActive {
            currentMode = .whiteboard
        } else {
            currentMode = (currentTool == .hand) ? .passThrough : .annotate
        }

        if ud.object(forKey: PrefKey.colorPen) != nil {
            let idx = ud.integer(forKey: PrefKey.colorPen)
            if idx >= 0 && idx < palette.count { toolColorIndex[.pen] = idx }
        }
        if ud.object(forKey: PrefKey.colorHighlighter) != nil {
            let idx = ud.integer(forKey: PrefKey.colorHighlighter)
            if idx >= 0 && idx < palette.count { toolColorIndex[.highlighter] = idx }
        }
        if ud.object(forKey: PrefKey.colorArrow) != nil {
            let idx = ud.integer(forKey: PrefKey.colorArrow)
            if idx >= 0 && idx < palette.count { toolColorIndex[.arrow] = idx }
        }

        glassPalette = .clearLiquid
        if ud.object(forKey: PrefKey.glassOpacityLevel) != nil {
            let val = CGFloat(ud.double(forKey: PrefKey.glassOpacityLevel))
            glassOpacityLevel = min(max(val, 0.20), 0.78)
        }
        if ud.object(forKey: PrefKey.toolbarVertical) != nil {
            isVerticalToolbar = ud.bool(forKey: PrefKey.toolbarVertical)
        }
        if ud.object(forKey: PrefKey.recordSystemAudio) != nil {
            recordSystemAudio = ud.bool(forKey: PrefKey.recordSystemAudio)
        } else {
            recordSystemAudio = true
        }
    }

    private func colorIndex(for tool: DrawTool) -> Int {
        let lookupTool = tool.isDrawingTool ? tool : lastNonEraserTool
        return toolColorIndex[lookupTool] ?? 2
    }

    private func color(for tool: DrawTool) -> NSColor {
        palette[colorIndex(for: tool)]
    }

    func setup() {
        setupCanvasPanel()
        setupToolbarPanel()
        setupStatusItem()
        installPencilMonitor()
        applyGlassAppearance()
        canvasView.mode = currentMode
        syncCanvasPanelLifecycle()
        syncUIStates(animated: false)

        // Event-driven backdrop luminance observers (replaces the old 0.9s continuous polling timer!)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersDidChange),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(workspaceContextDidChange),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(workspaceContextDidChange),
            name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil
        )
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(systemThemeDidChange),
            name: Notification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil
        )

        // Activity-gated background check: 0 captures & 0.0% CPU when hands are off the Mac,
        // while still auto-adapting when switching tabs or scrolling dark/light pages underneath!
        activityBackdropTimer?.invalidate()
        let actTimer = Timer(timeInterval: 1.1, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            let anyInput = CGEventType(rawValue: UInt32.max)!
            let idleSec = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
            guard idleSec < 1.6 else { return }
            self.performBackdropSample(force: false, throttle: 0.75)
        }
        RunLoop.main.add(actTimer, forMode: .common)
        activityBackdropTimer = actTimer
    }

    func showAll() {
        syncCanvasPanelLifecycle()
        toolbarPanel.orderFrontRegardless()
        updateToolSelectionPill(animated: false)
        claimPencilResponderFocusIfNeeded()
        scheduleBackdropSampleDebounced(delay: 0.15, force: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    private func syncCanvasPanelLifecycle() {
        let shouldShow = (currentMode != .passThrough) || !canvasView.strokes.isEmpty || isRecordingScreen
        canvasPanel.ignoresMouseEvents = (currentMode == .passThrough)
        if shouldShow {
            if !canvasPanel.isVisible {
                canvasPanel.orderFrontRegardless()
                toolbarPanel?.orderFrontRegardless()
            }
        } else {
            if canvasPanel.isVisible {
                canvasPanel.orderOut(nil)
            }
        }
    }

    private func claimPencilResponderFocusIfNeeded() {
        guard currentMode != .passThrough else {
            canvasPanel.allowsKeyFocus = false
            return
        }
        canvasPanel.allowsKeyFocus = true
        NSApp.activate(ignoringOtherApps: true)
        canvasPanel.makeKey()
        canvasPanel.makeFirstResponder(canvasView)
    }

    // MARK: - Live WindowServer Capture Verification

    func runLiveCaptureVerification(outDir: String, includeQuickMenu: Bool = false) {
        let dirURL = URL(fileURLWithPath: outDir, isDirectory: true)
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
            guard let self = self else { exit(1) }
            let toolbarOut = dirURL.appendingPathComponent("live-toolbar.png").path
            self.captureOwnWindow(panel: self.toolbarPanel, outPath: toolbarOut)

            self.collapseToBall()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.72) {
                let ballOut = dirURL.appendingPathComponent("live-ball.png").path
                self.captureOwnWindow(panel: self.toolbarPanel, outPath: ballOut)

                if includeQuickMenu {
                    self.showQuickToolMenu()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
                        if let qPanel = self.quickMenuPanel {
                            let qOut = dirURL.appendingPathComponent("live-quickmenu.png").path
                            let combined = qPanel.frame.union(self.toolbarPanel.frame)
                            self.captureScreenRect(combined, outPath: qOut)
                        }
                        self.dismissQuickToolMenu(animated: false)
                        self.expandFromBall()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.72) {
                            exit(0)
                        }
                    }
                } else {
                    self.expandFromBall()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.72) {
                        exit(0)
                    }
                }
            }
        }
    }

    private func captureOwnWindow(panel: NSPanel, outPath: String) {
        captureScreenRect(panel.frame, outPath: outPath)
    }

    private func captureScreenRect(_ f: NSRect, outPath: String) {
        let screenH = NSScreen.screens.first?.frame.height ?? 956
        let cgX = f.origin.x - 16
        let cgY = screenH - f.maxY - 16
        let cgW = f.width + 32
        let cgH = f.height + 32
        let region = "\(Int(cgX)),\(Int(cgY)),\(Int(cgW)),\(Int(cgH))"
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        proc.arguments = ["-x", "-R", region, outPath]
        try? proc.run()
        proc.waitUntilExit()
    }

    private func installPencilMonitor() {
        if let vellumApp = NSApp as? VellumApplication {
            vellumApp.onPencilDoubleTap = { [weak self] event in
                self?.handlePencilDoubleTap(event)
            }
        }
        localChangeModeMonitor = NSEvent.addLocalMonitorForEvents(matching: [.changeMode]) { [weak self] event in
            self?.handlePencilDoubleTap(event)
            return nil
        }
        globalChangeModeMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.changeMode]) { [weak self] event in
            DispatchQueue.main.async {
                self?.handlePencilDoubleTap(event)
            }
        }
    }

    private func handlePencilDoubleTap(_ event: NSEvent) {
        if abs(event.timestamp - lastChangeModeTimestamp) < 0.12 {
            return
        }
        lastChangeModeTimestamp = event.timestamp
        canvasView?.markApplePencilDetected()

        if currentTool == .eraser {
            selectTool(lastNonEraserTool)
            showToast("已切回画笔", duration: 1.2)
        } else {
            selectTool(.eraser)
            showToast("已切至橡皮", duration: 1.2)
        }
    }

    @objc private func screenParametersDidChange() {
        cachedSCFilter = nil
        cachedSCDisplayID = 0
        let frame = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        canvasPanel.setFrame(frame, display: false)
        canvasView.frame = NSRect(origin: .zero, size: frame.size)
        scheduleBackdropSampleDebounced(delay: 0.3, force: true)
    }

    @objc private func workspaceContextDidChange() {
        scheduleBackdropSampleDebounced(delay: 0.35, force: false)
    }

    @objc private func systemThemeDidChange() {
        scheduleBackdropSampleDebounced(delay: 0.25, force: true)
    }

    // MARK: - Panel Setup (Native NSGlassEffectView)

    private func setupCanvasPanel() {
        let screenFrame = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        canvasPanel = InteractivePanel(
            contentRect: screenFrame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        canvasPanel.allowsKeyFocus = true
        canvasPanel.isFloatingPanel = true
        canvasPanel.becomesKeyOnlyIfNeeded = false
        canvasPanel.isOpaque = false
        canvasPanel.backgroundColor = .clear
        canvasPanel.hasShadow = false
        canvasPanel.hidesOnDeactivate = false
        canvasPanel.level = .floating
        canvasPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        canvasPanel.ignoresMouseEvents = false
        canvasPanel.onPencilDoubleTap = { [weak self] event in
            self?.handlePencilDoubleTap(event)
        }

        canvasView = CanvasView(frame: NSRect(origin: .zero, size: screenFrame.size))
        canvasView.autoresizingMask = [.width, .height]
        canvasView.currentTool = currentTool
        canvasView.currentColor = color(for: currentTool)
        canvasView.onPencilDoubleTap = { [weak self] event in
            self?.handlePencilDoubleTap(event)
        }
        canvasView.onAnnotateScrollBegan = { [weak self] event in
            self?.beginAnnotateScrollPassThrough(event)
        }
        canvasView.onAnnotateFingerPassThrough = { [weak self] event in
            self?.beginAnnotateFingerPassThrough(event)
        }
        canvasView.onStrokesEmptyChanged = { [weak self] _ in
            self?.syncCanvasPanelLifecycle()
        }
        canvasPanel.contentView = canvasView
    }

    private func beginAnnotateFingerPassThrough(_ event: NSEvent) {
        guard currentMode == .annotate else { return }
        canvasPanel.ignoresMouseEvents = true
        if let cgEvent = event.cgEvent?.copy() {
            cgEvent.post(tap: .cgSessionEventTap)
        }
        if let m = fingerPassThroughMonitor {
            NSEvent.removeMonitor(m)
            fingerPassThroughMonitor = nil
        }
        fingerPassThroughMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] _ in
            DispatchQueue.main.async {
                self?.endAnnotateFingerPassThrough()
            }
        }
        fingerPassThroughTimer?.invalidate()
        fingerPassThroughTimer = Timer.scheduledTimer(withTimeInterval: 1.8, repeats: false) { [weak self] _ in
            self?.endAnnotateFingerPassThrough()
        }
    }

    private func endAnnotateFingerPassThrough() {
        fingerPassThroughTimer?.invalidate()
        fingerPassThroughTimer = nil
        if let m = fingerPassThroughMonitor {
            NSEvent.removeMonitor(m)
            fingerPassThroughMonitor = nil
        }
        canvasPanel.ignoresMouseEvents = (currentMode == .passThrough)
    }

    private func beginAnnotateScrollPassThrough(_ event: NSEvent) {
        guard currentMode == .annotate else { return }
        canvasPanel.ignoresMouseEvents = true
        if let cgEvent = event.cgEvent?.copy() {
            cgEvent.post(tap: .cgSessionEventTap)
        }
        if scrollPassThroughMonitor == nil {
            scrollPassThroughMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.scrollWheel]) { [weak self] _ in
                DispatchQueue.main.async {
                    self?.scheduleRestoreFromScrollPassThrough()
                }
            }
        }
        scheduleRestoreFromScrollPassThrough()
    }

    private func scheduleRestoreFromScrollPassThrough() {
        scrollPassThroughTimer?.invalidate()
        scrollPassThroughTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            if let m = self.scrollPassThroughMonitor {
                NSEvent.removeMonitor(m)
                self.scrollPassThroughMonitor = nil
            }
            self.scrollPassThroughTimer = nil
            self.canvasPanel.ignoresMouseEvents = (self.currentMode == .passThrough)
        }
    }

    private func makeGlassContainer(frame: NSRect, cornerRadius: CGFloat) -> (root: NSView, holder: NSView, rim: GlassRimView) {
        let holder = NSView(frame: NSRect(origin: .zero, size: frame.size))
        holder.autoresizingMask = [.width, .height]

        let rim = GlassRimView(cornerRadius: cornerRadius, palette: glassPalette, opacityLevel: glassOpacityLevel)
        rim.frame = holder.bounds
        rim.autoresizingMask = [.width, .height]
        holder.addSubview(rim)

        let isDark = adaptedBackdropIsDark ?? isDarkEffectiveAppearance(toolbarPanel?.contentView)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: frame)
            glass.cornerRadius = cornerRadius
            glass.style = resolvedGlassStyle()
            glass.tintColor = resolvedGlassTint(isDark: isDark)
            if #available(macOS 27.0, *) {
                glass.effectIsInteractive = false
            }
            glass.wantsLayer = true
            glass.layer?.masksToBounds = false
            glass.autoresizingMask = [.width, .height]
            glass.contentView = holder
            applySoftFloatingShadow(to: glass, isDark: isDark)
            return (glass, holder, rim)
        } else {
            let fallback = NSVisualEffectView(frame: frame)
            fallback.material = isDark ? .hudWindow : .popover
            fallback.blendingMode = .behindWindow
            fallback.state = .active
            fallback.wantsLayer = true
            fallback.layer?.cornerRadius = cornerRadius
            fallback.layer?.cornerCurve = .continuous
            fallback.layer?.masksToBounds = true
            fallback.autoresizingMask = [.width, .height]
            fallback.addSubview(holder)
            return (fallback, holder, rim)
        }
    }

    private func applySoftFloatingShadow(to view: NSView, isDark: Bool) {
        view.wantsLayer = true
        view.layer?.shadowColor = NSColor.black.cgColor
        view.layer?.shadowOpacity = isDark ? 0.28 : 0.12
        view.layer?.shadowRadius = 7.0
        view.layer?.shadowOffset = CGSize(width: 0, height: -2)
    }

    @available(macOS 26.0, *)
    private func resolvedGlassStyle() -> NSGlassEffectView.Style {
        glassOpacityLevel <= 0.48 ? .clear : .regular
    }

    private func resolvedGlassTint(isDark: Bool) -> NSColor? {
        if glassOpacityLevel <= 0.48 {
            let extra = max(0.0, (glassOpacityLevel - 0.20) / 0.28)
            if isDark {
                return NSColor(white: 1.0, alpha: 0.09 + extra * 0.12)
            } else {
                return NSColor(white: 1.0, alpha: 0.16 + extra * 0.24)
            }
        } else {
            let normalized = min(1.0, max(0.0, (glassOpacityLevel - 0.48) / 0.30))
            let base = glassPalette.tintColor(isDark: isDark)
            return base.withAlphaComponent(0.28 + normalized * (isDark ? 0.38 : 0.46))
        }
    }

    private func refreshAllSubviews(_ view: NSView?, skipRim: Bool = false) {
        guard let view = view else { return }
        if let rim = view as? GlassRimView {
            if !skipRim { rim.updateColors() }
        } else {
            view.needsDisplay = true
        }
        for sub in view.subviews {
            refreshAllSubviews(sub, skipRim: skipRim)
        }
    }

    private func applyAdaptedAppearance(isDark: Bool) {
        let targetName: NSAppearance.Name = isDark ? .darkAqua : .aqua
        if adaptedBackdropIsDark == isDark, toolbarPanel?.appearance?.name == targetName {
            return
        }
        let hadPrevious = (adaptedBackdropIsDark != nil)
        adaptedBackdropIsDark = isDark
        let targetAppearance = NSAppearance(named: targetName)
        toolbarPanel?.appearance = targetAppearance
        quickMenuPanel?.appearance = targetAppearance
        recordPickerPanel?.appearance = targetAppearance
        for slot in quickMenuSlots {
            if #available(macOS 26.0, *) {
                if let glass = slot.rootView as? NSGlassEffectView {
                    glass.style = resolvedGlassStyle()
                    glass.tintColor = resolvedGlassTint(isDark: isDark)
                    applySoftFloatingShadow(to: glass, isDark: isDark)
                }
            } else if let vfx = slot.rootView as? NSVisualEffectView {
                vfx.material = isDark ? .hudWindow : .popover
            }
            slot.rimView.palette = glassPalette
            slot.rimView.opacityLevel = glassOpacityLevel
            slot.rimView.updateColors(isDarkOverride: isDark, animated: hadPrevious)
            slot.glyphView.needsDisplay = true
        }
        applyGlassAppearance(animated: hadPrevious)
        updateToolSelectionPillColors(animated: hadPrevious)
        refreshAllSubviews(toolbarPanel?.contentView, skipRim: true)
        refreshAllSubviews(toolbarContentHolder, skipRim: true)
        refreshAllSubviews(recordPickerPanel?.contentView, skipRim: true)
        ballView?.needsDisplay = true
    }

    // Debounced backdrop check for discrete events (app switch, drag end, morph settle)
    private func scheduleBackdropSampleDebounced(delay: TimeInterval = 0.25, force: Bool = false) {
        backdropDebounceWorkItem?.cancel()
        if isWhiteboardActive {
            applyAdaptedAppearance(isDark: false)
            return
        }
        let item = DispatchWorkItem { [weak self] in
            self?.performBackdropSample(force: force, throttle: 0.09)
        }
        backdropDebounceWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func performBackdropSample(force: Bool = false, throttle: CFTimeInterval = 0.09) {
        if isWhiteboardActive {
            applyAdaptedAppearance(isDark: false)
            return
        }
        guard !isRecordingScreen,
              !isMorphing,
              let panel = toolbarPanel,
              panel.isVisible,
              panel.alphaValue > 0.1 else {
            return
        }
        guard CGPreflightScreenCaptureAccess() else {
            if adaptedBackdropIsDark != nil {
                adaptedBackdropIsDark = nil
                panel.appearance = nil
                applyGlassAppearance()
                updateToolSelectionPillColors()
                refreshAllSubviews(panel.contentView)
                refreshAllSubviews(toolbarContentHolder)
            }
            return
        }
        if isSamplingBackdrop {
            // Queue one follow-up sample so rapid drags or mouseUp NEVER drop the final background!
            pendingBackdropResample = true
            if force { pendingBackdropForce = true }
            return
        }
        let now = CACurrentMediaTime()
        if !force && (now - lastBackdropSampleTime) < throttle {
            return
        }

        let glassScreenRect = panel.frame.insetBy(dx: glassEdgeInset, dy: glassEdgeInset)
        guard glassScreenRect.width >= 10, glassScreenRect.height >= 10 else { return }

        let screen = activeScreen()
        let targetDisplayID = displayID(for: screen)
        let screenFrame = screen.frame
        let localX = max(0, min(screenFrame.width - 4, glassScreenRect.origin.x - screenFrame.origin.x))
        let localY = max(0, min(screenFrame.height - 4, screenFrame.maxY - glassScreenRect.maxY))
        let localW = max(4, min(screenFrame.width - localX, glassScreenRect.width))
        let localH = max(4, min(screenFrame.height - localY, glassScreenRect.height))
        let sourceRect = CGRect(x: localX, y: localY, width: localW, height: localH)

        if #available(macOS 14.0, *) {
            isSamplingBackdrop = true
            pendingBackdropResample = false
            pendingBackdropForce = false
            lastBackdropSampleTime = now
            let myPID = ProcessInfo.processInfo.processIdentifier
            let existingFilter: SCContentFilter? = (cachedSCDisplayID == targetDisplayID)
                ? (cachedSCFilter as? SCContentFilter)
                : nil

            Task { @MainActor [weak self] in
                let result = await VellumController.captureBackdropLuminance(
                    displayID: targetDisplayID,
                    sourceRect: sourceRect,
                    excludingPID: myPID,
                    cachedFilter: existingFilter
                )
                guard let self = self else { return }
                self.isSamplingBackdrop = false
                if let newFilter = result.filter {
                    self.cachedSCDisplayID = targetDisplayID
                    self.cachedSCFilter = newFilter
                } else {
                    self.cachedSCFilter = nil
                    self.cachedSCDisplayID = 0
                }
                if !self.isWhiteboardActive, let lum = result.luminance {
                    let currentlyDark = self.adaptedBackdropIsDark ?? isDarkEffectiveAppearance(self.toolbarPanel?.contentView)
                    let nextDark: Bool = currentlyDark ? (lum <= 0.50) : (lum < 0.40)
                    self.applyAdaptedAppearance(isDark: nextDark)
                }
                if self.pendingBackdropResample {
                    let shouldForce = self.pendingBackdropForce
                    self.pendingBackdropResample = false
                    self.pendingBackdropForce = false
                    self.performBackdropSample(force: shouldForce, throttle: 0.08)
                }
            }
        }
    }

    @available(macOS 14.0, *)
    private static func captureBackdropLuminance(
        displayID: CGDirectDisplayID,
        sourceRect: CGRect,
        excludingPID: pid_t,
        cachedFilter: SCContentFilter?
    ) async -> (luminance: CGFloat?, filter: SCContentFilter?) {
        let config = SCStreamConfiguration()
        config.sourceRect = sourceRect
        // CRITICAL: macOS 27 SCScreenshotManager letterboxes with black pixels if output aspect != sourceRect aspect!
        // Match sourceRect's exact aspect ratio (rounded to even pixels) for 0% letterboxing on horizontal, vertical, and 48x48 ball.
        let baseEdge: CGFloat = 16.0
        if sourceRect.width >= sourceRect.height {
            let aspect = min(20.0, sourceRect.width / max(1.0, sourceRect.height))
            let targetW = max(16, min(320, Int(round(baseEdge * aspect / 2.0)) * 2))
            config.width = targetW
            config.height = Int(baseEdge)
        } else {
            let aspect = min(20.0, sourceRect.height / max(1.0, sourceRect.width))
            let targetH = max(16, min(320, Int(round(baseEdge * aspect / 2.0)) * 2))
            config.width = Int(baseEdge)
            config.height = targetH
        }
        config.showsCursor = false
        config.preservesAspectRatio = true
        config.scalesToFit = true

        // Fast path: reuse cached SCContentFilter (0 WindowServer enumeration IPC!)
        if let filter = cachedFilter {
            if let cgImage = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) {
                let lum = autoreleasepool { averageLuminance(of: cgImage) }
                return (lum, filter)
            }
        }

        // Cold/rebuild path: fetch SCShareableContent once per display
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
                return (nil, nil)
            }
            let excludedApps = content.applications.filter { $0.processID == excludingPID }
            let filter = SCContentFilter(display: scDisplay, excludingApplications: excludedApps, exceptingWindows: [])
            let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let lum = autoreleasepool { averageLuminance(of: cgImage) }
            return (lum, filter)
        } catch {
            return (nil, nil)
        }
    }

    private static func averageLuminance(of image: CGImage) -> CGFloat? {
        let w = max(1, min(320, image.width))
        let h = max(1, min(320, image.height))
        let bytesPerRow = w * 4
        var pixels = [UInt8](repeating: 0, count: h * bytesPerRow)
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(
            data: &pixels,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: sharedColorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        var totalLum: CGFloat = 0
        let count = w * h
        for i in 0..<count {
            let base = i * 4
            let r = CGFloat(pixels[base])
            let g = CGFloat(pixels[base + 1])
            let b = CGFloat(pixels[base + 2])
            totalLum += (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255.0
        }
        return totalLum / CGFloat(count)
    }

    private func applyGlassAppearance(animated: Bool = false) {
        let isDark = adaptedBackdropIsDark ?? isDarkEffectiveAppearance(toolbarPanel?.contentView)
        if #available(macOS 15.0, *) {
            (scRecordingEngine as? ScreenRecordingEngine)?.hud.refreshGlass()
        }
        if #available(macOS 26.0, *) {
            let style = resolvedGlassStyle()
            let tint = resolvedGlassTint(isDark: isDark)
            if let glass = toolbarGlassAnyView as? NSGlassEffectView {
                glass.style = style
                glass.tintColor = tint
                applySoftFloatingShadow(to: glass, isDark: isDark)
            }
            if let glass = recordPickerGlassView as? NSGlassEffectView {
                glass.style = style
                glass.tintColor = tint
                applySoftFloatingShadow(to: glass, isDark: isDark)
            }
            for slot in quickMenuSlots {
                if let glass = slot.rootView as? NSGlassEffectView {
                    glass.style = style
                    glass.tintColor = tint
                    applySoftFloatingShadow(to: glass, isDark: isDark)
                }
            }
        } else {
            if let vfx = toolbarGlassAnyView as? NSVisualEffectView {
                vfx.material = isDark ? .hudWindow : .popover
            }
            if let vfx = recordPickerGlassView as? NSVisualEffectView {
                vfx.material = isDark ? .hudWindow : .popover
            }
            for slot in quickMenuSlots {
                if let vfx = slot.rootView as? NSVisualEffectView {
                    vfx.material = isDark ? .hudWindow : .popover
                }
            }
        }
        toolbarRimView?.palette = glassPalette
        toolbarRimView?.opacityLevel = glassOpacityLevel
        toolbarRimView?.updateColors(isDarkOverride: isDark, animated: animated)
        recordPickerRimView?.palette = glassPalette
        recordPickerRimView?.opacityLevel = glassOpacityLevel
        recordPickerRimView?.updateColors(isDarkOverride: isDark, animated: animated)
        for slot in quickMenuSlots {
            slot.rimView.palette = glassPalette
            slot.rimView.opacityLevel = glassOpacityLevel
            slot.rimView.updateColors(isDarkOverride: isDark, animated: animated)
        }
    }

    private func setupToolbarPanel() {
        let initialRect = NSRect(x: 0, y: 0, width: 640 + glassEdgeInset * 2, height: 46 + glassEdgeInset * 2)
        toolbarPanel = InteractivePanel(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        toolbarPanel.isFloatingPanel = true
        toolbarPanel.becomesKeyOnlyIfNeeded = true
        toolbarPanel.hidesOnDeactivate = false
        toolbarPanel.isOpaque = false
        toolbarPanel.backgroundColor = .clear
        toolbarPanel.hasShadow = false
        toolbarPanel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 3)
        toolbarPanel.appearance = nil
        toolbarPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        toolbarPanel.onPencilDoubleTap = { [weak self] event in
            self?.handlePencilDoubleTap(event)
        }

        let glassFrame = NSRect(x: glassEdgeInset, y: glassEdgeInset, width: initialRect.width - glassEdgeInset * 2, height: 46)
        let built = makeGlassContainer(frame: glassFrame, cornerRadius: 23)
        toolbarGlassAnyView = built.root
        toolbarContentHolder = built.holder
        toolbarRimView = built.rim
        toolbarRimView.onAppearanceChange = { [weak self] in
            self?.applyGlassAppearance()
            self?.updateToolSelectionPillColors()
        }
        toolbarContentHolder.wantsLayer = true
        toolbarContentHolder.layer?.masksToBounds = true

        stackView = NSStackView()
        stackView.orientation = .horizontal
        stackView.alignment = .centerY
        stackView.spacing = 2
        stackView.wantsLayer = true
        stackView.translatesAutoresizingMaskIntoConstraints = false
        toolbarContentHolder.addSubview(stackView)

        // Sliding GPU glass pill sitting directly behind the 5 ToolIconButtons
        toolSelectionPillLayer.cornerRadius = 9.5
        toolSelectionPillLayer.cornerCurve = .continuous
        toolSelectionPillLayer.borderWidth = 0.8
        toolSelectionPillLayer.zPosition = -1
        stackView.layer?.addSublayer(toolSelectionPillLayer)
        updateToolSelectionPillColors()

        horizontalStackConstraints = [
            stackView.trailingAnchor.constraint(equalTo: toolbarContentHolder.trailingAnchor, constant: -12),
            stackView.centerYAnchor.constraint(equalTo: toolbarContentHolder.centerYAnchor)
        ]
        verticalStackConstraints = [
            stackView.bottomAnchor.constraint(equalTo: toolbarContentHolder.bottomAnchor, constant: -12),
            stackView.centerXAnchor.constraint(equalTo: toolbarContentHolder.centerXAnchor)
        ]
        NSLayoutConstraint.activate(horizontalStackConstraints)

        toolbarDividers.removeAll()
        func addGroupDivider(after previousView: NSView, beforeSpacing: CGFloat = 7, afterSpacing: CGFloat = 7) {
            let div = DividerView()
            toolbarDividers.append(div)
            stackView.addArrangedSubview(div)
            stackView.setCustomSpacing(beforeSpacing, after: previousView)
            stackView.setCustomSpacing(afterSpacing, after: div)
        }

        // Uniform 30x30 icon button grid with 2pt intra-group spacing (= 32pt center-to-center rhythm across all groups)
        // 1. Far-left: Glass Opacity Popover Button (◐) + Whiteboard Toggle
        opacityButton = PillButton(
            symbolName: "circle.lefthalf.filled",
            symbolPointSize: 13.0,
            symbolWeight: .medium,
            horizontalPadding: 0,
            height: 30,
            minWidth: 30,
            cornerRadius: 15,
            bgColor: .clear,
            textColor: .labelColor
        ) { [weak self] in
            self?.toggleOpacityPopover()
        }
        opacityButton.usesDynamicGlassInk = true
        stackView.addArrangedSubview(opacityButton)
        stackView.setCustomSpacing(2, after: opacityButton)

        whiteboardButton = WhiteboardIconButton { [weak self] in
            self?.toggleWhiteboard()
        }
        stackView.addArrangedSubview(whiteboardButton)
        addGroupDivider(after: whiteboardButton)

        // 2. 5 Pure-Icon Tools: Hand (Pass-through) + Pen + Highlighter + Arrow + Eraser
        let tools: [DrawTool] = [.hand, .pen, .highlighter, .arrow, .eraser]
        for tool in tools {
            let btn = ToolIconButton(tool: tool) { [weak self] in
                self?.selectTool(tool)
            }
            toolButtons.append(btn)
            stackView.addArrangedSubview(btn)
        }
        if let lastToolBtn = toolButtons.last {
            addGroupDivider(after: lastToolBtn, beforeSpacing: 7, afterSpacing: 10)
        }

        // 3. 4 Ink Color Dots (22x22 cells, 4pt intra-group spacing; 10pt divider spacing compensates (30-22)/2)
        for (idx, color) in palette.enumerated() {
            let dot = ColorDotButton(color: color) { [weak self] in
                self?.selectColor(index: idx)
            }
            colorButtons.append(dot)
            stackView.addArrangedSubview(dot)
            if idx < palette.count - 1 {
                stackView.setCustomSpacing(4, after: dot)
            }
        }
        if let lastColorDot = colorButtons.last {
            addGroupDivider(after: lastColorDot, beforeSpacing: 10, afterSpacing: 7)
        }

        // 4. Undo & Clear Pair
        let undoBtn = PillButton(
            symbolName: "arrow.uturn.backward",
            symbolPointSize: 14.0,
            symbolWeight: .medium,
            horizontalPadding: 0,
            height: 30,
            minWidth: 30,
            cornerRadius: 15,
            bgColor: .clear,
            textColor: .labelColor
        ) { [weak self] in
            self?.canvasView.undo()
        }
        undoBtn.usesDynamicGlassInk = true
        undoBtn.symbolOpticalOffset = NSPoint(x: 0.0, y: 0.05)
        let clearBtn = PillButton(
            symbolName: "trash",
            symbolPointSize: 13.5,
            symbolWeight: .medium,
            horizontalPadding: 0,
            height: 30,
            minWidth: 30,
            cornerRadius: 15,
            bgColor: .clear,
            textColor: .labelColor
        ) { [weak self] in
            self?.canvasView.clear()
        }
        clearBtn.usesDynamicGlassInk = true
        stackView.addArrangedSubview(undoBtn)
        stackView.setCustomSpacing(2, after: undoBtn)
        stackView.addArrangedSubview(clearBtn)
        addGroupDivider(after: clearBtn)

        // 5. Screen Record + Screenshot Group (identical 13.2pt ink height, aligned top/center/bottom, borderless)
        screenRecordButton = PillButton(
            title: "",
            symbolName: "record.circle",
            symbolPointSize: 13.0,
            symbolWeight: .medium,
            font: .monospacedDigitSystemFont(ofSize: 12.0, weight: .semibold),
            horizontalPadding: 0,
            height: 30,
            minWidth: 30,
            cornerRadius: 15,
            bgColor: .clear,
            textColor: .labelColor
        ) { [weak self] in
            self?.toggleScreenRecording()
        }
        screenRecordButton.usesDynamicGlassInk = true
        stackView.addArrangedSubview(screenRecordButton)
        stackView.setCustomSpacing(2, after: screenRecordButton)

        screenshotButton = PillButton(
            title: "",
            symbolName: "camera",
            symbolPointSize: 14.0,
            symbolWeight: .medium,
            horizontalPadding: 0,
            height: 30,
            minWidth: 30,
            cornerRadius: 15,
            bgColor: .clear,
            textColor: .labelColor
        ) { [weak self] in
            self?.captureAndCopyScreenshot()
        }
        screenshotButton.usesDynamicGlassInk = true
        stackView.addArrangedSubview(screenshotButton)
        stackView.setCustomSpacing(2, after: screenshotButton)

        clearOutputDirButton = PillButton(
            title: "",
            symbolName: "folder.badge.minus",
            symbolPointSize: 13.0,
            symbolWeight: .medium,
            horizontalPadding: 0,
            height: 30,
            minWidth: 30,
            cornerRadius: 15,
            bgColor: .clear,
            textColor: .labelColor
        ) { [weak self] in
            self?.clearOutputDirectory()
        }
        clearOutputDirButton.usesDynamicGlassInk = true
        clearOutputDirButton.symbolOpticalOffset = NSPoint(x: 0.4, y: 0.0)
        stackView.addArrangedSubview(clearOutputDirButton)
        addGroupDivider(after: clearOutputDirButton)

        // 6. Far-right Window Control Group: Collapse + Drag Handle
        let collapseBtn = PillButton(
            symbolName: "arrow.down.right.and.arrow.up.left",
            symbolPointSize: 13.0,
            symbolWeight: .medium,
            horizontalPadding: 0,
            height: 30,
            minWidth: 30,
            cornerRadius: 15,
            bgColor: .clear,
            textColor: .labelColor
        ) { [weak self] in
            self?.collapseToBall()
        }
        collapseBtn.usesDynamicGlassInk = true
        stackView.addArrangedSubview(collapseBtn)
        stackView.setCustomSpacing(3, after: collapseBtn)

        let handle = DragHandleView()
        handle.onDragDelta = { [weak self] dx, dy in
            self?.moveToolbar(dx: dx, dy: dy)
        }
        handle.onDragEnd = { [weak self] in
            self?.scheduleBackdropSampleDebounced(delay: 0.12, force: true)
        }
        dragHandleView = handle
        stackView.addArrangedSubview(handle)

        // Embedded 48x48 BallView inside the SAME Liquid Glass container for flicker-free morphing
        ballView = BallView(frame: NSRect(x: 0, y: 0, width: 48, height: 48))
        ballView.wantsLayer = true
        ballView.translatesAutoresizingMaskIntoConstraints = false
        ballView.currentTool = currentTool
        ballView.inkColor = color(for: currentTool)
        ballView.menu = buildContextMenu()
        ballView.isHidden = true
        ballView.alphaValue = 0.0
        ballView.onDragDelta = { [weak self] dx, dy in
            self?.dismissQuickToolMenu(animated: false)
            self?.moveToolbar(dx: dx, dy: dy)
        }
        ballView.onDragEnd = { [weak self] in
            self?.scheduleBackdropSampleDebounced(delay: 0.12, force: true)
        }
        ballView.onTap = { [weak self] in
            guard let self = self else { return }
            if self.isQuickMenuOpen {
                self.dismissQuickToolMenu(animated: true)
            } else {
                self.expandFromBall()
            }
        }
        ballView.onLongPressStart = { [weak self] in
            self?.showQuickToolMenu()
        }
        ballView.onLongPressDrag = { [weak self] screenPoint in
            self?.updateQuickToolHover(at: screenPoint)
        }
        ballView.onLongPressEnd = { [weak self] screenPoint in
            self?.finishQuickToolLongPress(at: screenPoint)
        }
        toolbarContentHolder.addSubview(ballView)
        NSLayoutConstraint.activate([
            ballView.centerXAnchor.constraint(equalTo: toolbarContentHolder.centerXAnchor),
            ballView.centerYAnchor.constraint(equalTo: toolbarContentHolder.centerYAnchor),
            ballView.widthAnchor.constraint(equalToConstant: 48),
            ballView.heightAnchor.constraint(equalToConstant: 48)
        ])

        toolbarContentHolder.menu = buildContextMenu()
        let wrapper = NSView(frame: NSRect(origin: .zero, size: initialRect.size))
        wrapper.wantsLayer = true
        wrapper.autoresizingMask = [.width, .height]
        toolbarGlassAnyView.frame = wrapper.bounds.insetBy(dx: glassEdgeInset, dy: glassEdgeInset)
        toolbarGlassAnyView.autoresizingMask = [.width, .height]
        wrapper.addSubview(toolbarGlassAnyView)
        toolbarWrapperView = wrapper
        toolbarPanel.contentView = wrapper
        applyToolbarOrientation(resizeIfExpanded: false)
        layoutToolbarCenteredAtTop()
    }

    private func updateToolSelectionPillColors(animated: Bool = false) {
        let isDark = adaptedBackdropIsDark ?? isDarkEffectiveAppearance(toolbarPanel?.contentView)
        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(0.16)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1.0))
        } else {
            CATransaction.setDisableActions(true)
        }
        toolSelectionPillLayer.backgroundColor = (isDark ? NSColor(white: 1.0, alpha: 0.16) : NSColor(white: 1.0, alpha: 0.55)).cgColor
        toolSelectionPillLayer.borderColor = (isDark ? NSColor(white: 1.0, alpha: 0.24) : NSColor(white: 0.0, alpha: 0.14)).cgColor
        CATransaction.commit()
    }

    private func updateToolSelectionPill(animated: Bool) {
        guard let selectedBtn = toolButtons.first(where: { $0.tool == currentTool }) else { return }
        toolbarContentHolder.layoutSubtreeIfNeeded()
        stackView.layoutSubtreeIfNeeded()
        let targetFrame = selectedBtn.frame.insetBy(dx: 0.5, dy: 0.5)
        guard targetFrame.width > 4, targetFrame.height > 4 else { return }

        let targetPos = CGPoint(x: targetFrame.midX, y: targetFrame.midY)
        let targetBounds = CGRect(origin: .zero, size: targetFrame.size)

        if !animated || !hasPositionedToolPill {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            toolSelectionPillLayer.bounds = targetBounds
            toolSelectionPillLayer.position = targetPos
            toolSelectionPillLayer.transform = CATransform3DIdentity
            CATransaction.commit()
            hasPositionedToolPill = true
            return
        }

        let currentPos = toolSelectionPillLayer.presentation()?.position ?? toolSelectionPillLayer.position
        let dx = abs(targetPos.x - currentPos.x)
        let dy = abs(targetPos.y - currentPos.y)
        let travel = hypot(dx, dy)
        guard travel > 0.5 else { return }

        // Smooth Apple spring glide with subtle liquid-capsule stretch along travel axis
        let posSpring = CASpringAnimation(keyPath: "position")
        posSpring.fromValue = currentPos
        posSpring.toValue = targetPos
        posSpring.mass = 1.0
        posSpring.stiffness = 380.0
        posSpring.damping = 27.0
        posSpring.duration = posSpring.settlingDuration

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        toolSelectionPillLayer.bounds = targetBounds
        toolSelectionPillLayer.position = targetPos
        CATransaction.commit()
        toolSelectionPillLayer.add(posSpring, forKey: "slidePosition")

        if travel > 16.0 {
            let stretchKey = CAKeyframeAnimation(keyPath: "transform")
            let sx: CGFloat = (dx >= dy) ? 1.16 : 0.90
            let sy: CGFloat = (dx >= dy) ? 0.90 : 1.16
            let midTransform = CATransform3DMakeScale(sx, sy, 1.0)
            stretchKey.values = [CATransform3DIdentity, midTransform, CATransform3DIdentity]
            stretchKey.keyTimes = [0.0, 0.35, 1.0]
            stretchKey.duration = 0.24
            stretchKey.timingFunctions = [
                CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1.0),
                CAMediaTimingFunction(controlPoints: 0.3, 0.0, 0.2, 1.0)
            ]
            toolSelectionPillLayer.add(stretchKey, forKey: "liquidStretch")
        }
    }

    // MARK: - Glass Transparency Popover (Pure Single-Slider, No Morandi Palette)

    private func toggleOpacityPopover() {
        dismissRecordPicker(animated: false)
        if let pop = opacityPopover, pop.isShown {
            pop.performClose(nil)
            return
        }

        let pop = NSPopover()
        pop.behavior = .transient
        pop.appearance = nil
        pop.contentSize = NSSize(width: 204, height: 62)

        let vc = NSViewController()
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 204, height: 62))

        let title2 = NSTextField(labelWithString: "磨砂通透度")
        title2.font = .systemFont(ofSize: 12, weight: .medium)
        title2.textColor = .labelColor

        let pct = Int(round((1.0 - glassOpacityLevel) * 100.0))
        let pctLabel = NSTextField(labelWithString: "\(pct)% 透明")
        pctLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        pctLabel.textColor = .secondaryLabelColor
        pctLabel.alignment = .right
        opacityPercentLabel = pctLabel

        let header2 = NSStackView(views: [title2, NSView(), pctLabel])
        header2.orientation = .horizontal
        header2.alignment = .centerY

        let slider = NSSlider(
            value: Double(1.0 - glassOpacityLevel),
            minValue: 0.22,
            maxValue: 0.80,
            target: self,
            action: #selector(glassTransparencySliderChanged(_:))
        )
        slider.isContinuous = true
        slider.controlSize = .small
        opacitySlider = slider

        let mainCol = NSStackView(views: [header2, slider])
        mainCol.orientation = .vertical
        mainCol.alignment = .leading
        mainCol.spacing = 7
        mainCol.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(mainCol)

        NSLayoutConstraint.activate([
            mainCol.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            mainCol.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            mainCol.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            header2.widthAnchor.constraint(equalTo: mainCol.widthAnchor),
            slider.widthAnchor.constraint(equalTo: mainCol.widthAnchor)
        ])

        vc.view = container
        pop.contentViewController = vc
        opacityPopover = pop
        pop.show(relativeTo: opacityButton.bounds, of: opacityButton, preferredEdge: isVerticalToolbar ? .maxX : .minY)
    }

    @objc private func glassTransparencySliderChanged(_ sender: NSSlider) {
        let transparency = min(max(CGFloat(sender.doubleValue), 0.22), 0.80)
        let opacityLevel = min(max(1.0 - transparency, 0.20), 0.78)
        glassOpacityLevel = opacityLevel
        UserDefaults.standard.set(Double(opacityLevel), forKey: PrefKey.glassOpacityLevel)
        let pct = Int(round((1.0 - opacityLevel) * 100.0))
        opacityPercentLabel?.stringValue = "\(pct)% 透明"
        applyGlassAppearance()
    }

    // MARK: - Status Bar & Context Menu

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let img = NSImage(systemSymbolName: "pencil.tip.crop.circle", accessibilityDescription: "Vellum")
            img?.isTemplate = true
            button.image = img
        }
        item.menu = buildContextMenu()
        statusItem = item
    }

    private func buildContextMenu() -> NSMenu {
        if let existing = sharedContextMenu {
            return existing
        }
        let menu = NSMenu()
        let expandItem = NSMenuItem(title: "展开工具条", action: #selector(menuExpandToolbar), keyEquivalent: "")
        expandItem.target = self
        let collapseItem = NSMenuItem(title: "缩成小圆球", action: #selector(menuCollapseToBall), keyEquivalent: "")
        collapseItem.target = self
        let orientItem = NSMenuItem(
            title: isVerticalToolbar ? "切换为横向展开" : "切换为竖向展开",
            action: #selector(menuToggleToolbarOrientation),
            keyEquivalent: ""
        )
        orientItem.target = self
        orientationMenuItems.append(orientItem)
        let clearItem = NSMenuItem(title: "清空屏幕笔迹", action: #selector(menuClearStrokes), keyEquivalent: "")
        clearItem.target = self
        let micItem = NSMenuItem(title: "录屏收录麦克风", action: #selector(menuToggleMic), keyEquivalent: "")
        micItem.target = self
        micItem.state = recordMic ? .on : .off
        recordMicMenuItem = micItem
        let sysAudioItem = NSMenuItem(title: "录屏收录系统声音", action: #selector(menuToggleRecordSystemAudio), keyEquivalent: "")
        sysAudioItem.target = self
        sysAudioItem.state = recordSystemAudio ? .on : .off
        recordSystemAudioMenuItem = sysAudioItem
        let manageMediaItem = NSMenuItem(title: "管理截屏和录屏", action: #selector(menuOpenOutputFolder), keyEquivalent: "")
        manageMediaItem.target = self
        let clearMediaItem = NSMenuItem(title: "清空截屏和录屏文件夹", action: #selector(menuClearOutputFolder), keyEquivalent: "")
        clearMediaItem.target = self
        let quitItem = NSMenuItem(title: "退出 Vellum", action: #selector(menuQuitApp), keyEquivalent: "")
        quitItem.target = self

        menu.addItem(expandItem)
        menu.addItem(collapseItem)
        menu.addItem(orientItem)
        menu.addItem(clearItem)
        menu.addItem(.separator())
        menu.addItem(micItem)
        if #available(macOS 15.0, *) { menu.addItem(sysAudioItem) }
        menu.addItem(.separator())
        menu.addItem(manageMediaItem)
        menu.addItem(clearMediaItem)
        menu.addItem(.separator())
        menu.addItem(quitItem)
        sharedContextMenu = menu
        return menu
    }

    @objc private func menuToggleMic() {
        recordMic.toggle()
        UserDefaults.standard.set(recordMic, forKey: "vellum.recordMic")
        recordMicMenuItem?.state = recordMic ? .on : .off
        if isRecordingScreen { showToast("麦克风设置下次录屏生效") }
    }

    @objc private func menuToggleRecordSystemAudio() {
        recordSystemAudio.toggle()
        UserDefaults.standard.set(recordSystemAudio, forKey: PrefKey.recordSystemAudio)
        recordSystemAudioMenuItem?.state = recordSystemAudio ? .on : .off
        if isRecordingScreen { showToast("系统声音设置下次录屏生效") }
    }

    @objc private func menuToggleToolbarOrientation() {
        isVerticalToolbar.toggle()
        UserDefaults.standard.set(isVerticalToolbar, forKey: PrefKey.toolbarVertical)
        for item in orientationMenuItems {
            item.title = isVerticalToolbar ? "切换为横向展开" : "切换为竖向展开"
        }
        applyToolbarOrientation(resizeIfExpanded: true)
        showToast(isVerticalToolbar ? "已切换为竖向展开" : "已切换为横向展开", duration: 1.4)
    }

    private func applyToolbarOrientation(resizeIfExpanded: Bool) {
        opacityPopover?.performClose(nil)
        dismissRecordPicker(animated: false)
        stackView.orientation = isVerticalToolbar ? .vertical : .horizontal
        stackView.alignment = isVerticalToolbar ? .centerX : .centerY
        for div in toolbarDividers {
            div.isVerticalLayout = isVerticalToolbar
        }
        dragHandleView?.isVerticalLayout = isVerticalToolbar
        if isRecordingScreen {
            updateScreenRecordButtonAppearance(resizeToolbar: false)
        }
        NSLayoutConstraint.deactivate(horizontalStackConstraints)
        NSLayoutConstraint.deactivate(verticalStackConstraints)
        NSLayoutConstraint.activate(isVerticalToolbar ? verticalStackConstraints : horizontalStackConstraints)

        if resizeIfExpanded && !isCollapsed && !isMorphing {
            let oldFrame = toolbarPanel.frame
            let newSize = computedToolbarSize()
            let target: NSRect
            if isVerticalToolbar {
                target = clampedFrame(NSRect(x: round(oldFrame.maxX - newSize.width), y: round(oldFrame.maxY - newSize.height), width: newSize.width, height: newSize.height))
            } else {
                target = clampedFrame(NSRect(x: round(oldFrame.midX - newSize.width * 0.5), y: round(oldFrame.maxY - newSize.height), width: newSize.width, height: newSize.height))
            }
            let radius = (min(target.width, target.height) - glassEdgeInset * 2) * 0.5
            toolbarPanel.setFrame(target, display: true)
            if #available(macOS 26.0, *) {
                if let glass = toolbarGlassAnyView as? NSGlassEffectView {
                    glass.cornerRadius = radius
                }
            } else {
                toolbarGlassAnyView.layer?.cornerRadius = radius
            }
            toolbarRimView.cornerRadius = radius
            toolbarRimView.updateGeometry()
            updateToolSelectionPill(animated: false)

            // Crisp fluid pop-in on orientation pivot
            if let glassLayer = toolbarGlassAnyView.layer {
                let pop = CASpringAnimation(keyPath: "transform")
                pop.fromValue = makeCenteredScaleTransform(bounds: toolbarGlassAnyView.bounds, scale: 0.94)
                pop.toValue = CATransform3DIdentity
                pop.mass = 0.9
                pop.stiffness = 380.0
                pop.damping = 24.0
                pop.duration = pop.settlingDuration
                glassLayer.add(pop, forKey: "orientPivot")
            }

            repositionToast()
            scheduleBackdropSampleDebounced(delay: 0.2, force: true)
        }
    }

    @objc private func menuExpandToolbar() {
        if isCollapsed {
            expandFromBall()
        } else {
            toolbarPanel.setFrame(clampedFrame(toolbarPanel.frame), display: true)
            toolbarPanel.orderFrontRegardless()
        }
    }

    @objc private func menuCollapseToBall() {
        if !isCollapsed {
            collapseToBall()
        } else {
            toolbarPanel.setFrame(clampedFrame(toolbarPanel.frame), display: true)
            toolbarPanel.orderFrontRegardless()
        }
    }

    @objc private func menuClearStrokes() {
        canvasView.clear()
    }

    @objc private func menuOpenOutputFolder() {
        let targetPath = outputDir.standardizedFileURL.path
        let targetURL = URL(fileURLWithPath: targetPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: targetURL, withIntermediateDirectories: true)

        let opened = NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: targetPath)
        if !opened {
            let finderURL = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.open([targetURL], withApplicationAt: finderURL, configuration: config)
        } else {
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate()
        }
    }

    @objc private func menuClearOutputFolder() {
        clearOutputDirectory()
    }

    @objc private func menuQuitApp() {
        NSApp.terminate(nil)
    }

    // MARK: - Zero-Resize VSync Fluid Spring Liquid Glass Morph (Zero Per-Frame WindowServer IPC!)

    private func computedToolbarSize() -> NSSize {
        toolbarContentHolder.layoutSubtreeIfNeeded()
        stackView.layoutSubtreeIfNeeded()
        let fit = stackView.fittingSize
        // 8pt leading/top (centers 30pt opacity button at 23pt = exact semicircle cap center) + 12pt trailing/bottom (balances 6-dot drag handle)
        if isVerticalToolbar {
            return NSSize(width: 46 + glassEdgeInset * 2, height: ceil(fit.height) + 20 + glassEdgeInset * 2)
        } else {
            return NSSize(width: ceil(fit.width) + 20 + glassEdgeInset * 2, height: 46 + glassEdgeInset * 2)
        }
    }

    private func layoutToolbarCenteredAtTop() {
        let size = computedToolbarSize()
        let screen = NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x = isVerticalToolbar ? round(visible.maxX - size.width - 24) : round(visible.midX - size.width * 0.5)
        let y = isVerticalToolbar ? round(visible.midY - size.height * 0.5) : round(visible.maxY - 64 - size.height)
        toolbarPanel.setFrame(clampedFrame(NSRect(x: x, y: y, width: size.width, height: size.height)), display: true)
        updateToolSelectionPill(animated: false)
    }

    private func activeVisibleFrame(for rect: NSRect) -> NSRect {
        let center = NSPoint(x: rect.midX, y: rect.midY)
        let screen = NSScreen.screens.first(where: { $0.frame.contains(center) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        return screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    }

    private func clampedFrame(_ rect: NSRect, padding: CGFloat = 4) -> NSRect {
        let visible = activeVisibleFrame(for: rect)
        let maxX = max(visible.minX + padding, visible.maxX - rect.width - padding)
        let maxY = max(visible.minY + padding, visible.maxY - rect.height - padding)
        let x = min(max(rect.origin.x, visible.minX + padding), maxX)
        let y = min(max(rect.origin.y, visible.minY + padding), maxY)
        return NSRect(x: round(x), y: round(y), width: rect.width, height: rect.height)
    }

    private func collapseToBall() {
        startMorph(toCollapsed: true)
    }

    private func expandFromBall() {
        startMorph(toCollapsed: false)
    }

    private func startMorph(toCollapsed: Bool) {
        opacityPopover?.performClose(nil)
        dismissRecordPicker(animated: false)
        dismissQuickToolMenu(animated: false)
        syncBallViewState()

        let now = CACurrentMediaTime()
        var currentVelocity: CGFloat = 0.0

        if isMorphing {
            // 100% seamless mid-flight interruption: reuse existing fixed morph envelope & preserve exact velocity!
            let elapsed = max(0.0, now - morphStartTime)
            let state = morphSpring.evaluate(elapsed: elapsed, from: morphStartValue, to: morphTarget, initialVelocity: morphInitialVelocity)
            morphProgress = state.value
            currentVelocity = state.velocity
        } else {
            let currentFrame = toolbarPanel.frame
            let collapsedSide = 48.0 + glassEdgeInset * 2
            let expandedSize = computedToolbarSize()

            if toCollapsed {
                morphExpandedPanelFrame = currentFrame
                let rawBall: NSRect
                if isVerticalToolbar {
                    rawBall = NSRect(x: currentFrame.midX - collapsedSide * 0.5, y: currentFrame.minY, width: collapsedSide, height: collapsedSide)
                } else {
                    rawBall = NSRect(x: currentFrame.maxX - collapsedSide, y: currentFrame.midY - collapsedSide * 0.5, width: collapsedSide, height: collapsedSide)
                }
                morphCollapsedPanelFrame = clampedFrame(rawBall)
                morphProgress = 0.0
            } else {
                morphCollapsedPanelFrame = currentFrame
                let rawExpanded: NSRect
                if isVerticalToolbar {
                    rawExpanded = NSRect(x: currentFrame.midX - expandedSize.width * 0.5, y: currentFrame.minY, width: expandedSize.width, height: expandedSize.height)
                } else {
                    rawExpanded = NSRect(x: currentFrame.maxX - expandedSize.width, y: currentFrame.midY - expandedSize.height * 0.5, width: expandedSize.width, height: expandedSize.height)
                }
                morphExpandedPanelFrame = clampedFrame(rawExpanded)
                morphProgress = 1.0
            }

            // Extra overshoot headroom (+24pt along morph axis) so liquid spring bounce NEVER clips!
            // Bypass AppKit's menu-bar frame constraint for this temporary transparent morph envelope
            // so the panel is NEVER pushed downward when expanding/collapsing near the top of the screen.
            let unionRect = morphExpandedPanelFrame.union(morphCollapsedPanelFrame)
            let overshootPadX: CGFloat = isVerticalToolbar ? 8.0 : 24.0
            let overshootPadY: CGFloat = isVerticalToolbar ? 24.0 : 8.0
            let requestedEnvelope = NSRect(
                x: round(unionRect.origin.x - overshootPadX),
                y: round(unionRect.origin.y - overshootPadY),
                width: round(unionRect.width + overshootPadX * 2),
                height: round(unionRect.height + overshootPadY * 2)
            )

            let expGlassScreen = morphExpandedPanelFrame.insetBy(dx: glassEdgeInset, dy: glassEdgeInset)
            let colGlassScreen = morphCollapsedPanelFrame.insetBy(dx: glassEdgeInset, dy: glassEdgeInset)

            // ONE SINGLE atomic panel resize to the fixed morph envelope (0 resizes during entire animation!)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            toolbarPanel.bypassFrameConstraint = true
            toolbarGlassAnyView.autoresizingMask = []
            toolbarPanel.setFrame(requestedEnvelope, display: false)
            // Always bind local glass coordinates to the ACTUAL realized panel frame (guarantees 0.0pt jump!)
            let actualEnvelope = toolbarPanel.frame
            morphEnvelopeFrame = actualEnvelope
            morphExpandedGlassLocal = NSRect(
                x: expGlassScreen.origin.x - actualEnvelope.origin.x,
                y: expGlassScreen.origin.y - actualEnvelope.origin.y,
                width: expGlassScreen.width,
                height: expGlassScreen.height
            )
            morphCollapsedGlassLocal = NSRect(
                x: colGlassScreen.origin.x - actualEnvelope.origin.x,
                y: colGlassScreen.origin.y - actualEnvelope.origin.y,
                width: colGlassScreen.width,
                height: colGlassScreen.height
            )
            let initGlass = toCollapsed ? morphExpandedGlassLocal : morphCollapsedGlassLocal
            toolbarGlassAnyView.frame = initGlass
            toolbarContentHolder.frame = NSRect(origin: .zero, size: initGlass.size)
            toolbarRimView.frame = toolbarContentHolder.bounds
            toolbarRimView.updateGeometry(for: toolbarContentHolder.bounds)
            CATransaction.commit()
            isMorphing = true
        }

        isCollapsed = toCollapsed
        morphStartValue = morphProgress
        morphTarget = toCollapsed ? 1.0 : 0.0
        morphInitialVelocity = currentVelocity
        morphStartTime = now
        morphSpring = toCollapsed
            ? FluidSpring(duration: 0.34, bounce: 0.14)
            : FluidSpring(duration: 0.40, bounce: 0.19)

        stackView.isHidden = false
        ballView.isHidden = false
        ballView.layer?.removeAnimation(forKey: "pressScale")

        startMorphDisplayLink()
        stepMorph(at: now)
    }

    private func startMorphDisplayLink() {
        morphDisplayLink?.invalidate()
        let link = toolbarWrapperView.displayLink(target: self, selector: #selector(handleMorphDisplayLink(_:)))
        link.add(to: .main, forMode: .common)
        morphDisplayLink = link
    }

    @objc private func handleMorphDisplayLink(_ link: CADisplayLink) {
        stepMorph(at: link.targetTimestamp)
    }

    private func stepMorph(at timestamp: CFTimeInterval) {
        let elapsed = max(0.0, timestamp - morphStartTime)
        let state = morphSpring.evaluate(
            elapsed: elapsed,
            from: morphStartValue,
            to: morphTarget,
            initialVelocity: morphInitialVelocity
        )
        let p = state.value
        morphProgress = p

        // Interpolate glass rect purely in local window coordinates (ZERO WindowServer setFrame calls!)
        let e = morphExpandedGlassLocal
        let c = morphCollapsedGlassLocal
        let span = max(abs(e.width - c.width), abs(e.height - c.height), 1.0)
        let remainingPt = abs(p - morphTarget) * span
        let speedPtPerSec = abs(state.velocity) * span
        let settled = (elapsed >= 0.08 && remainingPt < 0.18 && speedPtPerSec < 3.5) || elapsed >= 0.92
        let finalP = settled ? morphTarget : p
        let curW = max(44.0, e.width + (c.width - e.width) * finalP)
        let curH = max(44.0, e.height + (c.height - e.height) * finalP)
        let curX: CGFloat
        let curY: CGFloat
        if isVerticalToolbar {
            let midX = e.midX + (c.midX - e.midX) * finalP
            let minY = e.minY + (c.minY - e.minY) * finalP
            curX = midX - curW * 0.5
            curY = minY
        } else {
            let maxX = e.maxX + (c.maxX - e.maxX) * finalP
            let midY = e.midY + (c.midY - e.midY) * finalP
            curX = maxX - curW
            curY = midY - curH * 0.5
        }

        let maxXBound = morphEnvelopeFrame.width - glassEdgeInset
        let maxYBound = morphEnvelopeFrame.height - glassEdgeInset
        let safeW = min(curW, max(44.0, morphEnvelopeFrame.width - glassEdgeInset * 2))
        let safeH = min(curH, max(44.0, morphEnvelopeFrame.height - glassEdgeInset * 2))
        let safeX = min(max(glassEdgeInset, curX), max(glassEdgeInset, maxXBound - safeW))
        let safeY = min(max(glassEdgeInset, curY), max(glassEdgeInset, maxYBound - safeH))
        let glassRect = NSRect(x: safeX, y: safeY, width: safeW, height: safeH)
        let radius = min(safeW, safeH) * 0.5

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        toolbarGlassAnyView.frame = glassRect
        toolbarContentHolder.frame = NSRect(origin: .zero, size: glassRect.size)
        toolbarRimView.frame = toolbarContentHolder.bounds
        if #available(macOS 26.0, *) {
            if let glass = toolbarGlassAnyView as? NSGlassEffectView {
                glass.cornerRadius = radius
            }
        } else {
            toolbarGlassAnyView.layer?.cornerRadius = radius
            toolbarGlassAnyView.layer?.cornerCurve = .continuous
        }
        toolbarRimView.cornerRadius = radius
        toolbarRimView.updateGeometry(for: toolbarContentHolder.bounds)

        // "从哪来到哪去" zero-ghosting choreography:
        // Toolbar fades & subtly contracts in first 34%; ball blooms cleanly from 34% -> 84%
        let clampedP = max(0.0, min(1.0, finalP))
        let stackAlpha = smoothstep(1.0 - clampedP / 0.34)
        let ballAlpha = smoothstep((clampedP - 0.34) / 0.48)
        stackView.alphaValue = stackAlpha
        ballView.alphaValue = ballAlpha

        if let stackLayer = stackView.layer {
            let sScale = max(0.88, 1.0 - 0.10 * clampedP)
            let sx = stackView.bounds.midX
            let sy = stackView.bounds.midY
            var st = CATransform3DIdentity
            st = CATransform3DTranslate(st, sx, sy, 0)
            st = CATransform3DScale(st, sScale, sScale, 1.0)
            st = CATransform3DTranslate(st, -sx, -sy, 0)
            stackLayer.transform = st
        }

        if let ballLayer = ballView.layer {
            let bScale = max(0.56, 0.62 + 0.38 * finalP)
            ballLayer.transform = makeCenteredScaleTransform(bounds: ballView.bounds, scale: bScale)
        }

        CATransaction.commit()

        if settled {
            morphDisplayLink?.invalidate()
            morphDisplayLink = nil
            isMorphing = false
            morphProgress = morphTarget

            // ONE SINGLE atomic panel trim back to tight resting bounds (pixel-identical screen position -> 0 jump!)
            let finalPanelFrame = isCollapsed ? morphCollapsedPanelFrame : morphExpandedPanelFrame
            let finalRadius = (min(finalPanelFrame.width, finalPanelFrame.height) - glassEdgeInset * 2) * 0.5
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            toolbarPanel.setFrame(finalPanelFrame, display: false)
            toolbarPanel.bypassFrameConstraint = false
            let restingGlassFrame = toolbarWrapperView.bounds.insetBy(dx: glassEdgeInset, dy: glassEdgeInset)
            toolbarGlassAnyView.frame = restingGlassFrame
            toolbarGlassAnyView.autoresizingMask = [.width, .height]
            toolbarContentHolder.frame = NSRect(origin: .zero, size: restingGlassFrame.size)
            toolbarRimView.frame = toolbarContentHolder.bounds
            if #available(macOS 26.0, *) {
                if let glass = toolbarGlassAnyView as? NSGlassEffectView {
                    glass.cornerRadius = finalRadius
                }
            } else {
                toolbarGlassAnyView.layer?.cornerRadius = finalRadius
            }
            toolbarRimView.cornerRadius = finalRadius
            toolbarRimView.updateGeometry(for: toolbarContentHolder.bounds)
            stackView.isHidden = isCollapsed
            ballView.isHidden = !isCollapsed
            stackView.alphaValue = isCollapsed ? 0.0 : 1.0
            ballView.alphaValue = isCollapsed ? 1.0 : 0.0
            stackView.layer?.transform = CATransform3DIdentity
            ballView.layer?.transform = CATransform3DIdentity
            CATransaction.commit()

            if !isCollapsed {
                updateToolSelectionPill(animated: false)
            }
            repositionToast()
            scheduleBackdropSampleDebounced(delay: 0.12, force: true)
        }
    }

    private func resizeToolbarPreservingCenter() {
        guard !isCollapsed, !isMorphing else { return }
        let oldFrame = toolbarPanel.frame
        let newSize = computedToolbarSize()
        let target: NSRect
        if isVerticalToolbar {
            let newY = round(oldFrame.midY - newSize.height * 0.5)
            target = clampedFrame(NSRect(x: oldFrame.minX, y: newY, width: newSize.width, height: newSize.height))
        } else {
            let newX = round(oldFrame.midX - newSize.width * 0.5)
            target = clampedFrame(NSRect(x: newX, y: oldFrame.minY, width: newSize.width, height: newSize.height))
        }
        toolbarPanel.setFrame(target, display: true)
        toolbarRimView.updateGeometry()
        updateToolSelectionPill(animated: false)
        repositionToast()
    }

    private func moveToolbar(dx: CGFloat, dy: CGFloat) {
        guard !isMorphing else { return }
        var frame = toolbarPanel.frame
        frame.origin.x += dx
        frame.origin.y += dy
        let clamped = clampedFrame(frame)
        toolbarPanel.setFrameOrigin(clamped.origin)
        repositionToast()
        performBackdropSample(force: false, throttle: 0.09)
    }

    // MARK: - Toast (Lazy-Initialized, Spring Entrance & Gentle Exit)

    private func ensureToastPanel() {
        guard toastPanel == nil else { return }
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 220, height: 32),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.level = toolbarPanel.level
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.alphaValue = 0

        let bg = NSView()
        bg.wantsLayer = true
        bg.layer?.backgroundColor = NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 0.88).cgColor
        bg.layer?.cornerRadius = 16
        bg.layer?.cornerCurve = .continuous
        bg.translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: 12.5, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false

        bg.addSubview(label)
        NSLayoutConstraint.activate([
            bg.heightAnchor.constraint(equalToConstant: 32),
            label.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -14),
            label.centerYAnchor.constraint(equalTo: bg.centerYAnchor)
        ])

        panel.contentView = bg
        toastPanel = panel
        toastBgView = bg
        toastLabel = label
    }

    private func repositionToast() {
        guard let panel = toastPanel, let contentView = panel.contentView else { return }
        contentView.layoutSubtreeIfNeeded()
        let size = contentView.fittingSize
        let anchorFrame = toolbarPanel.frame
        let x = round(anchorFrame.midX - size.width * 0.5)
        let y = round(anchorFrame.minY + glassEdgeInset - 8 - 32)
        panel.setFrame(clampedFrame(NSRect(x: x, y: y, width: size.width, height: 32)), display: false)
    }

    private func showToast(_ text: String, duration: TimeInterval = 2.8) {
        ensureToastPanel()
        guard let panel = toastPanel, let bg = toastBgView, let label = toastLabel else { return }
        toastHideWorkItem?.cancel()
        label.stringValue = text
        repositionToast()

        let finalFrame = panel.frame
        let startFrame = NSRect(x: finalFrame.origin.x, y: finalFrame.origin.y + 6, width: finalFrame.width, height: finalFrame.height)
        panel.setFrame(startFrame, display: false)
        panel.alphaValue = 0.0
        panel.orderFrontRegardless()

        if let bgLayer = bg.layer {
            let scaleAnim = CASpringAnimation(keyPath: "transform")
            scaleAnim.fromValue = makeCenteredScaleTransform(bounds: bg.bounds, scale: 0.93)
            scaleAnim.toValue = CATransform3DIdentity
            scaleAnim.mass = 0.8
            scaleAnim.stiffness = 380.0
            scaleAnim.damping = 24.0
            scaleAnim.duration = scaleAnim.settlingDuration
            bgLayer.add(scaleAnim, forKey: "toastPop")
        }

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            panel.animator().alphaValue = 1.0
            panel.animator().setFrame(finalFrame, display: false)
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self = self, let panel = self.toastPanel else { return }
            let exitFrame = NSRect(x: panel.frame.origin.x, y: panel.frame.origin.y + 4, width: panel.frame.width, height: panel.frame.height)
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0.0, 1.0, 1.0)
                panel.animator().alphaValue = 0.0
                panel.animator().setFrame(exitFrame, display: false)
            }, completionHandler: {
                if panel.alphaValue < 0.05 {
                    panel.orderOut(nil)
                }
            })
        }
        toastHideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    // MARK: - Selection Actions (Pure-Icon Mode Derivation & Per-Tool Independent Colors)

    private func applyDerivedMode() {
        if isWhiteboardActive {
            currentMode = .whiteboard
        } else if currentTool == .hand {
            currentMode = .passThrough
        } else {
            currentMode = .annotate
        }
        canvasView.mode = currentMode
        syncCanvasPanelLifecycle()
    }

    private func toggleWhiteboard() {
        isWhiteboardActive.toggle()
        UserDefaults.standard.set(isWhiteboardActive, forKey: PrefKey.whiteboard)
        if isWhiteboardActive && currentTool == .hand {
            currentTool = lastNonEraserTool
            UserDefaults.standard.set(currentTool.rawValue, forKey: PrefKey.tool)
            canvasView.currentTool = currentTool
            canvasView.currentColor = color(for: currentTool)
        }
        applyDerivedMode()
        syncUIStates(animated: true)
        claimPencilResponderFocusIfNeeded()
        scheduleBackdropSampleDebounced(delay: 0.1, force: true)
    }

    private func selectTool(_ tool: DrawTool) {
        currentTool = tool
        if tool.isDrawingTool {
            lastNonEraserTool = tool
            UserDefaults.standard.set(tool.rawValue, forKey: PrefKey.nonEraserTool)
        }
        UserDefaults.standard.set(tool.rawValue, forKey: PrefKey.tool)
        canvasView.currentTool = tool
        canvasView.currentColor = color(for: tool)
        applyDerivedMode()
        syncUIStates(animated: true)
        claimPencilResponderFocusIfNeeded()
    }

    private func selectColor(index: Int) {
        if !currentTool.isDrawingTool {
            currentTool = lastNonEraserTool
            UserDefaults.standard.set(currentTool.rawValue, forKey: PrefKey.tool)
            canvasView.currentTool = currentTool
            applyDerivedMode()
            claimPencilResponderFocusIfNeeded()
        }
        toolColorIndex[currentTool] = index
        switch currentTool {
        case .pen: UserDefaults.standard.set(index, forKey: PrefKey.colorPen)
        case .highlighter: UserDefaults.standard.set(index, forKey: PrefKey.colorHighlighter)
        case .arrow: UserDefaults.standard.set(index, forKey: PrefKey.colorArrow)
        case .eraser, .hand: break
        }
        canvasView.currentColor = color(for: currentTool)
        syncUIStates(animated: true)
    }

    private func syncBallViewState() {
        ballView?.currentTool = currentTool
        ballView?.inkColor = color(for: currentTool)
    }

    private func syncUIStates(animated: Bool = true) {
        for btn in toolButtons {
            btn.isSelected = (btn.tool == currentTool)
            btn.inkColor = color(for: btn.tool)
        }
        let activeColorIdx = colorIndex(for: currentTool)
        for (idx, dot) in colorButtons.enumerated() {
            dot.isSelected = (idx == activeColorIdx)
        }
        whiteboardButton?.isSelected = isWhiteboardActive
        syncBallViewState()
        updateToolSelectionPill(animated: animated && !isCollapsed && !isMorphing)
        updateScreenRecordButtonAppearance()
        screenshotButton?.needsDisplay = true
        clearOutputDirButton?.needsDisplay = true
    }

    // MARK: - Single-Panel Liquid Glass 4-Bubble Quick-Switch Menu (VSync + Spring Hover!)

    private func optimalQuickMenuAngles(center: NSPoint, visible: NSRect, radius: CGFloat, bubbleSize: CGFloat) -> [CGFloat] {
        let halfBubble = bubbleSize * 0.5
        let edgePad: CGFloat = 10.0
        let safeReach = radius + halfBubble + edgePad
        let offsets: [CGFloat] = [57.0, 19.0, -19.0, -57.0]

        let leftSpace = center.x - visible.minX
        let rightSpace = visible.maxX - center.x
        let topSpace = visible.maxY - center.y
        let bottomSpace = center.y - visible.minY

        func minClearance(for centerDeg: CGFloat) -> CGFloat {
            var worst = CGFloat.greatestFiniteMagnitude
            for off in offsets {
                let rad = (centerDeg + off) * .pi / 180.0
                let bx = center.x + radius * cos(rad)
                let by = center.y + radius * sin(rad)
                let cL = (bx - halfBubble) - visible.minX
                let cR = visible.maxX - (bx + halfBubble)
                let cB = (by - halfBubble) - visible.minY
                let cT = visible.maxY - (by + halfBubble)
                worst = min(worst, min(min(cL, cR), min(cB, cT)))
            }
            return worst
        }

        func angularDist(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
            var d = (a - b).truncatingRemainder(dividingBy: 360.0)
            if d > 180.0 { d -= 360.0 }
            if d < -180.0 { d += 360.0 }
            return abs(d)
        }

        let chosenCenterDeg: CGFloat
        if minClearance(for: 90.0) >= edgePad {
            chosenCenterDeg = 90.0
        } else {
            let pushX = max(0, safeReach - leftSpace) - max(0, safeReach - rightSpace)
            let pushY = max(0, safeReach - bottomSpace) - max(0, safeReach - topSpace)
            let idealDeg: CGFloat = (hypot(pushX, pushY) > 1.0)
                ? (atan2(pushY, pushX) * 180.0 / .pi)
                : 90.0

            var bestValidDeg: CGFloat? = nil
            var bestValidScore = CGFloat.greatestFiniteMagnitude
            var fallbackDeg: CGFloat = idealDeg
            var fallbackClearance = -CGFloat.greatestFiniteMagnitude

            for step in 0..<72 {
                let deg = CGFloat(step) * 5.0
                let clearance = minClearance(for: deg)
                if clearance > fallbackClearance {
                    fallbackClearance = clearance
                    fallbackDeg = deg
                }
                if clearance >= edgePad {
                    let score = angularDist(deg, idealDeg)
                    if score < bestValidScore {
                        bestValidScore = score
                        bestValidDeg = deg
                    }
                }
            }
            chosenCenterDeg = bestValidDeg ?? fallbackDeg
        }

        return offsets.map { chosenCenterDeg + $0 }
    }

    private func showQuickToolMenu() {
        guard isCollapsed, !isMorphing else { return }
        dismissQuickToolMenu(animated: false)

        let orderedTools: [DrawTool] = [.hand, .pen, .highlighter, .arrow, .eraser]
        let options = orderedTools.filter { $0 != currentTool }
        guard options.count == 4 else { return }

        let ballFrame = toolbarPanel.frame
        let ballCenterScreen = NSPoint(x: ballFrame.midX, y: ballFrame.midY)
        let visible = activeVisibleFrame(for: ballFrame)

        let bubbleSize: CGFloat = 38.0
        let arcRadius: CGFloat = 71.0
        let anglesDeg = optimalQuickMenuAngles(center: ballCenterScreen, visible: visible, radius: arcRadius, bubbleSize: bubbleSize)

        var targetCenters: [NSPoint] = []
        var unitDirs: [CGPoint] = []
        var minX = ballCenterScreen.x
        var maxX = ballCenterScreen.x
        var minY = ballCenterScreen.y
        var maxY = ballCenterScreen.y

        for deg in anglesDeg {
            let rad = deg * .pi / 180.0
            let ux = cos(rad)
            let uy = sin(rad)
            let tc = NSPoint(
                x: round(ballCenterScreen.x + arcRadius * ux),
                y: round(ballCenterScreen.y + arcRadius * uy)
            )
            targetCenters.append(tc)
            unitDirs.append(CGPoint(x: ux, y: uy))
            minX = min(minX, tc.x)
            maxX = max(maxX, tc.x)
            minY = min(minY, tc.y)
            maxY = max(maxY, tc.y)
        }

        // Single tight transparent panel covering ball + all 4 bubbles + spring overshoot + hover bloom + shadow
        let margin: CGFloat = bubbleSize * 0.8 + 26.0
        let panelRect = NSRect(
            x: round(minX - margin),
            y: round(minY - margin),
            width: round((maxX - minX) + margin * 2),
            height: round((maxY - minY) + margin * 2)
        )

        let panel = InteractivePanel(
            contentRect: panelRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.bypassFrameConstraint = true
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.appearance = toolbarPanel.appearance
        panel.level = NSWindow.Level(rawValue: toolbarPanel.level.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.setFrame(panelRect, display: false)
        let actualPanelRect = panel.frame

        let hostView = QuickMenuPassThroughHostView(frame: NSRect(origin: .zero, size: actualPanelRect.size))
        hostView.wantsLayer = true
        let isDark = adaptedBackdropIsDark ?? isDarkEffectiveAppearance(toolbarPanel?.contentView)

        let originLocal = CGPoint(
            x: ballCenterScreen.x - actualPanelRect.origin.x,
            y: ballCenterScreen.y - actualPanelRect.origin.y
        )

        var slots: [QuickBubbleSlot] = []
        var bubbleViews: [NSView] = []

        for (idx, tool) in options.enumerated() {
            let targetCenter = targetCenters[idx]
            let targetLocal = CGPoint(
                x: targetCenter.x - actualPanelRect.origin.x,
                y: targetCenter.y - actualPanelRect.origin.y
            )
            let initFrame = NSRect(
                x: originLocal.x - bubbleSize * 0.5,
                y: originLocal.y - bubbleSize * 0.5,
                width: bubbleSize,
                height: bubbleSize
            )
            let built = makeGlassContainer(frame: initFrame, cornerRadius: bubbleSize * 0.5)
            built.root.autoresizingMask = []
            built.root.alphaValue = 0.0
            if #available(macOS 26.0, *) {
                if let glass = built.root as? NSGlassEffectView {
                    glass.style = resolvedGlassStyle()
                    glass.tintColor = resolvedGlassTint(isDark: isDark)
                    applySoftFloatingShadow(to: glass, isDark: isDark)
                }
            } else if let vfx = built.root as? NSVisualEffectView {
                vfx.material = isDark ? .hudWindow : .popover
            }

            let glyph = QuickToolGlyphView(frame: built.holder.bounds)
            glyph.autoresizingMask = [.width, .height]
            glyph.tool = tool
            glyph.inkColor = color(for: tool)
            glyph.onTap = { [weak self] in
                self?.selectQuickMenuTool(tool)
            }
            built.holder.addSubview(glyph)
            hostView.addSubview(built.root)
            bubbleViews.append(built.root)

            slots.append(QuickBubbleSlot(
                tool: tool,
                rootView: built.root,
                rimView: built.rim,
                glyphView: glyph,
                originLocal: originLocal,
                targetLocal: targetLocal,
                unitDir: unitDirs[idx],
                targetCenterScreen: targetCenter,
                stagger: Double(idx) * 0.024
            ))
        }

        hostView.hitTargets = bubbleViews
        panel.contentView = hostView
        panel.orderFrontRegardless()

        quickMenuPanel = panel
        quickMenuHostView = hostView
        quickMenuSlots = slots
        isQuickMenuOpen = true
        isQuickMenuClosing = false
        quickMenuHoveredIndex = nil
        quickMenuStartTime = CACurrentMediaTime()
        quickMenuSpring = FluidSpring(duration: 0.36, bounce: 0.28)

        installQuickMenuOutsideMonitors()
        startQuickMenuDisplayLink()
    }

    private func installQuickMenuOutsideMonitors() {
        removeQuickMenuOutsideMonitors()
        quickMenuGlobalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            DispatchQueue.main.async {
                self?.dismissQuickToolMenu(animated: true)
            }
        }
        quickMenuLocalClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self = self, self.isQuickMenuOpen else { return event }
            let win = event.window
            if win != self.quickMenuPanel && win != self.toolbarPanel {
                self.dismissQuickToolMenu(animated: true)
            }
            return event
        }
    }

    private func removeQuickMenuOutsideMonitors() {
        if let m = quickMenuGlobalClickMonitor {
            NSEvent.removeMonitor(m)
            quickMenuGlobalClickMonitor = nil
        }
        if let m = quickMenuLocalClickMonitor {
            NSEvent.removeMonitor(m)
            quickMenuLocalClickMonitor = nil
        }
    }

    private func hitTestQuickMenuIndex(at screenPoint: NSPoint) -> Int? {
        guard isQuickMenuOpen, !isQuickMenuClosing, !quickMenuSlots.isEmpty else { return nil }
        var bestIdx: Int? = nil
        var bestDist: CGFloat = 28.0
        for (idx, slot) in quickMenuSlots.enumerated() {
            let d = hypot(screenPoint.x - slot.targetCenterScreen.x, screenPoint.y - slot.targetCenterScreen.y)
            if d <= bestDist {
                bestDist = d
                bestIdx = idx
            }
        }
        return bestIdx
    }

    private func updateQuickToolHover(at screenPoint: NSPoint) {
        let newIdx = hitTestQuickMenuIndex(at: screenPoint)
        guard newIdx != quickMenuHoveredIndex else { return }
        quickMenuHoveredIndex = newIdx
        let now = CACurrentMediaTime()
        for (idx, slot) in quickMenuSlots.enumerated() {
            let isHover = (idx == newIdx)
            slot.glyphView.isHovered = isHover
            let desired: CGFloat = isHover ? 1.0 : 0.0
            if abs(slot.hoverTarget - desired) > 0.01 {
                if !slot.hoverSettled {
                    let el = max(0.0, now - slot.hoverStartTime)
                    let cur = quickMenuHoverSpring.evaluate(elapsed: el, from: slot.hoverStart, to: slot.hoverTarget, initialVelocity: slot.hoverVelocity)
                    slot.hoverValue = cur.value
                    slot.hoverVelocity = cur.velocity
                } else {
                    slot.hoverVelocity = 0.0
                }
                slot.hoverStart = slot.hoverValue
                slot.hoverTarget = desired
                slot.hoverStartTime = now
                slot.hoverSettled = false
            }
        }
        if newIdx != nil {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        startQuickMenuDisplayLink()
    }

    private func finishQuickToolLongPress(at screenPoint: NSPoint) {
        if let idx = hitTestQuickMenuIndex(at: screenPoint), idx < quickMenuSlots.count {
            selectQuickMenuTool(quickMenuSlots[idx].tool)
        }
    }

    private func selectQuickMenuTool(_ tool: DrawTool) {
        selectTool(tool)
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        showToast("已切至\(tool.displayName)", duration: 1.2)
        dismissQuickToolMenu(animated: true)
    }

    private func dismissQuickToolMenu(animated: Bool) {
        removeQuickMenuOutsideMonitors()
        guard quickMenuPanel != nil else {
            isQuickMenuOpen = false
            isQuickMenuClosing = false
            return
        }
        if !animated {
            quickMenuDisplayLink?.invalidate()
            quickMenuDisplayLink = nil
            quickMenuPanel?.orderOut(nil)
            quickMenuPanel = nil
            quickMenuHostView = nil
            quickMenuSlots.removeAll()
            isQuickMenuOpen = false
            isQuickMenuClosing = false
            quickMenuHoveredIndex = nil
            return
        }
        guard !isQuickMenuClosing else { return }
        isQuickMenuClosing = true
        quickMenuHoveredIndex = nil
        for slot in quickMenuSlots {
            slot.glyphView.isHovered = false
        }
        quickMenuStartTime = CACurrentMediaTime()
        quickMenuSpring = FluidSpring(duration: 0.22, bounce: 0.0)
        startQuickMenuDisplayLink()
    }

    private func startQuickMenuDisplayLink() {
        guard quickMenuDisplayLink == nil, let host = quickMenuHostView else { return }
        let link = host.displayLink(target: self, selector: #selector(handleQuickMenuDisplayLink(_:)))
        link.add(to: .main, forMode: .common)
        quickMenuDisplayLink = link
        stepQuickMenuAnim(at: CACurrentMediaTime())
    }

    @objc private func handleQuickMenuDisplayLink(_ link: CADisplayLink) {
        stepQuickMenuAnim(at: link.targetTimestamp)
    }

    private func stepQuickMenuAnim(at now: CFTimeInterval) {
        guard !quickMenuSlots.isEmpty else {
            quickMenuDisplayLink?.invalidate()
            quickMenuDisplayLink = nil
            return
        }

        let totalElapsed = max(0.0, now - quickMenuStartTime)
        let bubbleSize: CGFloat = 38.0
        var allSettled = true

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        for slot in quickMenuSlots {
            let localT = isQuickMenuClosing ? totalElapsed : max(0.0, totalElapsed - slot.stagger)
            let fromVal: CGFloat = isQuickMenuClosing ? 1.0 : 0.0
            let toVal: CGFloat = isQuickMenuClosing ? 0.0 : 1.0
            let state = quickMenuSpring.evaluate(elapsed: localT, from: fromVal, to: toVal, initialVelocity: 0.0)
            let p = state.value
            let bloomSettled = (localT >= 0.05 && abs(p - toVal) < 0.002 && abs(state.velocity) < 0.02) || localT >= 0.72
            if !bloomSettled { allSettled = false }
            let finalP = bloomSettled ? toVal : p

            // Evaluate per-bubble fluid hover spring
            if !slot.hoverSettled {
                let hElapsed = max(0.0, now - slot.hoverStartTime)
                let hState = quickMenuHoverSpring.evaluate(
                    elapsed: hElapsed,
                    from: slot.hoverStart,
                    to: slot.hoverTarget,
                    initialVelocity: slot.hoverVelocity
                )
                let hSettled = (hElapsed >= 0.04 && abs(hState.value - slot.hoverTarget) < 0.002 && abs(hState.velocity) < 0.02) || hElapsed >= 0.55
                slot.hoverValue = hSettled ? slot.hoverTarget : hState.value
                slot.hoverSettled = hSettled
                if !hSettled { allSettled = false }
            }

            let hoverLift = isQuickMenuClosing ? 0.0 : (4.5 * slot.hoverValue)
            let cx = slot.originLocal.x + (slot.targetLocal.x - slot.originLocal.x) * finalP + slot.unitDir.x * hoverLift
            let cy = slot.originLocal.y + (slot.targetLocal.y - slot.originLocal.y) * finalP + slot.unitDir.y * hoverLift

            let hoverScale: CGFloat = isQuickMenuClosing ? 1.0 : (1.0 + 0.16 * slot.hoverValue)
            let currentSize = max(20.0, bubbleSize * max(0.52, (0.56 + 0.44 * finalP) * hoverScale))
            let r = currentSize * 0.5

            // Resize directly inside the single fixed quickMenuPanel (0 NSWindow.setFrame IPCs + 100% Retina-crisp rim & icon!)
            let frameRect = NSRect(
                x: cx - r,
                y: cy - r,
                width: currentSize,
                height: currentSize
            )
            slot.rootView.frame = frameRect
            slot.rootView.alphaValue = max(0.0, min(1.0, finalP * 1.6))
            if #available(macOS 26.0, *) {
                if let glass = slot.rootView as? NSGlassEffectView {
                    glass.cornerRadius = r
                    glass.contentView?.frame = NSRect(origin: .zero, size: frameRect.size)
                }
            } else {
                slot.rootView.layer?.cornerRadius = r
                slot.rootView.layer?.cornerCurve = .continuous
            }
            slot.rimView.frame = NSRect(origin: .zero, size: frameRect.size)
            slot.rimView.cornerRadius = r
            slot.rimView.updateGeometry(for: NSRect(origin: .zero, size: frameRect.size))
            slot.glyphView.frame = NSRect(origin: .zero, size: frameRect.size)
            slot.glyphView.needsDisplay = true
        }

        CATransaction.commit()

        if allSettled {
            quickMenuDisplayLink?.invalidate()
            quickMenuDisplayLink = nil
            if isQuickMenuClosing {
                quickMenuPanel?.orderOut(nil)
                quickMenuPanel = nil
                quickMenuHostView = nil
                quickMenuSlots.removeAll()
                isQuickMenuOpen = false
                isQuickMenuClosing = false
                quickMenuHoveredIndex = nil
            }
        }
    }

    // MARK: - Active Display Helpers (Supports Sidecar Multi-Display)

    private func activeScreen() -> NSScreen {
        let anchor = toolbarPanel?.frame ?? .zero
        let center = NSPoint(x: anchor.midX, y: anchor.midY)
        return NSScreen.screens.first(where: { $0.frame.contains(center) })
            ?? NSScreen.main
            ?? NSScreen.screens.first!
    }

    private func displayID(for screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map {
            CGDirectDisplayID($0.uint32Value)
        } ?? CGMainDisplayID()
    }

    private func screencaptureDisplayIndex(for screen: NSScreen) -> Int {
        if let idx = NSScreen.screens.firstIndex(of: screen) {
            return idx + 1
        }
        return 1
    }

    // MARK: - Screen + Microphone Recording

    private func updateScreenRecordButtonAppearance(resizeToolbar: Bool = true) {
        guard screenRecordButton != nil else { return }
        if isRecordingScreen {
            screenRecordButton.usesDynamicGlassInk = false
            screenRecordButton.symbolName = "stop.fill"
            screenRecordButton.symbolPointSize = isVerticalToolbar ? 11.5 : 10.5
            let mins = recordedSeconds / 60
            let secs = recordedSeconds % 60
            screenRecordButton.titleText = isVerticalToolbar
                ? ""
                : (mins > 0 ? String(format: "%d:%02d", mins, secs) : String(format: "%02ds", secs))
            screenRecordButton.horizontalPadding = isVerticalToolbar ? 0 : 8
            screenRecordButton.minWidth = isVerticalToolbar ? 30 : 54
            screenRecordButton.contentOpticalOffset = isVerticalToolbar ? .zero : NSPoint(x: 0.6, y: 0.0)
            screenRecordButton.bgColor = NSColor(hex: 0xFEE2E2, alpha: 0.92)
            screenRecordButton.textColor = NSColor(hex: 0xDC2626)
        } else {
            screenRecordButton.usesDynamicGlassInk = true
            screenRecordButton.symbolName = "record.circle"
            screenRecordButton.symbolPointSize = 13.0
            screenRecordButton.titleText = ""
            screenRecordButton.horizontalPadding = 0
            screenRecordButton.minWidth = 30
            screenRecordButton.contentOpticalOffset = .zero
            screenRecordButton.bgColor = .clear
            screenRecordButton.textColor = .labelColor
        }
        screenRecordButton.invalidateIntrinsicContentSize()
        if resizeToolbar {
            resizeToolbarPreservingCenter()
        }
    }

    // MARK: - Recording 3-Choice Liquid Glass Picker (Full Screen / Window / Region)

    private func toggleScreenRecording() {
        if isRecordingScreen {
            guard !isStoppingRecording else { return }
            stopScreenRecording()
            return
        }

        if recordPickerPanel != nil {
            dismissRecordPicker(animated: true)
            return
        }

        if !CGPreflightScreenCaptureAccess() {
            _ = CGRequestScreenCaptureAccess()
            showToast("请到系统设置 › 屏幕录制勾选权限后重试")
            return
        }

        opacityPopover?.performClose(nil)
        if #available(macOS 15.0, *) {
            showRecordPicker()
        } else {
            // macOS 14 fallback: direct full-screen recording
            requestMicAndStartRecording(target: .fullScreen(screen: activeScreen()))
        }
    }

    private func showRecordPicker() {
        dismissRecordPicker(animated: false)

        let btnW: CGFloat = 64
        let btnH: CGFloat = 30
        let itemGap: CGFloat = 2
        let innerPadX: CGFloat = 6
        let innerPadY: CGFloat = 5
        let contentW = innerPadX * 2 + btnW * 3 + itemGap * 2
        let contentH = btnH + innerPadY * 2 + 30
        let inset = glassEdgeInset
        let panelW = contentW + inset * 2
        let panelH = contentH + inset * 2
        let radius: CGFloat = 18

        let anchorRectInToolbar = screenRecordButton.convert(screenRecordButton.bounds, to: nil)
        let anchorScreen = toolbarPanel.convertToScreen(anchorRectInToolbar)
        let toolbarFrame = toolbarPanel.frame
        let visible = activeVisibleFrame(for: toolbarFrame)

        let gap: CGFloat = 4.0
        var originX: CGFloat
        var originY: CGFloat

        if isVerticalToolbar {
            let rightX = toolbarFrame.maxX - inset + gap
            let leftX = toolbarFrame.minX + inset - gap - panelW
            originX = (rightX + panelW - inset <= visible.maxX - 4) ? rightX : leftX
            originY = round(anchorScreen.midY - panelH * 0.5)
        } else {
            originX = round(anchorScreen.midX - panelW * 0.5)
            let aboveY = toolbarFrame.maxY - inset + gap
            let belowY = toolbarFrame.minY + inset - gap - panelH
            originY = (aboveY + panelH - inset <= visible.maxY - 4) ? aboveY : belowY
        }

        originX = max(visible.minX + 6 - inset, min(visible.maxX - panelW + inset - 6, originX))
        originY = max(visible.minY + 6 - inset, min(visible.maxY - panelH + inset - 6, originY))

        let panelFrame = NSRect(x: round(originX), y: round(originY), width: panelW, height: panelH)
        let panel = NSPanel(
            contentRect: panelFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 5)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        if let isDark = adaptedBackdropIsDark {
            panel.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        }

        let wrapper = NSView(frame: NSRect(origin: .zero, size: panelFrame.size))
        wrapper.wantsLayer = true
        wrapper.layer?.masksToBounds = false

        let glassRect = NSRect(x: inset, y: inset, width: contentW, height: contentH)
        let (glassView, holder, rim) = makeGlassContainer(frame: glassRect, cornerRadius: radius)
        wrapper.addSubview(glassView)

        let makeOptionButton: (String, String, ScreenRecordMode) -> PillButton = { [weak self] title, symbol, mode in
            let btn = PillButton(
                title: title,
                symbolName: symbol,
                symbolPointSize: 12.0,
                symbolWeight: .medium,
                font: .systemFont(ofSize: 12.0, weight: .medium),
                horizontalPadding: 8,
                height: btnH,
                minWidth: btnW,
                cornerRadius: 15,
                bgColor: .clear,
                textColor: .labelColor
            ) { [weak self] in
                self?.handleRecordModeSelected(mode)
            }
            btn.usesDynamicGlassInk = true
            btn.highlightsOnHover = true
            return btn
        }

        let row = NSStackView(views: [
            makeOptionButton("全屏", "rectangle.inset.filled", .fullScreen),
            makeOptionButton("窗口", "macwindow", .window),
            makeOptionButton("区域", "rectangle.dashed", .region)
        ])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = itemGap
        row.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(row)

        NSLayoutConstraint.activate([
            row.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
            row.topAnchor.constraint(equalTo: holder.topAnchor, constant: innerPadY)
        ])

        let mic = NSButton(checkboxWithTitle: "麦克风", target: self, action: #selector(menuToggleMic))
        let system = NSButton(checkboxWithTitle: "系统声音", target: self, action: #selector(menuToggleRecordSystemAudio))
        mic.state = recordMic ? .on : .off
        system.state = recordSystemAudio ? .on : .off
        mic.toolTip = AVCaptureDevice.default(for: .audio)?.localizedName
        let audioRow = NSStackView(views: [mic, system])
        audioRow.orientation = .horizontal
        audioRow.spacing = 16
        audioRow.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(audioRow)
        NSLayoutConstraint.activate([
            audioRow.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
            audioRow.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -9)
        ])

        panel.contentView = wrapper
        recordPickerPanel = panel
        recordPickerGlassView = glassView
        recordPickerRimView = rim

        panel.alphaValue = 0
        panel.orderFrontRegardless()

        if let glassLayer = glassView.layer {
            let pop = CASpringAnimation(keyPath: "transform")
            pop.fromValue = makeCenteredScaleTransform(bounds: glassView.bounds, scale: 0.90)
            pop.toValue = CATransform3DIdentity
            pop.mass = 0.75
            pop.stiffness = 420.0
            pop.damping = 26.0
            pop.duration = pop.settlingDuration
            glassLayer.add(pop, forKey: "recordPickerPop")
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            panel.animator().alphaValue = 1.0
        }

        recordPickerLocalClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self = self, let picker = self.recordPickerPanel else { return event }
            if event.window === picker { return event }
            if event.window === self.toolbarPanel {
                let ptInBtn = self.screenRecordButton.convert(event.locationInWindow, from: nil)
                if self.screenRecordButton.bounds.contains(ptInBtn) {
                    return event
                }
            }
            self.dismissRecordPicker(animated: true)
            return event
        }
        recordPickerGlobalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            DispatchQueue.main.async {
                self?.dismissRecordPicker(animated: true)
            }
        }
        recordPickerKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                self?.dismissRecordPicker(animated: true)
                return nil
            }
            return event
        }
    }

    private func dismissRecordPicker(animated: Bool) {
        if let m = recordPickerLocalClickMonitor { NSEvent.removeMonitor(m); recordPickerLocalClickMonitor = nil }
        if let m = recordPickerGlobalClickMonitor { NSEvent.removeMonitor(m); recordPickerGlobalClickMonitor = nil }
        if let m = recordPickerKeyMonitor { NSEvent.removeMonitor(m); recordPickerKeyMonitor = nil }

        guard let panel = recordPickerPanel else { return }
        recordPickerPanel = nil
        recordPickerGlassView = nil
        recordPickerRimView = nil

        if animated {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.11
                panel.animator().alphaValue = 0.0
            }, completionHandler: {
                panel.orderOut(nil)
                panel.close()
            })
        } else {
            panel.orderOut(nil)
            panel.close()
        }
    }

    private func handleRecordModeSelected(_ mode: ScreenRecordMode) {
        dismissRecordPicker(animated: false)
        switch mode {
        case .fullScreen:
            requestMicAndStartRecording(target: .fullScreen(screen: activeScreen()))
        case .window:
            windowPickerSession?.cancel()
            regionPickerSession?.cancel()
            let wasVisible = toolbarPanel.isVisible
            if wasVisible { toolbarPanel.orderOut(nil) }
            let session = WindowPickerSession(
                onSelect: { [weak self] target in
                    guard let self = self else { return }
                    self.windowPickerSession = nil
                    if wasVisible { self.toolbarPanel.orderFrontRegardless() }
                    self.requestMicAndStartRecording(target: target)
                },
                onCancel: { [weak self] in
                    guard let self = self else { return }
                    self.windowPickerSession = nil
                    if wasVisible { self.toolbarPanel.orderFrontRegardless() }
                }
            )
            windowPickerSession = session
            session.begin()
        case .region:
            windowPickerSession?.cancel()
            regionPickerSession?.cancel()
            let wasVisible = toolbarPanel.isVisible
            if wasVisible { toolbarPanel.orderOut(nil) }
            let session = RegionPickerSession(
                onSelect: { [weak self] target in
                    guard let self = self else { return }
                    self.regionPickerSession = nil
                    if wasVisible { self.toolbarPanel.orderFrontRegardless() }
                    self.requestMicAndStartRecording(target: target)
                },
                onCancel: { [weak self] in
                    guard let self = self else { return }
                    self.regionPickerSession = nil
                    if wasVisible { self.toolbarPanel.orderFrontRegardless() }
                }
            )
            regionPickerSession = session
            session.begin()
        }
    }

    private func requestMicAndStartRecording(target: ScreenRecordTarget) {
        guard recordMic else {
            startRecording(target: target, includeMic: false)
            return
        }
        let audioStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        switch audioStatus {
        case .authorized:
            startRecording(target: target, includeMic: true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted { self?.startRecording(target: target, includeMic: true) }
                    else { self?.showToast("未开始录屏，请允许麦克风权限或取消勾选麦克风") }
                }
            }
        default:
            showToast("未开始录屏，请允许麦克风权限或取消勾选麦克风")
        }
    }

    private func startRecording(target: ScreenRecordTarget, includeMic: Bool) {
        if #available(macOS 15.0, *) {
            startScreenCaptureKitRecording(target: target, includeMic: includeMic)
        } else {
            startLegacyAVCaptureRecording(includeMic: includeMic)
        }
    }

    @available(macOS 15.0, *)
    private func startScreenCaptureKitRecording(target: ScreenRecordTarget, includeMic: Bool) {
        // Align canvasPanel onto the target display and ensure it's on-screen so SCContentFilter includes live strokes
        if let screen = target.targetScreen {
            if canvasPanel.frame != screen.frame {
                canvasPanel.setFrame(screen.frame, display: false)
                canvasView.frame = NSRect(origin: .zero, size: screen.frame.size)
            }
        }
        isRecordingScreen = true
        isStoppingRecording = false
        syncCanvasPanelLifecycle()
        toolbarPanel.orderFrontRegardless()

        recordingBorderOverlay?.close()
        recordingBorderOverlay = nil
        if case .region(let rectAppKit, _) = target {
            let border = RecordingBorderOverlay(rectAppKit: rectAppKit)
            border.show()
            recordingBorderOverlay = border
        }

        let engine = ScreenRecordingEngine()
        scRecordingEngine = engine

        recordedSeconds = 0
        updateScreenRecordButtonAppearance()

        let ts = timestampString()
        let includeSystem = recordSystemAudio

        engine.startRecording(
            target: target,
            outputDir: outputDir,
            timestamp: ts,
            canvasWindowNumber: canvasPanel.windowNumber,
            includeMic: includeMic,
            includeSystemAudio: includeSystem,
            onStarted: { [weak self] in
                guard let self = self, self.isRecordingScreen else { return }
                if let active = self.scRecordingEngine as? ScreenRecordingEngine {
                    active.hud.show(probe: active.probe, anchor: self.toolbarPanel, screen: target.targetScreen, mic: includeMic, system: includeSystem,
                                    makeGlass: { [weak self] frame in
                        guard let self else { return nil }
                        let glass = self.makeGlassContainer(frame: frame, cornerRadius: frame.height / 2)
                        return (glass.root, glass.holder)
                    }) { [weak self] in
                        self?.showToast("麦克风 10 秒无信号，请检查静音和输入设备", duration: 4)
                    }
                }
                if !includeMic && !includeSystem {
                    self.showToast("已开始录屏（无声）", duration: 2.0)
                } else if !includeMic && includeSystem {
                    self.showToast("已开始录屏（仅录系统声音）", duration: 2.0)
                }
                self.recordTimer?.invalidate()
                self.recordTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                    guard let self = self, self.isRecordingScreen else { return }
                    self.recordedSeconds += 1
                    self.updateScreenRecordButtonAppearance()
                }
            },
            onFinished: { [weak self] result in
                guard let self = self else { return }
                self.recordTimer?.invalidate()
                self.recordTimer = nil
                (self.scRecordingEngine as? ScreenRecordingEngine)?.hud.stop()
                self.scRecordingEngine = nil
                self.recordingBorderOverlay?.close()
                self.recordingBorderOverlay = nil
                self.isRecordingScreen = false
                self.isStoppingRecording = false
                self.recordedSeconds = 0
                self.syncCanvasPanelLifecycle()
                self.updateScreenRecordButtonAppearance()

                switch result {
                case .success(let publishedURL):
                    self.copyAttachmentToClipboard("[录屏: \(publishedURL.path)]", toast: "录屏路径已复制到剪贴板")
                case .failure(let error):
                    self.showToast(error.localizedDescription, duration: 2.4)
                }
            }
        )
    }

    private func startLegacyAVCaptureRecording(includeMic: Bool) {
        let session = AVCaptureSession()
        session.sessionPreset = .high

        let targetDisplay = displayID(for: activeScreen())
        guard let screenInput = AVCaptureScreenInput(displayID: targetDisplay) else {
            showToast("无法初始化当前屏幕录制")
            return
        }
        screenInput.capturesCursor = true
        screenInput.capturesMouseClicks = false
        screenInput.minFrameDuration = CMTime(value: 1, timescale: 30)

        guard session.canAddInput(screenInput) else {
            showToast("无法添加屏幕录制输入源")
            return
        }
        session.addInput(screenInput)

        var micAttached = false
        if includeMic, let audioDev = AVCaptureDevice.default(for: .audio) {
            if let audioInput = try? AVCaptureDeviceInput(device: audioDev), session.canAddInput(audioInput) {
                session.addInput(audioInput)
                micAttached = true
            }
        }

        let output = AVCaptureMovieFileOutput()
        guard session.canAddOutput(output) else {
            showToast("无法初始化视频输出")
            return
        }
        session.addOutput(output)

        try? FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        let ts = timestampString()
        let finalURL = outputDir.appendingPathComponent("screen-\(ts).mov")
        let stagingURL = outputDir.appendingPathComponent(".recording-screen-\(ts).mov")
        try? FileManager.default.removeItem(at: stagingURL)
        try? FileManager.default.removeItem(at: finalURL)
        pendingRecordingFinalURL = finalURL

        session.startRunning()
        output.startRecording(to: stagingURL, recordingDelegate: self)

        captureSession = session
        movieFileOutput = output
        recordedSeconds = 0
        isRecordingScreen = true
        isStoppingRecording = false
        updateScreenRecordButtonAppearance()

        if !micAttached {
            showToast("已开始录屏（未开麦克风权限，无声）", duration: 2.0)
        }

        recordTimer?.invalidate()
        recordTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self = self, self.isRecordingScreen else { return }
            self.recordedSeconds += 1
            self.updateScreenRecordButtonAppearance()
        }
    }

    private func stopScreenRecording() {
        isStoppingRecording = true
        recordTimer?.invalidate()
        recordTimer = nil
        if #available(macOS 15.0, *), let engine = scRecordingEngine as? ScreenRecordingEngine {
            engine.stopRecording()
        } else {
            movieFileOutput?.stopRecording()
        }
    }

    func fileOutput(
        _ output: AVCaptureFileOutput,
        didFinishRecordingTo outputFileURL: URL,
        from connections: [AVCaptureConnection],
        error: Error?
    ) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.captureSession?.stopRunning()
            self.captureSession = nil
            self.movieFileOutput = nil
            self.isRecordingScreen = false
            self.isStoppingRecording = false
            self.recordedSeconds = 0
            self.updateScreenRecordButtonAppearance()

            let finalURL = self.pendingRecordingFinalURL
            self.pendingRecordingFinalURL = nil

            let fm = FileManager.default
            let fileExists = fm.fileExists(atPath: outputFileURL.path)
            let fileSize = (try? fm.attributesOfItem(atPath: outputFileURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            let recordingSucceeded: Bool = {
                guard fileExists && fileSize > 0 else { return false }
                guard let nsErr = error as NSError? else { return true }
                return (nsErr.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool) == true
            }()

            if recordingSucceeded {
                var publishedURL = outputFileURL
                if let destURL = finalURL, destURL != outputFileURL {
                    try? fm.removeItem(at: destURL)
                    do {
                        try fm.moveItem(at: outputFileURL, to: destURL)
                        publishedURL = destURL
                    } catch {
                        // Keep outputFileURL if atomic rename fails
                    }
                }
                self.copyAttachmentToClipboard("[录屏: \(publishedURL.path)]", toast: "录屏路径已复制到剪贴板")
            } else {
                try? fm.removeItem(at: outputFileURL)
                self.showToast("录屏未生成有效文件，请检查屏幕录制权限")
            }
        }
    }

    // MARK: - Screenshot Attachment Tag (Direct Clipboard Copy)

    private func captureAndCopyScreenshot() {
        let ts = timestampString()
        let pngURL = outputDir.appendingPathComponent("note-\(ts).png")

        if currentMode == .whiteboard {
            _ = canvasView.exportPNG(to: pngURL, forcePaperFallback: false)
            copyAttachmentToClipboard("[白板附图: \(pngURL.path)]", toast: "截图路径已复制到剪贴板")
            return
        }

        let displayIdx = screencaptureDisplayIndex(for: activeScreen())
        let toolbarWasVisible = toolbarPanel.isVisible
        toolbarPanel.alphaValue = 0
        toastPanel?.alphaValue = 0

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            guard let self = self else { return }
            let hasAccess = CGPreflightScreenCaptureAccess()
            var captured = false

            if hasAccess {
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                task.arguments = ["-x", "-D", "\(displayIdx)", pngURL.path]
                try? task.run()
                task.waitUntilExit()
                if FileManager.default.fileExists(atPath: pngURL.path),
                   let attrs = try? FileManager.default.attributesOfItem(atPath: pngURL.path),
                   let fileSize = attrs[.size] as? NSNumber,
                   fileSize.intValue > 0 {
                    captured = true
                }
            } else {
                _ = CGRequestScreenCaptureAccess()
            }

            if !captured {
                _ = self.canvasView.exportPNG(to: pngURL, forcePaperFallback: true)
            }

            if toolbarWasVisible { self.toolbarPanel.alphaValue = 1 }

            let toast = hasAccess ? "截图路径已复制到剪贴板" : "截图路径已复制到剪贴板（开录屏权限可连底图截）"
            self.copyAttachmentToClipboard("[白板附图: \(pngURL.path)]", toast: toast)
        }
    }

    // MARK: - Clear Output Directory (Safe Move to Trash)

    private func isSafeToClearDirectory(_ dirURL: URL) -> Bool {
        let stdPath = dirURL.standardizedFileURL.path
        let homePath = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        let forbidden: Set<String> = [
            "/",
            "/Users",
            homePath,
            (homePath as NSString).appendingPathComponent("Desktop"),
            (homePath as NSString).appendingPathComponent("Documents"),
            (homePath as NSString).appendingPathComponent("Downloads"),
            (homePath as NSString).appendingPathComponent("Pictures"),
            (homePath as NSString).appendingPathComponent("Movies")
        ]
        return !stdPath.isEmpty && !forbidden.contains(stdPath)
    }

    private static func itemByteSize(at url: URL) -> Int64 {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey, .totalFileSizeKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return 0 }
        if values.isDirectory != true {
            return Int64(values.totalFileSize ?? values.fileSize ?? 0)
        }
        var total: Int64 = 0
        if let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .totalFileSizeKey]) {
            for case let childURL as URL in enumerator {
                if let childVals = try? childURL.resourceValues(forKeys: keys), childVals.isDirectory != true {
                    total += Int64(childVals.totalFileSize ?? childVals.fileSize ?? 0)
                }
            }
        }
        return total
    }

    private func clearOutputDirectory() {
        if isRecordingScreen || isStoppingRecording {
            showToast("正在录屏，请先停止后再清空", duration: 2.0)
            return
        }
        guard !isClearingOutputDir else { return }

        let targetDir = outputDir.standardizedFileURL
        guard isSafeToClearDirectory(targetDir) else {
            showToast("目标目录受保护，已取消清空", duration: 2.2)
            return
        }

        isClearingOutputDir = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let fm = FileManager.default
            if !fm.fileExists(atPath: targetDir.path) {
                try? fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
                DispatchQueue.main.async {
                    self?.isClearingOutputDir = false
                    self?.showToast("截屏和录屏文件夹已经是空的", duration: 1.8)
                }
                return
            }

            // Remove any leftover hidden staging files from interrupted recordings
            if let allEntries = try? fm.contentsOfDirectory(at: targetDir, includingPropertiesForKeys: nil, options: []) {
                for entry in allEntries where entry.lastPathComponent.hasPrefix(".recording-screen-") {
                    try? fm.removeItem(at: entry)
                }
            }

            let items: [URL]
            do {
                items = try fm.contentsOfDirectory(
                    at: targetDir,
                    includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .totalFileSizeKey],
                    options: [.skipsHiddenFiles]
                )
            } catch {
                DispatchQueue.main.async {
                    self?.isClearingOutputDir = false
                    self?.showToast("无法读取截屏和录屏文件夹", duration: 2.2)
                }
                return
            }

            guard !items.isEmpty else {
                DispatchQueue.main.async {
                    self?.isClearingOutputDir = false
                    self?.showToast("截屏和录屏文件夹已经是空的", duration: 1.8)
                }
                return
            }

            var trashedCount = 0
            var failedCount = 0
            var freedBytes: Int64 = 0

            for itemURL in items {
                let bytes = VellumController.itemByteSize(at: itemURL)
                do {
                    try fm.trashItem(at: itemURL, resultingItemURL: nil)
                    trashedCount += 1
                    freedBytes += bytes
                } catch {
                    failedCount += 1
                }
            }

            let formattedSize = ByteCountFormatter.string(fromByteCount: freedBytes, countStyle: .file)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isClearingOutputDir = false
                if trashedCount > 0 {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                    if failedCount > 0 {
                        self.showToast("已移入废纸篓 \(trashedCount) 项（\(formattedSize)），\(failedCount) 项失败", duration: 2.8)
                    } else if freedBytes > 0 {
                        self.showToast("已移入废纸篓：\(trashedCount) 项（释放 \(formattedSize)）", duration: 2.6)
                    } else {
                        self.showToast("已移入废纸篓：\(trashedCount) 项", duration: 2.2)
                    }
                } else {
                    self.showToast("清理失败，请检查文件夹权限", duration: 2.4)
                }
            }
        }
    }

    private func copyAttachmentToClipboard(_ message: String, toast: String = "已复制到剪贴板") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(message, forType: .string)
        showToast(toast)
    }

    private func timestampString() -> String {
        VellumController.timestampFormatter.string(from: Date())
    }
}

// MARK: - App Entrypoint

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: VellumController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        let baseDir = Bundle.main.bundleURL.deletingLastPathComponent()

        controller = VellumController(baseDir: baseDir)
        controller.setup()
        controller.showAll()

        if let idx = args.firstIndex(of: "--preview-live-both"), idx + 1 < args.count {
            let outDir = args[idx + 1]
            let includeQuick = args.contains("--with-quick")
            controller.runLiveCaptureVerification(outDir: outDir, includeQuickMenu: includeQuick)
        }
    }
}

let app = VellumApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()

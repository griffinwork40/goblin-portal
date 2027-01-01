//
//  check-tab-marks-render-harness.swift
//  Draws the REAL DocumentTabStrip and compares its marks as shapes, with colour AND overall
//  brightness removed. See check-tab-marks-render.sh. Optional argument: a directory to write
//  contact-sheet PNGs to.
//
//  The strip's own `draw(_:)` is called into an sRGB bitmap, so no window is needed and the
//  numbers are the bytes drawn.
//

import AppKit
@testable import GoblinPortal

_ = NSApplication.shared
NSApp.setActivationPolicy(.accessory)
var bad = 0, checks = 0
func expect(_ ok: Bool, _ name: String, _ detail: String) {
    checks += 1
    if !ok { bad += 1; print("FAIL \(name) \(detail)") }
}

@MainActor struct Raster {
    let bitmap: CGContext, scale: Int, width: Int, height: Int
    init(points: NSSize, scale: Int, draw: () -> Void) {
        self.scale = scale
        width = Int(points.width) * scale
        height = Int(points.height) * scale
        guard let c = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            print("error: no bitmap context"); exit(2)
        }
        bitmap = c
        c.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        draw()
        NSGraphicsContext.restoreGraphicsState()
    }
    /// Pixel from the bottom-left, like the view's own coordinates.
    func rgb(_ x: Int, _ y: Int) -> RGB {
        let p = bitmap.data!.assumingMemoryBound(to: UInt8.self) + ((height - 1 - y) * width + x) * 4
        return RGB(r: Double(p[0]) / 255, g: Double(p[1]) / 255, b: Double(p[2]) / 255)
    }
    /// Greyscale distance from `ground` over a rect, then cut at half the strongest pixel. What
    /// is left is outline only: two dots of different colour or strength become identical.
    func mask(_ r: NSRect, ground: RGB) -> [Bool] {
        let base = WCAG.luminance(ground)
        var grey: [Double] = []
        for y in Int(r.minY * CGFloat(scale))..<Int(r.maxY * CGFloat(scale)) {
            for x in Int(r.minX * CGFloat(scale))..<Int(r.maxX * CGFloat(scale)) {
                grey.append(abs(WCAG.luminance(rgb(x, y)) - base))
            }
        }
        let peak = grey.max() ?? 0
        return grey.map { peak > 0.001 && $0 > peak / 2 }
    }
    func peakContrast(_ r: NSRect, ground: RGB) -> Double {
        var best = 1.0
        for y in Int(r.minY * CGFloat(scale))..<Int(r.maxY * CGFloat(scale)) {
            for x in Int(r.minX * CGFloat(scale))..<Int(r.maxX * CGFloat(scale)) {
                best = max(best, WCAG.ratio(rgb(x, y), ground))
            }
        }
        return best
    }
}

/// Share of the two shapes' combined pixels that only one of them has.
func difference(_ a: [Bool], _ b: [Bool]) -> Double {
    let pairs = zip(a, b), union = pairs.filter { $0 || $1 }.count
    return union == 0 ? 0 : Double(pairs.filter { $0 != $1 }.count) / Double(union)
}

MainActor.assumeIsolated {
    typealias Item = DocumentTabStrip.Item
    let states: [(String, DocumentStatus, Bool)] = [
        ("idle", .idle, false), ("running", .running, false), ("finished", .succeeded, false),
        ("failed", .failed, false), ("attention", .attention, false), ("unsaved", .idle, true),
    ]
    @MainActor func item(_ s: (String, DocumentStatus, Bool), progress: ProgressAggregation = .hidden) -> Item {
        Item(title: s.0, symbolName: "terminal", isEdited: s.2, status: s.1, progress: progress)
    }
    @MainActor func strip(_ items: [Item], active: Int, theme: Theme, width: CGFloat) -> DocumentTabStrip {
        var config = AppConfig.defaults()
        config.theme = theme
        let s = DocumentTabStrip(frame: NSRect(x: 0, y: 0, width: width, height: DocumentTabStrip.height))
        s.appearance = config.appearance
        s.apply(background: config.effectiveBackground, foreground: config.effectiveForeground,
                accent: config.effectiveAccent)
        s.reload(items: items, activeIndex: active)
        return s
    }
    @MainActor func paint(_ s: DocumentTabStrip) { s.effectiveAppearance.performAsCurrentDrawingAppearance { s.draw(s.bounds) } }

    let themes: [(String, Theme)] = [
        ("umber", .umber), ("default", AppConfig.defaults().theme ?? .umber), ("afk-light", .afkLight)]
    var closest = (1.0, ""), faintest = (99.0, "")

    for (name, theme) in themes {
        for scale in [1, 2] {
            for active in [true, false] {
                let label = "\(name)@\(scale)x \(active ? "active" : "inactive")"
                // The tab under test is always item 0, so every mark lands on the same pixels.
                @MainActor func render(_ i: Item) -> (Raster, DocumentTabStrip) {
                    let s = strip([i, item(states[0])], active: active ? 0 : 1, theme: theme, width: 270)
                    return (Raster(points: s.bounds.size, scale: scale) { paint(s) }, s)
                }
                let (blank, probe) = render(item(("x", .idle, false)))
                let tab = probe.tabRect(0, probe.layout)!, box = probe.closeRect(tab)
                let ground = blank.rgb(Int(tab.midX) * scale, 25 * scale)

                // Marks. The idle active tab contributes the × so nothing may be taken for it.
                var shapes: [(String, [Bool])] = active ? [("close", blank.mask(box, ground: ground))] : []
                for s in states.dropFirst() {
                    let (r, _) = render(item(("x", s.1, s.2)))
                    shapes.append((s.0, r.mask(box, ground: ground)))
                    let ratio = r.peakContrast(box, ground: ground)
                    if ratio < faintest.0 { faintest = (ratio, "\(s.0) \(label)") }
                    expect(ratio >= 3, "C-contrast", "\(s.0) \(label): \(ratio):1")
                    var strays = 0
                    for y in 0..<r.height {
                        for x in 0..<r.width where r.rgb(x, y).hex != blank.rgb(x, y).hex {
                            let p = NSPoint(x: (Double(x) + 0.5) / Double(scale), y: (Double(y) + 0.5) / Double(scale))
                            if !box.contains(p) { strays += 1 }
                        }
                    }
                    expect(strays == 0, "G-inside-box", "\(s.0) \(label): \(strays) pixels outside the close box")
                }
                for i in shapes.indices {
                    for j in shapes.indices where j > i {
                        let d = difference(shapes[i].1, shapes[j].1)
                        let pair = "\(shapes[i].0)/\(shapes[j].0)"
                        if d < closest.0 { closest = (d, "\(pair) \(label)") }
                        expect(d >= 0.3, pair == "attention/unsaved" ? "U-unsaved" : "S-shape",
                               "\(pair) \(label): only \(d) differs")
                    }
                }

                // Progress: count on/off changes along the bar's upper point. The lower point is
                // shared with the strip's hairline.
                @MainActor func edges(_ p: ProgressAggregation) -> Int {
                    let (r, _) = render(item(("x", .idle, false), progress: p))
                    let bar = NSRect(x: tab.minX + 12, y: 1, width: tab.width - 24, height: 1)
                    expect(r.peakContrast(bar, ground: ground) >= 3, "C-contrast", "bar \(p) \(label)")
                    let row = Array(r.mask(bar, ground: ground).prefix(Int(bar.width) * scale))
                    return zip(row, row.dropFirst()).filter { $0 != $1 }.count
                }
                let solid = edges(.indeterminate), error = edges(.error), paused = edges(.paused(100))
                expect(solid == 0 && error >= 4 && paused >= 2 * error, "P-progress",
                       "\(label): edges solid \(solid), error \(error), paused \(paused)")
            }

            if CommandLine.arguments.count > 1 {
                // One row per active tab, then the progress states.
                let bars: [(String, ProgressAggregation)] = [
                    ("none", .hidden), ("60%", .determinate(60)), ("unknown", .indeterminate),
                    ("error", .error), ("paused", .paused(60)), ("100%", .determinate(100))]
                var rows = states.indices.map { strip(states.map { item($0) }, active: $0, theme: theme, width: 690) }
                for active in [0, 3] {
                    rows.append(strip(bars.map { item(($0.0, .idle, false), progress: $0.1) },
                                      active: active, theme: theme, width: 690))
                }
                let step = DocumentTabStrip.height + 4
                let sheet = Raster(points: NSSize(width: 690, height: step * CGFloat(rows.count)), scale: scale) {
                    for (i, row) in rows.enumerated() {
                        let move = NSAffineTransform()
                        move.translateX(by: 0, yBy: step * CGFloat(rows.count - 1 - i))
                        NSGraphicsContext.saveGraphicsState()
                        move.concat()
                        paint(row)
                        NSGraphicsContext.restoreGraphicsState()
                    }
                }
                let url = URL(fileURLWithPath: CommandLine.arguments[1])
                    .appendingPathComponent("status-\(name)-\(scale)x.png")
                let png = sheet.bitmap.makeImage().flatMap {
                    NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
                if (try? png?.write(to: url)) == nil { print("error: could not write \(url.path)"); exit(2) }
            }
        }
    }
    print(String(format: "  closest shapes: %.2f of pixels differ (%@)", closest.0, closest.1))
    print(String(format: "  faintest mark: %.2f:1 (%@)", faintest.0, faintest.1))
    print(bad == 0 ? "ALL-OK \(checks) checks" : "\(bad) of \(checks) checks failed")
    exit(bad == 0 ? 0 : 1)
}

#!/usr/bin/env swift
// Renders the TMacs app icon (a tmux-style split workspace with a tab strip and a prompt) into an asset catalog.
// Usage: swift scripts/make-icon.swift App/TMacs/Assets.xcassets/AppIcon.appiconset
import AppKit

func rounded(_ r: CGRect, _ radius: CGFloat) -> NSBezierPath { NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius) }
func color(_ r: Int, _ g: Int, _ b: Int, _ a: CGFloat = 1) -> NSColor { NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: a) }

func render(size px: Int) -> Data {
    let s = CGFloat(px) / 1024
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: s, y: s)

    // Icon body: macOS grid is 824pt squircle centred in 1024.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = rounded(body, 185)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    color(20, 22, 34).setFill(); shape.fill()
    ctx.restoreGState()
    ctx.saveGState()
    shape.addClip()
    NSGradient(colors: [color(46, 52, 88), color(18, 20, 33)])!.draw(in: body, angle: -65)

    // Tab strip.
    let tabY: CGFloat = 790
    let strip = CGRect(x: 100, y: tabY - 30, width: 824, height: 164)
    color(10, 11, 20, 0.55).setFill(); NSBezierPath(rect: strip).fill()
    let tabs: [(CGFloat, CGFloat, Bool)] = [(160, 190, true), (370, 150, false), (540, 150, false)]
    for (x, w, active) in tabs {
        let r = CGRect(x: x, y: tabY, width: w, height: 84)
        (active ? color(255, 255, 255, 0.20) : color(255, 255, 255, 0.08)).setFill()
        rounded(r, 26).fill()
        let dot = CGRect(x: x + 26, y: tabY + 32, width: 20, height: 20)
        (active ? color(94, 234, 212) : color(255, 255, 255, 0.35)).setFill()
        NSBezierPath(ovalIn: dot).fill()
        (active ? color(255, 255, 255, 0.85) : color(255, 255, 255, 0.35)).setFill()
        rounded(CGRect(x: x + 62, y: tabY + 36, width: w - 100, height: 12), 6).fill()
    }

    // Panes: one large on the left, two stacked on the right.
    let top: CGFloat = 740, bottom: CGFloat = 160, left: CGFloat = 160, right: CGFloat = 864, gap: CGFloat = 28
    let midX: CGFloat = 520
    let midY = (top + bottom) / 2
    let main = CGRect(x: left, y: bottom, width: midX - left - gap / 2, height: top - bottom)
    let tr = CGRect(x: midX + gap / 2, y: midY + gap / 2, width: right - midX - gap / 2, height: top - midY - gap / 2)
    let br = CGRect(x: midX + gap / 2, y: bottom, width: right - midX - gap / 2, height: midY - bottom - gap / 2)
    for (i, r) in [main, tr, br].enumerated() {
        let p = rounded(r, 34)
        color(9, 10, 18, 0.88).setFill(); p.fill()
        p.lineWidth = i == 0 ? 7 : 3
        (i == 0 ? color(94, 234, 212) : color(255, 255, 255, 0.16)).setStroke(); p.stroke()
    }

    // Prompt in the main pane: ">" chevron, cursor block.
    let chev = NSBezierPath()
    chev.move(to: CGPoint(x: 215, y: 650)); chev.line(to: CGPoint(x: 290, y: 590)); chev.line(to: CGPoint(x: 215, y: 530))
    chev.lineWidth = 34; chev.lineCapStyle = .round; chev.lineJoinStyle = .round
    color(94, 234, 212).setStroke(); chev.stroke()
    color(255, 255, 255, 0.92).setFill()
    rounded(CGRect(x: 330, y: 532, width: 70, height: 118), 10).fill()
    // Text lines in the main pane and the side panes.
    color(255, 255, 255, 0.22).setFill()
    for (i, w) in [250.0, 190.0, 240.0].enumerated() { rounded(CGRect(x: 215, y: 440 - CGFloat(i) * 62, width: w, height: 22), 11).fill() }
    color(251, 191, 36, 0.8).setFill()
    for (i, w) in [220.0, 150.0, 190.0].enumerated() { rounded(CGRect(x: 565, y: 640 - CGFloat(i) * 56, width: w, height: 20), 10).fill() }
    color(165, 180, 252, 0.75).setFill()
    for (i, w) in [200.0, 240.0, 140.0].enumerated() { rounded(CGRect(x: 565, y: 355 - CGFloat(i) * 56, width: w, height: 20), 10).fill() }

    // Soft top highlight.
    NSGradient(colors: [NSColor.white.withAlphaComponent(0.10), NSColor.white.withAlphaComponent(0)])!
        .draw(in: CGRect(x: 100, y: 520, width: 824, height: 404), angle: -90)
    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let dir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.appiconset")
try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
var images: [[String: String]] = []
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(base)x\(base)\(scale == 2 ? "@2x" : "").png"
        try! render(size: base * scale).write(to: dir.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(base)x\(base)", "scale": "\(scale)x", "filename": name])
    }
}
let json = try! JSONSerialization.data(withJSONObject: ["images": images, "info": ["version": 1, "author": "xcode"]], options: [.prettyPrinted, .sortedKeys])
try! json.write(to: dir.appendingPathComponent("Contents.json"))
print("wrote \(images.count) icons to \(dir.path)")

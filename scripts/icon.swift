// 生成应用图标：青绿底上两张错开的折角纸签。用法：swift icon.swift 输出.iconset
import AppKit

let out = URL(filePath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func slip(_ rect: NSRect, _ angle: CGFloat, _ paper: NSColor, _ spine: NSColor) {
    NSGraphicsContext.saveGraphicsState()
    let t = NSAffineTransform()
    t.translateX(by: rect.midX, yBy: rect.midY); t.rotate(byDegrees: angle); t.translateX(by: -rect.midX, yBy: -rect.midY)
    t.concat()
    let fold: CGFloat = 110
    let p = NSBezierPath()
    p.move(to: NSPoint(x: rect.minX, y: rect.minY)); p.line(to: NSPoint(x: rect.maxX, y: rect.minY))
    p.line(to: NSPoint(x: rect.maxX, y: rect.maxY - fold)); p.line(to: NSPoint(x: rect.maxX - fold, y: rect.maxY))
    p.line(to: NSPoint(x: rect.minX, y: rect.maxY)); p.close()
    paper.setFill(); p.fill()
    spine.setFill(); NSRect(x: rect.minX, y: rect.minY, width: 46, height: rect.height).fill()
    let f = NSBezierPath()
    f.move(to: NSPoint(x: rect.maxX - fold, y: rect.maxY)); f.line(to: NSPoint(x: rect.maxX, y: rect.maxY - fold))
    f.line(to: NSPoint(x: rect.maxX - fold, y: rect.maxY - fold)); f.close(); spine.withAlphaComponent(0.55).setFill(); f.fill()
    NSGraphicsContext.restoreGraphicsState()
}

for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let pixels = points * scale
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let zoom = NSAffineTransform(); zoom.scale(by: CGFloat(pixels) / 1024); zoom.concat()
    let base = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGradient(starting: NSColor(red: 0.03, green: 0.36, blue: 0.38, alpha: 1), ending: NSColor(red: 0.10, green: 0.62, blue: 0.56, alpha: 1))!.draw(in: base, angle: 90)
    slip(NSRect(x: 290, y: 310, width: 370, height: 450), 9, NSColor(red: 0.80, green: 0.91, blue: 0.87, alpha: 1), NSColor(red: 0.85, green: 0.64, blue: 0.20, alpha: 1))
    slip(NSRect(x: 380, y: 250, width: 370, height: 450), -5, NSColor(red: 0.99, green: 0.98, blue: 0.94, alpha: 1), NSColor(red: 0.86, green: 0.42, blue: 0.28, alpha: 1))
    NSGraphicsContext.current?.flushGraphics()
    let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
    try rep.representation(using: .png, properties: [:])!.write(to: out.appending(path: name))
}

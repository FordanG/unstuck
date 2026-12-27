// Draws the app icon: swift tools/icon.swift out.png
import AppKit
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
func rgb(_ r: Double, _ g: Double, _ b: Double) -> NSColor { NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: 1) }
let body = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
NSGradient(starting: rgb(24, 52, 60), ending: rgb(38, 78, 86))!.draw(in: body, angle: 90)
for (x, y, c) in [(232.0, 640.0, rgb(214, 228, 228)), (392.0, 457.0, rgb(255, 170, 51)), (232.0, 274.0, rgb(214, 228, 228))] {
    c.setFill(); NSBezierPath(roundedRect: NSRect(x: x, y: y, width: 400, height: 110), xRadius: 55, yRadius: 55).fill()
}
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))

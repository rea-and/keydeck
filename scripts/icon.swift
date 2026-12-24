// Draws the app icon. Run: swift scripts/icon.swift App/Assets.xcassets/AppIcon.appiconset
import AppKit

func draw(_ pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let context = NSGraphicsContext.current!.cgContext
    context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)

    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGradient(starting: NSColor(red: 0.16, green: 0.20, blue: 0.42, alpha: 1),
               ending: NSColor(red: 0.10, green: 0.52, blue: 0.86, alpha: 1))!.draw(in: tile, angle: 60)

    func screen(_ rect: NSRect, _ color: NSColor) {
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 34, yRadius: 34).fill()
    }
    screen(NSRect(x: 196, y: 400, width: 372, height: 270), NSColor(white: 1, alpha: 0.95))
    screen(NSRect(x: 596, y: 400, width: 232, height: 190), NSColor(white: 1, alpha: 0.42))

    // The pointer, crossing from one screen to the other.
    let pointer = NSBezierPath()
    let points: [(CGFloat, CGFloat)] = [(0, 0), (0, -262), (62, -205), (104, -300), (156, -277), (115, -184), (198, -184)]
    for (index, point) in points.enumerated() {
        let position = NSPoint(x: 512 + point.0, y: 560 + point.1)
        index == 0 ? pointer.move(to: position) : pointer.line(to: position)
    }
    pointer.close()
    pointer.lineJoinStyle = .round
    NSColor(red: 0.07, green: 0.11, blue: 0.25, alpha: 1).setFill()
    NSColor.white.setStroke()
    pointer.lineWidth = 34
    pointer.stroke()
    pointer.fill()
    return rep.representation(using: .png, properties: [:])!
}

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
var images: [[String: String]] = []
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(size)@\(scale)x.png"
        try draw(size * scale).write(to: folder.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(size)x\(size)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: folder.appendingPathComponent("Contents.json"))

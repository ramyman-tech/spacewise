// Writes the app icon as an Icon Composer file (macOS 26+ picks light or dark itself):
//   swift make-icon.swift <out/AppIcon.icon>
// A cloud holding a landscape (photos) and an orange play badge (videos), on a white
// tile in light mode and a deep navy tile in dark mode. The layers are full-bleed
// 1024 px artwork; the system adds the rounded shape, glass and shadows.
import AppKit

let out = CommandLine.arguments[1]
try FileManager.default.createDirectory(atPath: "\(out)/Assets", withIntermediateDirectories: true)

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

/// One transparent 1024 px layer.
func layer(_ name: String, _ paint: (_ u: CGFloat, _ p: (CGFloat, CGFloat) -> NSPoint, _ circle: (CGFloat, CGFloat, CGFloat) -> NSRect) -> Void) throws {
    let px = 1024
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let u = CGFloat(px)
    paint(u, { NSPoint(x: $0 * u, y: $1 * u) }, { x, y, r in NSRect(x: (x - r) * u, y: (y - r) * u, width: 2 * r * u, height: 2 * r * u) })
    NSGraphicsContext.restoreGraphicsState()
    try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/Assets/\(name).png"))
}

// The cloud, with the sun and two ridges inside it.
try layer("cloud") { u, p, circle in
    let cloud = NSBezierPath()
    cloud.append(NSBezierPath(roundedRect: NSRect(x: 0.13 * u, y: 0.30 * u, width: 0.74 * u, height: 0.24 * u), xRadius: 0.12 * u, yRadius: 0.12 * u))
    cloud.appendOval(in: circle(0.34, 0.53, 0.155))
    cloud.appendOval(in: circle(0.55, 0.585, 0.205))
    cloud.appendOval(in: circle(0.735, 0.505, 0.13))
    cloud.addClip()
    NSGradient(colors: [rgb(90, 200, 250), rgb(10, 122, 255), rgb(88, 86, 214)], atLocations: [0, 0.55, 1], colorSpace: .sRGB)!
        .draw(in: NSRect(x: 0.1 * u, y: 0.28 * u, width: 0.8 * u, height: 0.52 * u), angle: -60)
    rgb(255, 214, 10).setFill()
    NSBezierPath(ovalIn: circle(0.63, 0.63, 0.06)).fill()
    let far = NSBezierPath()
    far.move(to: p(0.10, 0.28)); far.line(to: p(0.30, 0.47)); far.line(to: p(0.42, 0.38))
    far.line(to: p(0.60, 0.53)); far.line(to: p(0.90, 0.28)); far.close()
    NSColor.white.withAlphaComponent(0.38).setFill(); far.fill()
    let near = NSBezierPath()
    near.move(to: p(0.10, 0.28)); near.line(to: p(0.22, 0.36)); near.line(to: p(0.40, 0.44))
    near.line(to: p(0.56, 0.36)); near.line(to: p(0.66, 0.40)); near.line(to: p(0.90, 0.28)); near.close()
    NSColor.white.withAlphaComponent(0.92).setFill(); near.fill()
}

// The play badge, with a white ring so it stands off the cloud.
do {
    try layer("badge") { u, p, circle in
        let badge = circle(0.745, 0.305, 0.135)
        NSColor.white.setFill()
        NSBezierPath(ovalIn: badge.insetBy(dx: -0.022 * u, dy: -0.022 * u)).fill()
        NSGradient(colors: [rgb(255, 179, 64), rgb(255, 120, 0)])!.draw(in: NSBezierPath(ovalIn: badge), angle: -90)
        let c = NSPoint(x: badge.midX, y: badge.midY), r = badge.width * 0.26
        let tri = NSBezierPath()
        tri.move(to: NSPoint(x: c.x - r * 0.62, y: c.y + r * 0.95))
        tri.line(to: NSPoint(x: c.x + r * 1.1, y: c.y))
        tri.line(to: NSPoint(x: c.x - r * 0.62, y: c.y - r * 0.95))
        tri.close()
        tri.lineJoinStyle = .round
        tri.lineWidth = r * 0.25
        NSColor.white.setFill(); NSColor.white.setStroke()
        tri.fill(); tri.stroke()
    }
}

let icon: [String: Any] = [
    "fill-specializations": [
        ["value": ["linear-gradient": ["srgb:1.00000,1.00000,1.00000,1.00000", "srgb:0.89412,0.91373,0.94902,1.00000"],
                   "orientation": ["start": ["x": 0.5, "y": 0], "stop": ["x": 0.5, "y": 1]]]],
        ["appearance": "dark",
         "value": ["linear-gradient": ["srgb:0.17255,0.19608,0.27451,1.00000", "srgb:0.06275,0.07451,0.11765,1.00000"],
                   "orientation": ["start": ["x": 0.5, "y": 0], "stop": ["x": 0.5, "y": 1]]]],
    ],
    // Front to back: the badge sits on the cloud.
    "groups": [
        ["layers": [["name": "badge", "image-name": "badge.png"]],
         "shadow": ["kind": "neutral", "opacity": 0.5],
         "translucency": ["enabled": false, "value": 0.5]],
        ["layers": [["name": "cloud", "image-name": "cloud.png"]],
         "shadow": ["kind": "layer-color", "opacity": 0.5],
         "translucency": ["enabled": false, "value": 0.5]],
    ],
    "supported-platforms": ["squares": ["macOS"]],
]
try JSONSerialization.data(withJSONObject: icon, options: [.prettyPrinted, .sortedKeys])
    .write(to: URL(fileURLWithPath: "\(out)/icon.json"))

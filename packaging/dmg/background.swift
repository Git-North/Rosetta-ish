// Draws the disk image's window background: parchment paper, an ink arrow from the app to the Applications link,
// a drag hint and, below it, the install script run from Terminal as the other way. Run: swift packaging/dmg/background.swift <out dir>;
// writes background.png (640x460)
// and background@2x.png. Why drawn in code: the picture stays in step with the window layout in make-dmg.sh and
// the app's Parchment colours (ParchmentTheme.swift), with no image editor. [Claude Opus 5.5, 2026-12-13]
import AppKit

let width: CGFloat = 640, height: CGFloat = 460
// Icon centres, Finder coordinates (top-left origin); make-dmg.sh places the icons at the same points.
let appX: CGFloat = 160, linkX: CGFloat = 480, iconY: CGFloat = 150
let ink = NSColor(red: 0x2F / 255, green: 0x2D / 255, blue: 0x27 / 255, alpha: 1)
let paper = NSColor(red: 0xD4 / 255, green: 0xCE / 255, blue: 0xB4 / 255, alpha: 1)
let lightPaper = NSColor(red: 0xF3 / 255, green: 0xEE / 255, blue: 0xD8 / 255, alpha: 1)

func render(scale: CGFloat, to url: URL) throws {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: width, height: height)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    // AppKit's origin is bottom-left; flip so the numbers match Finder's.
    let flip = NSAffineTransform()
    flip.translateX(by: 0, yBy: height)
    flip.scaleX(by: 1, yBy: -1)
    flip.concat()

    lightPaper.setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()
    paper.setStroke()
    let frame = NSBezierPath(rect: NSRect(x: 12, y: 12, width: width - 24, height: height - 24))
    frame.lineWidth = 2
    frame.stroke()

    // Arrow between the two icons (each 96 points wide), with a filled head.
    let start = appX + 66, end = linkX - 66
    ink.setStroke()
    ink.setFill()
    let shaft = NSBezierPath()
    shaft.move(to: NSPoint(x: start, y: iconY))
    shaft.line(to: NSPoint(x: end - 18, y: iconY))
    shaft.lineWidth = 5
    shaft.lineCapStyle = .round
    shaft.stroke()
    let head = NSBezierPath()
    head.move(to: NSPoint(x: end, y: iconY))
    head.line(to: NSPoint(x: end - 22, y: iconY - 13))
    head.line(to: NSPoint(x: end - 22, y: iconY + 13))
    head.close()
    head.fill()

    // The hint, in the system serif like the app's Parchment titles.
    let base = NSFont.systemFont(ofSize: 17, weight: .medium)
    let font = base.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: 17) } ?? base
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    let hint = NSAttributedString(string: "Drag Rosetta-ish onto Applications to install it",
                                  attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: style])
    // Drawn in a flipped context, so the text needs its own flip back.
    NSGraphicsContext.saveGraphicsState()
    let textFlip = NSAffineTransform()
    textFlip.translateX(by: 0, yBy: 254)
    textFlip.scaleX(by: 1, yBy: -1)
    textFlip.concat()
    hint.draw(in: NSRect(x: 0, y: -12, width: width, height: 24))
    NSGraphicsContext.restoreGraphicsState()

    // Second line: the install script run from Terminal. Why not double-click: macOS blocks the script the first
    // time, because it is not notarized, while a script started from Terminal runs (checked on a quarantined
    // image, 2026-12-22). The user asked for this hint and for the Terminal link. [Claude Opus 5.5, 2026-12-22]
    let small = NSFont.systemFont(ofSize: 13)
    let smallSerif = small.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: 13) } ?? small
    let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    let or = NSMutableAttributedString(string: "or open Terminal, drag ",
                                       attributes: [.font: smallSerif, .foregroundColor: ink])
    or.append(NSAttributedString(string: "install.command",
                                 attributes: [.font: mono, .foregroundColor: ink]))
    or.append(NSAttributedString(string: " into its window and press Return",
                                 attributes: [.font: smallSerif, .foregroundColor: ink]))
    or.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: or.length))
    NSGraphicsContext.saveGraphicsState()
    let orFlip = NSAffineTransform()
    orFlip.translateX(by: 0, yBy: 282)
    orFlip.scaleX(by: 1, yBy: -1)
    orFlip.concat()
    or.draw(in: NSRect(x: 0, y: -10, width: width, height: 20))
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.restoreGraphicsState()
    try rep.representation(using: .png, properties: [:])!.write(to: url)
}

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
try render(scale: 1, to: out.appendingPathComponent("background.png"))
try render(scale: 2, to: out.appendingPathComponent("background@2x.png"))

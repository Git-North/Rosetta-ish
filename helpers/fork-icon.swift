// Rosetta-ish's app icon: the reconstruction of the Rosetta Stone's stela (A. Parrot, Wikimedia Commons,
// CC BY-SA 4.0; packaging/icon/README.md), in the Parchment UI's colours, as an Icon Composer document for
// actool. Replaces upstream's helpers/icon.swift through one Makefile line, which stays untouched.
// What it does: renders the SVG with AppKit, makes the white around the stela transparent (a flood fill from
// the edges; the SVG's photos are JPEGs, so their white backgrounds can't be dropped in the SVG itself), turns
// every pixel into a duotone, and centres it on an ink background. Why the duotone: the user asked for the
// app's UI colours, and plain white inside the stela read as a white square. Why reversed (dark stone drawn in
// paper, light parts in ink, on ink): the user's pick of the previews. [Claude Opus 5.5, 2026-12-13]

import AppKit
import Foundation

guard CommandLine.arguments.count == 3 else {
    FileHandle.standardError.write("usage: fork-icon <stele.svg> <output.icon>\n".data(using: .utf8)!)
    exit(2)
}

let canvas = 1024
// The Parchment colours (Fork/ParchmentTheme.swift): ink #2F2D27, paper #D4CEB4. Reversed: the drawing's
// darkest pixels take `dark`, its lightest `light`.
let dark: (r: Double, g: Double, b: Double) = (0xD4, 0xCE, 0xB4)
let light: (r: Double, g: Double, b: Double) = (0x2F, 0x2D, 0x27)
let inkFill = "srgb:0.18431,0.17647,0.15294,1.00000"
// How much of the icon's height the stela takes
let coverage = 0.8

guard let svg = NSImage(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])) else {
    FileHandle.standardError.write("fork-icon: cannot read \(CommandLine.arguments[1])\n".data(using: .utf8)!)
    exit(1)
}

// The stela at twice the size it is drawn, in RGBA bytes, row 0 at the top
let height = canvas * 2
let width = Int((Double(height) * svg.size.width / svg.size.height).rounded())
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                              samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                              bytesPerRow: width * 4, bitsPerPixel: 32)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
svg.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
NSGraphicsContext.restoreGraphicsState()
let pixels = bitmap.bitmapData!

// Transparent: light pixels reachable from the edges without crossing the stela's dark outline. Why 140 and not
// near-white: the frame's anti-aliased hairlines at the top and bottom are light grey and would stay as lines.
func light(_ i: Int) -> Bool {
    pixels[i * 4 + 3] > 0 && pixels[i * 4] > 140 && pixels[i * 4 + 1] > 140 && pixels[i * 4 + 2] > 140
}
var outside = [Bool](repeating: false, count: width * height)
var stack: [Int] = []
for x in 0..<width { stack += [x, (height - 1) * width + x] }
for y in 0..<height { stack += [y * width, y * width + width - 1] }
while let i = stack.popLast() {
    if outside[i] || (pixels[i * 4 + 3] > 0 && !light(i)) { continue }
    outside[i] = true
    let x = i % width, y = i / width
    if x > 0 { stack.append(i - 1) }
    if x < width - 1 { stack.append(i + 1) }
    if y > 0 { stack.append(i - width) }
    if y < height - 1 { stack.append(i + width) }
}

// Thin rows cut off from the stela by an empty row, at the very top and bottom: the frame's hairlines, which are
// dark and so not reached by the fill above. Up to 6 pixel rows at this size. [Claude Opus 5.5, 2026-12-13]
func rowEmpty(_ y: Int) -> Bool { (0..<width).allSatisfy { outside[y * width + $0] || pixels[(y * width + $0) * 4 + 3] == 0 } }
for rows in [Array(0..<height), Array((0..<height).reversed())] {
    guard let first = rows.firstIndex(where: { !rowEmpty($0) }),
          let gap = rows[first...].firstIndex(where: { rowEmpty($0) }), gap - first <= 6 else { continue }
    for y in rows[first..<gap] { for x in 0..<width { outside[y * width + x] = true } }
}

// The duotone, and the bounds of what is left
var minX = width, maxX = -1, minY = height, maxY = -1
for i in 0..<(width * height) {
    if outside[i] {
        pixels[i * 4] = 0; pixels[i * 4 + 1] = 0; pixels[i * 4 + 2] = 0; pixels[i * 4 + 3] = 0
        continue
    }
    let alpha = Double(pixels[i * 4 + 3]) / 255
    guard alpha > 0 else { continue }
    // Premultiplied: undo it for the luminance, then premultiply the new colour again
    let r = Double(pixels[i * 4]) / alpha, g = Double(pixels[i * 4 + 1]) / alpha, b = Double(pixels[i * 4 + 2]) / alpha
    let t = min(1, max(0, (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255))
    pixels[i * 4] = UInt8((dark.r + (light.r - dark.r) * t) * alpha)
    pixels[i * 4 + 1] = UInt8((dark.g + (light.g - dark.g) * t) * alpha)
    pixels[i * 4 + 2] = UInt8((dark.b + (light.b - dark.b) * t) * alpha)
    let x = i % width, y = i / width
    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
}
guard maxX >= minX, let stele = bitmap.cgImage?.cropping(
    to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)) else {
    FileHandle.standardError.write("fork-icon: nothing of the stela is left\n".data(using: .utf8)!)
    exit(1)
}

// The layer: the stela centred on a transparent 1024 canvas; Icon Composer puts it on the ink fill
let context = CGContext(data: nil, width: canvas, height: canvas, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
context.interpolationQuality = .high
let drawnHeight = Double(canvas) * coverage
let drawnWidth = drawnHeight * Double(stele.width) / Double(stele.height)
context.draw(stele, in: CGRect(x: (Double(canvas) - drawnWidth) / 2, y: (Double(canvas) - drawnHeight) / 2,
                               width: drawnWidth, height: drawnHeight))

let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let assets = root.appendingPathComponent("Assets", isDirectory: true)
try? FileManager.default.removeItem(at: root)
try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
let layer = NSBitmapImageRep(cgImage: context.makeImage()!)
try layer.representation(using: .png, properties: [:])!.write(to: assets.appendingPathComponent("stele.png"))

// Flat, as the Parchment UI is: one layer, no glass effects of its own
let document: [String: Any] = [
    "fill": ["solid": inkFill],
    "groups": [["layers": [["image-name": "stele.png", "name": "Stele"]], "name": "Stele",
                "shadow": ["kind": "neutral", "opacity": 0.5]]],
    "supported-platforms": ["circles": ["watchOS"], "squares": "shared"],
]
try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys])
    .write(to: root.appendingPathComponent("icon.json"))

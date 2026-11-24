// Draws MacDirStat's app icon: a small cushion-shaded treemap on a dark rounded square.
// Usage: swift scripts/make-icon.swift out.png   (1024 × 1024; build-app.sh turns it into AppIcon.icns)
import AppKit
import CoreGraphics

let size = 1024
// Apple's icon grid: the rounded square is 824 pt inside a 1024 canvas.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let corner: CGFloat = 185

typealias RGB = (r: Double, g: Double, b: Double)
// The app's category colors (FileCategory.swift).
let data: RGB = (0.92, 0.46, 0.72), image: RGB = (0.96, 0.78, 0.26), app: RGB = (0.22, 0.76, 0.80)
let other: RGB = (0.58, 0.62, 0.70), code: RGB = (0.36, 0.78, 0.42), audio: RGB = (0.66, 0.42, 0.92)
let archive: RGB = (0.96, 0.56, 0.22), video: RGB = (0.90, 0.32, 0.32), doc: RGB = (0.32, 0.56, 0.96)

/// Folders (each adds a cushion ridge) holding colored files, in unit coordinates, y down.
struct Tile { let rect: CGRect; let color: RGB }
struct Folder { let rect: CGRect; let tiles: [Tile] }
func r(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }
let folders = [
    Folder(rect: r(0, 0, 0.58, 1), tiles: [
        Tile(rect: r(0, 0, 0.58, 0.60), color: data),
        Tile(rect: r(0, 0.60, 0.33, 0.40), color: image),
        Tile(rect: r(0.33, 0.60, 0.25, 0.40), color: app),
    ]),
    Folder(rect: r(0.58, 0, 0.42, 1), tiles: [
        Tile(rect: r(0.58, 0, 0.42, 0.38), color: other),
        Tile(rect: r(0.58, 0.38, 0.23, 0.30), color: code),
        Tile(rect: r(0.81, 0.38, 0.19, 0.30), color: audio),
        Tile(rect: r(0.58, 0.68, 0.24, 0.32), color: archive),
        Tile(rect: r(0.82, 0.68, 0.18, 0.16), color: video),
        Tile(rect: r(0.82, 0.84, 0.18, 0.16), color: doc),
    ]),
]

// Cushion surface z = a·x² + b·x + c·y² + d·y; each ridge is a parabola across its rectangle.
struct Surface { var a = 0.0, b = 0.0, c = 0.0, d = 0.0 }
func ridge(_ s: Surface, _ rect: CGRect, _ h: Double) -> Surface {
    var s = s
    let w = Double(rect.width), ht = Double(rect.height)
    s.a -= 4 * h / w; s.b += 4 * h * Double(rect.minX + rect.maxX) / w
    s.c -= 4 * h / ht; s.d += 4 * h * Double(rect.minY + rect.maxY) / ht
    return s
}

let inner = body.insetBy(dx: 44, dy: 44) // treemap area inside the dark frame
let gap: CGFloat = 9
func toPixels(_ unit: CGRect) -> CGRect {
    CGRect(x: inner.minX + unit.minX * inner.width, y: inner.minY + unit.minY * inner.height,
           width: unit.width * inner.width, height: unit.height * inner.height)
}

var pixels = [UInt8](repeating: 0, count: size * size * 4) // transparent outside the rounded square
let light = { () -> (Double, Double, Double) in
    let (x, y, z) = (-1.0, -1.0, 6.0)
    let n = (x * x + y * y + z * z).squareRoot()
    return (x / n, y / n, z / n)
}()

for folder in folders {
    let folderRect = toPixels(folder.rect)
    let folderSurface = ridge(Surface(), folderRect, 0.45)
    for tile in folder.tiles {
        let rect = toPixels(tile.rect).insetBy(dx: gap / 2, dy: gap / 2)
        let s = ridge(folderSurface, rect, 0.45 * 0.85)
        for y in Int(rect.minY)..<Int(rect.maxY) {
            let ny = -(2 * s.c * (Double(y) + 0.5) + s.d)
            for x in Int(rect.minX)..<Int(rect.maxX) {
                let nx = -(2 * s.a * (Double(x) + 0.5) + s.b)
                let cosine = (nx * light.0 + ny * light.1 + light.2) / (nx * nx + ny * ny + 1).squareRoot()
                let v = (0.22 + 0.78 * max(0, cosine)) * 1.35
                let p = (y * size + x) * 4
                pixels[p] = UInt8(max(0, min(255, tile.color.r * v * 255)))
                pixels[p + 1] = UInt8(max(0, min(255, tile.color.g * v * 255)))
                pixels[p + 2] = UInt8(max(0, min(255, tile.color.b * v * 255)))
                pixels[p + 3] = 255
            }
        }
    }
}

let space = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
// CoreGraphics is y-up; the treemap was drawn y-down, so flip it while compositing.
let flipped = CGRect(x: body.minX, y: CGFloat(size) - body.maxY, width: body.width, height: body.height)
let shape = CGPath(roundedRect: flipped, cornerWidth: corner, cornerHeight: corner, transform: nil)

// Shadow under the rounded square, then its dark gradient face.
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: CGColor(gray: 0, alpha: 0.45))
context.addPath(shape); context.setFillColor(CGColor(gray: 0.08, alpha: 1)); context.fillPath()
context.restoreGState()
context.saveGState()
context.addPath(shape); context.clip()
let face = CGGradient(colorsSpace: space, colors: [CGColor(gray: 0.20, alpha: 1), CGColor(gray: 0.06, alpha: 1)] as CFArray,
                      locations: [0, 1])!
context.drawLinearGradient(face, start: CGPoint(x: 0, y: flipped.maxY), end: CGPoint(x: 0, y: flipped.minY), options: [])

let provider = CGDataProvider(data: Data(pixels) as CFData)!
let treemap = CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4, space: space,
                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                      provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
// CGImage rows start at the top, matching the y-down drawing above. The treemap's own corners are rounded to
// follow the frame's curve.
context.saveGState()
let innerFlipped = CGRect(x: inner.minX, y: CGFloat(size) - inner.maxY, width: inner.width, height: inner.height)
context.addPath(CGPath(roundedRect: innerFlipped, cornerWidth: corner - 50, cornerHeight: corner - 50, transform: nil))
context.clip()
context.draw(treemap, in: CGRect(x: 0, y: 0, width: size, height: size))
context.restoreGState()

// A thin highlight along the top edge for depth.
context.addPath(shape); context.setStrokeColor(CGColor(gray: 1, alpha: 0.10)); context.setLineWidth(4); context.strokePath()
context.restoreGState()

let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "icon.png")
let rep = NSBitmapImageRep(cgImage: context.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: output)
print("Wrote \(output.path)")

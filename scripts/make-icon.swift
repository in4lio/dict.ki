// Draws the dict.ki app icon: the letter "ä" inside one speech bubble.
// The letter is Inter SemiBold (https://rsms.me/inter/, SIL Open Font License 1.1), which must be installed on the Mac.
// Until 26 December 2026 it was the system font, whose licence does not cover app icons.
// Usage: swift scripts/make-icon.swift <colours: blue|dark|light> <output.png> [bubble: square|round]
// The icon in the app is the "blue" variant with the round bubble:
//   swift scripts/make-icon.swift blue DictKI/Assets.xcassets/AppIcon.appiconset/icon-1024.png round
import AppKit
import CoreText
import ImageIO

let arguments = CommandLine.arguments
guard arguments.count == 3 || arguments.count == 4 else { print("usage: make-icon.swift <blue|dark|light> <output.png> [square|round]"); exit(2) }
let variant = arguments[1]
let output = URL(fileURLWithPath: arguments[2])
let round = arguments.count == 4 && arguments[3] == "round"

func rgb(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

struct Look {
    var backgroundTop: NSColor, backgroundBottom: NSColor
    var bubbleTop: NSColor, bubbleBottom: NSColor
    var letterTop: NSColor, letterBottom: NSColor
}
let looks: [String: Look] = [
    // the present colours of the icon: blue field, now with a white bubble and a blue letter
    "blue": Look(backgroundTop: rgb(0x296BCC), backgroundBottom: rgb(0x143F8F),
                 bubbleTop: rgb(0xFFFFFF), bubbleBottom: rgb(0xE9F0FB),
                 letterTop: rgb(0x2565C4), letterBottom: rgb(0x174897)),
    // dark field, blue bubble, white letter
    "dark": Look(backgroundTop: rgb(0x1B2230), backgroundBottom: rgb(0x0A0D14),
                 bubbleTop: rgb(0x3E86F0), bubbleBottom: rgb(0x1F5FBF),
                 letterTop: rgb(0xFFFFFF), letterBottom: rgb(0xFFFFFF)),
    // white field, blue bubble, white letter
    "light": Look(backgroundTop: rgb(0xFFFFFF), backgroundBottom: rgb(0xEEF2F8),
                  bubbleTop: rgb(0x2F74D8), bubbleBottom: rgb(0x174897),
                  letterTop: rgb(0xFFFFFF), letterBottom: rgb(0xFFFFFF)),
]
guard let look = looks[variant] else { print("unknown variant \(variant)"); exit(2) }

let size = 1024
// An opaque bitmap: the App Store does not accept an icon with transparency.
let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
let canvas = CGRect(x: 0, y: 0, width: size, height: size)

func fill(_ path: CGPath, top: NSColor, bottom: NSColor) {
    context.saveGState()
    context.addPath(path)
    context.clip()
    let box = path.boundingBoxOfPath
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [top.cgColor, bottom.cgColor] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(gradient, start: CGPoint(x: box.midX, y: box.maxY), end: CGPoint(x: box.midX, y: box.minY), options: [])
    context.restoreGState()
}

// Background. The system cuts the corners itself, so the field is a full square.
fill(CGPath(rect: canvas, transform: nil), top: look.backgroundTop, bottom: look.backgroundBottom)

// Bubble: a body with a small tail at the lower left. Coordinates have y pointing up.
// The body keeps the same distance to all four edges of the icon; the tail hangs below it.
let margin: CGFloat = 160
let body = CGRect(x: margin, y: margin, width: CGFloat(size) - 2 * margin, height: CGFloat(size) - 2 * margin)
let bubble = CGMutablePath()
let tail = CGMutablePath()
if round {
    // A circle. The tail leaves it at the lower left, along the direction of 229 degrees.
    bubble.addEllipse(in: body)
    let radius = body.width / 2
    func onRay(_ degrees: CGFloat, _ distance: CGFloat) -> CGPoint {
        CGPoint(x: body.midX + distance * cos(degrees * .pi / 180), y: body.midY + distance * sin(degrees * .pi / 180))
    }
    tail.move(to: onRay(213, radius - 40))
    tail.addCurve(to: onRay(229, radius + 120), control1: onRay(219, radius + 14), control2: onRay(226.5, radius + 70))
    tail.addCurve(to: onRay(247, radius - 40), control1: onRay(233.5, radius + 62), control2: onRay(242, radius + 10))
} else {
    // A rounded square. The tail is placed from its lower left corner, so it follows the margin.
    bubble.addRoundedRect(in: body, cornerWidth: 176, cornerHeight: 176)
    func fromCorner(_ dx: CGFloat, _ dy: CGFloat) -> CGPoint { CGPoint(x: body.minX + dx, y: body.minY + dy) }
    tail.move(to: fromCorner(110, 138))
    tail.addCurve(to: fromCorner(62, -80), control1: fromCorner(124, 48), control2: fromCorner(110, -30))
    tail.addCurve(to: fromCorner(300, 28), control1: fromCorner(154, -68), control2: fromCorner(234, -40))
}
tail.closeSubpath()
let shape = bubble.union(tail)
fill(shape, top: look.bubbleTop, bottom: look.bubbleBottom)

// Letter, centred in the body of the bubble by its real outline.
// The circle leaves less room at the corners of the letter, so the letter is a little smaller in it.
let letterSize: CGFloat = round ? 540 : 590
// CoreText puts another font in place of a missing one without a word, so the name is checked.
let face = "Inter-SemiBold"
let letterFont = CTFontCreateWithName(face as CFString, letterSize, nil)
guard (CTFontCopyPostScriptName(letterFont) as String) == face else {
    print("Inter SemiBold is not installed: get it from https://rsms.me/inter/"); exit(1)
}
var characters = Array("ä".utf16)
var glyphs = [CGGlyph](repeating: 0, count: characters.count)
guard CTFontGetGlyphsForCharacters(letterFont, &characters, &glyphs, characters.count), glyphs[0] != 0,
      let thin = CTFontCreatePathForGlyph(letterFont, glyphs[0], nil) else {
    print("Inter SemiBold has no outline for “ä”: is the font file whole?"); exit(1)
}
// A 10-point outline with sharp corners brings SemiBold to the weight of the bold letter the icon had.
let outline = thin.union(thin.copy(strokingWithWidth: 10, lineCap: .butt, lineJoin: .miter, miterLimit: 4))
let bounds = outline.boundingBoxOfPath
// The letter sits a little above the middle of the body: the tail adds weight below.
let letterLift: CGFloat = 16
var move = CGAffineTransform(translationX: body.midX - bounds.midX, y: body.midY - bounds.midY + letterLift)
let letter = outline.copy(using: &move)!
fill(letter, top: look.letterTop, bottom: look.letterBottom)

let image = context.makeImage()!
let destination = CGImageDestinationCreateWithURL(output as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(destination, image, nil)
guard CGImageDestinationFinalize(destination) else { print("could not write", output.path); exit(1) }
print("wrote", output.path)

// Draws the DMG window background used by scripts/release.sh (dmg.sh):
//   dmg-background.png (660 x 400) and dmg-background@2x.png (1320 x 800).
// Finder draws the 128 pt icons on top: the app centered at (160, 190), the Applications link
// at (500, 190). Light background so Finder's dark icon labels stay readable in any appearance.
// The accent is the app's (DesignTokens Palette.accent #1C86F6). Original artwork, no assets.
//
// usage: swift Branding/render-dmg-background.swift <display name> <output dir>   (make dmg-background)
import AppKit
import CoreGraphics

let args = CommandLine.arguments
guard args.count == 3 else {
    FileHandle.standardError.write(Data("usage: render-dmg-background.swift <display name> <output dir>\n".utf8))
    exit(64)
}
let name = args[1]
let outDir = URL(fileURLWithPath: args[2], isDirectory: true)
let size = CGSize(width: 660, height: 400)

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255, alpha: alpha
    )
}

func render(scale: CGFloat) -> Data {
    let width = Int(size.width * scale), height = Int(size.height * scale)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.scaleBy(x: scale, y: scale)
    // Flip so y grows downward, like Finder's icon coordinates.
    ctx.translateBy(x: 0, y: size.height)
    ctx.scaleBy(x: 1, y: -1)

    let gradient = CGGradient(colorsSpace: space, colors: [rgb(0xFAFBFE), rgb(0xEDF1F8)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])

    // Drop slots behind each icon and its label.
    for x in [80.0, 420.0] {
        ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: 100, width: 160, height: 190), cornerWidth: 30, cornerHeight: 30, transform: nil))
        ctx.setFillColor(rgb(0x1B1C2C, 0.045))
        ctx.fillPath()
    }

    // Arrow from the app slot to the Applications slot.
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setLineWidth(3)
    ctx.setStrokeColor(rgb(0x1C86F6, 0.85))
    ctx.move(to: CGPoint(x: 266, y: 190))
    ctx.addLine(to: CGPoint(x: 392, y: 190))
    ctx.move(to: CGPoint(x: 380, y: 177.5))
    ctx.addLine(to: CGPoint(x: 393, y: 190))
    ctx.addLine(to: CGPoint(x: 380, y: 202.5))
    ctx.strokePath()

    // Caption, drawn with AppKit text in the flipped context.
    let caption = "Drag \(name) to Applications to install"
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center
    let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 13),
        .foregroundColor: NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 0.5),
        .paragraphStyle: paragraph,
    ]
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
    (caption as NSString).draw(in: CGRect(x: 0, y: 340, width: size.width, height: 20), withAttributes: attributes)
    NSGraphicsContext.restoreGraphicsState()

    let image = ctx.makeImage()!
    let rep = NSBitmapImageRep(cgImage: image)
    rep.size = size // 72 dpi at 1x, 144 dpi at 2x
    return rep.representation(using: .png, properties: [:])!
}

try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
try render(scale: 1).write(to: outDir.appendingPathComponent("dmg-background.png"))
try render(scale: 2).write(to: outDir.appendingPathComponent("dmg-background@2x.png"))
print("rendered dmg-background.png (660 x 400) and dmg-background@2x.png (1320 x 800)")

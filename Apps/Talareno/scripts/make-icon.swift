// SPDX-License-Identifier: MPL-2.0
//
// Draws the Talareno app icon: a tally stick (Latin "talea", the origin of the name) split lengthwise,
// with notches across both halves – the medieval proof that two parties agree on a debt.
//
// Usage: swift scripts/make-icon.swift <AppIcon.appiconset directory>

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let output = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources/Assets.xcassets/AppIcon.appiconset")

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// `inset` > 0 draws the macOS-style rounded square with margin; iOS icons are full-bleed (the system masks them).
func draw(size: Int, dark: Bool, macStyle: Bool) -> CGImage {
    let s = CGFloat(size)
    let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setShouldAntialias(true)

    var canvas = CGRect(x: 0, y: 0, width: s, height: s)
    if macStyle {
        canvas = canvas.insetBy(dx: s * 0.1, dy: s * 0.1)
        let path = CGPath(roundedRect: canvas, cornerWidth: canvas.width * 0.225, cornerHeight: canvas.width * 0.225, transform: nil)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -s * 0.01), blur: s * 0.02, color: color(0x000000, 0.3))
        context.addPath(path)
        context.setFillColor(color(0x000000))
        context.fillPath()
        context.restoreGState()
        context.addPath(path)
        context.clip()
    }

    // Background: calm petrol gradient (light) or deep ink (dark).
    let top = dark ? color(0x0B1C21) : color(0x22ADCC)
    let bottom = dark ? color(0x04090B) : color(0x0A7A93)
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [top, bottom] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(gradient, start: CGPoint(x: canvas.midX, y: canvas.maxY), end: CGPoint(x: canvas.midX, y: canvas.minY), options: [])

    // The stick: slim, squared ends, split lengthwise; notches cut across the split so both halves match.
    let w = canvas.width
    context.saveGState()
    context.translateBy(x: canvas.midX, y: canvas.midY)
    context.rotate(by: .pi / 4.6)

    let length = w * 0.78
    let half = w * 0.072        // height of one half
    let gap = w * 0.022         // the split
    let radius = half * 0.35
    let wood = dark ? color(0x3CCCEC) : color(0xF7F3EA)
    let woodShade = dark ? color(0x2BA6C3) : color(0xE3EEF1)
    let cut = dark ? color(0x0B1C21) : color(0x0A7A93)

    let upper = CGRect(x: -length / 2, y: gap / 2, width: length, height: half)
    let lower = CGRect(x: -length / 2, y: -gap / 2 - half, width: length, height: half)
    for (rect, fill) in [(upper, wood), (lower, woodShade)] {
        context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.setFillColor(fill)
        context.fillPath()
    }

    // Notches: rectangular cuts spanning the split, identical on both halves.
    let notchCount = 4
    let notchWidth = w * 0.03
    let notchDepth = half * 0.62
    let spacing = length * 0.16
    let firstX = -spacing * CGFloat(notchCount - 1) / 2 - length * 0.05
    context.setFillColor(cut)
    for index in 0..<notchCount {
        let x = firstX + CGFloat(index) * spacing
        context.fill(CGRect(x: x - notchWidth / 2, y: -gap / 2 - notchDepth, width: notchWidth, height: gap + notchDepth * 2))
    }
    // One longer cut near the end: the "sum", as on real tally sticks.
    let longX = firstX + CGFloat(notchCount) * spacing
    context.fill(CGRect(x: longX - notchWidth / 2, y: -gap / 2 - half * 0.85, width: notchWidth, height: gap + half * 1.7))
    context.restoreGState()
    return context.makeImage()!
}

func write(_ image: CGImage, _ name: String) {
    let url = output.appending(path: name)
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fatalError("could not write \(name)") }
}

var images: [[String: Any]] = []
write(draw(size: 1024, dark: false, macStyle: false), "icon-ios.png")
write(draw(size: 1024, dark: true, macStyle: false), "icon-ios-dark.png")
images.append(["idiom": "universal", "platform": "ios", "size": "1024x1024", "filename": "icon-ios.png"])
images.append(["idiom": "universal", "platform": "ios", "size": "1024x1024", "filename": "icon-ios-dark.png",
               "appearances": [["appearance": "luminosity", "value": "dark"]]])
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon-mac-\(points)@\(scale)x.png"
        write(draw(size: points * scale, dark: false, macStyle: true), name)
        images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
let json = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
try json.write(to: output.appending(path: "Contents.json"))
print("icons written to \(output.path)")

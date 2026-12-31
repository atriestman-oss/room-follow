import AppKit
import SwiftUI

// Draws the icon of both apps: a voice, and a door for it to go through. After a change, run this in the project's
// folder:
//
//   swift Resources/icon.swift

func color(_ red: Double, _ green: Double, _ blue: Double, _ alpha: Double = 1) -> CGColor {
  CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
}
let night = color(0.07, 0.07, 0.08)
let mint = color(0.36, 0.86, 0.74)
let orange = color(0.96, 0.56, 0.36)
let faded = color(0.96, 0.56, 0.36, 0)

func circle(_ x: Double, _ y: Double, _ radius: Double) -> CGRect {
  CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)
}

/// On a square of 1024 by 1024.
func draw(in c: CGContext) {
  let middle = CGPoint(x: 512, y: 512)
  c.setFillColor(night)
  c.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024))
  let glow = CGGradient(colorsSpace: nil, colors: [orange.copy(alpha: 0.5)!, faded] as CFArray, locations: nil)!
  c.drawRadialGradient(glow, startCenter: middle, startRadius: 120, endCenter: middle, endRadius: 500, options: [])

  // The voice, all around
  c.setStrokeColor(mint)
  c.setLineWidth(22)
  c.setLineCap(.round)
  for i in 0..<40 {
    let angle = Double(i) / 40 * 2 * .pi
    let length = 40 + 95 * abs(sin(angle * 1.5 + 0.6)) * (0.55 + 0.45 * cos(angle * 5))
    c.move(to: CGPoint(x: 512 + cos(angle) * 285, y: 512 + sin(angle) * 285))
    c.addLine(to: CGPoint(x: 512 + cos(angle) * (285 + length), y: 512 + sin(angle) * (285 + length)))
  }
  c.strokePath()

  // The door
  c.setFillColor(orange)
  c.fillEllipse(in: circle(512, 512, 205))
  c.setFillColor(night)
  let door = CGRect(x: 442, y: 402, width: 140, height: 220)
  c.addPath(CGPath(roundedRect: door, cornerWidth: 26, cornerHeight: 26, transform: nil))
  c.fillPath()
  c.setFillColor(orange)
  c.fillEllipse(in: circle(552, 508, 12))
}

func picture(size: Int, forMac: Bool) -> Data {
  let alpha: CGImageAlphaInfo = forMac ? .premultipliedLast : .noneSkipLast
  let c = CGContext(
    data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: alpha.rawValue)!
  c.interpolationQuality = .high
  c.scaleBy(x: Double(size) / 1024, y: Double(size) / 1024)
  if forMac {
    // An iPhone rounds the corners itself. On the Mac, the icon brings its own shape, with some air around it.
    let shape = CGRect(x: 100, y: 100, width: 824, height: 824)
    c.addPath(RoundedRectangle(cornerRadius: 185.4, style: .continuous).path(in: shape).cgPath)
    c.clip()
    c.translateBy(x: 100, y: 100)
    c.scaleBy(x: 824 / 1024, y: 824 / 1024)
  }
  draw(in: c)
  return NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
}

try picture(size: 1024, forMac: false)
  .write(to: URL(fileURLWithPath: "Phone/App/Assets.xcassets/AppIcon.appiconset/icon.png"))

let set = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
  try picture(size: size, forMac: true).write(to: set.appendingPathComponent("icon_\(size)x\(size).png"))
  try picture(size: size * 2, forMac: true).write(to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let iconutil = try Process.run(
  URL(fileURLWithPath: "/usr/bin/iconutil"),
  arguments: ["--convert", "icns", "--output", "Resources/AppIcon.icns", set.path])
iconutil.waitUntilExit()
try? FileManager.default.removeItem(at: set)
exit(iconutil.terminationStatus)

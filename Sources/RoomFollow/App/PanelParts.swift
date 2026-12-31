import CoreImage.CIFilterBuiltins
import SwiftUI

// The moving parts watch only the levels, so that the rest of the window stays still.

struct Spectrum: View {
  @ObservedObject var levels: Levels
  /// Claude hears this.
  let live: Bool
  var body: some View {
    Canvas { canvas, size in
      let width = size.width / CGFloat(levels.bands.count)
      for (i, band) in levels.bands.enumerated() {
        let height = max(2, CGFloat(band) * size.height)
        let bar = CGRect(x: CGFloat(i) * width + 1, y: size.height - height, width: width - 2, height: height)
        let color =
          live
          ? Color(hue: 0.60 - 0.12 * Double(band), saturation: 0.75, brightness: 0.95) : .secondary.opacity(0.45)
        canvas.fill(Path(roundedRect: bar, cornerRadius: 1.5), with: .color(color))
      }
    }.frame(height: 72).accessibilityLabel("Live spectrum of your voice")
  }
}
struct PitchText: View {
  @ObservedObject var levels: Levels
  var body: some View {
    Text(levels.pitch > 0 ? "Pitch \(Int(levels.pitch)) Hz" : " ").font(.callout.monospacedDigit())
      .foregroundStyle(.secondary)
  }
}
/// Under the tile where Claude talks.
struct ClaudeBar: View {
  @ObservedObject var levels: Levels
  var body: some View {
    Capsule().fill(Color.accentColor)
      .frame(width: 20 + CGFloat(min(1, levels.claude * 2)) * 70, height: 4)
  }
}
/// Your microphone on the scale of the slider below it. Lit past the line, it gets through.
struct GateMeter: View {
  @ObservedObject var levels: Levels
  let gate: Double
  var body: some View {
    let line = CGFloat((gate + 70) / 60), now = CGFloat(levels.mic)
    GeometryReader { area in
      ZStack(alignment: .leading) {
        Capsule().fill(.secondary.opacity(0.2))
        Capsule().fill(now >= line ? Color.green : .secondary).frame(width: max(4, now * area.size.width))
      }
    }.frame(height: 5).padding(.horizontal, 8).accessibilityHidden(true)
  }
}

struct TileButton: View {
  @ObservedObject var m: Model
  let tile: Tile
  var body: some View {
    let here = m.target == tile.id, lit = here && m.on, coming = m.connecting == tile.id
    let mark = m.on ? Color.accentColor : .secondary
    Button {
      m.choose(tile.id)
    } label: {
      VStack(spacing: 8) {
        Image(systemName: tile.icon).font(.system(size: 26, weight: .light)).frame(height: 30)
        Text(tile.name).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.tail)
        if coming || tile.away {
          Text(coming ? "Connecting\u{2026}" : "Click to connect").font(.caption2)
            .foregroundStyle(coming ? Color.accentColor : .secondary).frame(height: 4)
        } else {
          Capsule().fill(lit ? Color.accentColor : .secondary.opacity(0.2)).frame(width: 20, height: 4)
            .overlay { if lit { ClaudeBar(levels: m.levels) } }
        }
      }
      .opacity(tile.away && !coming ? 0.55 : 1)
      .frame(maxWidth: .infinity).padding(.vertical, 16).padding(.horizontal, 8)
      .background(here ? mark.opacity(0.16) : Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14))
      .overlay(RoundedRectangle(cornerRadius: 14).stroke(here ? mark : .clear, lineWidth: 1.5))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(tile.away ? "\(tile.name), not connected" : tile.name)
    .accessibilityAddTraits(here ? .isSelected : [])
  }
}

/// A name in front, all the same width.
struct Row<Content: View>: View {
  let name: String
  @ViewBuilder var content: Content
  @Environment(\.isEnabled) private var isEnabled
  var body: some View {
    HStack(spacing: 12) {
      Text(name).foregroundStyle(isEnabled ? .primary : .secondary).frame(width: 104, alignment: .leading)
      content
    }
  }
}
/// The number behind a slider.
struct Reading: View {
  let text: String
  var body: some View {
    Text(text).monospacedDigit().foregroundStyle(.secondary).frame(width: 30, alignment: .trailing)
  }
}
/// Something to tell, and a button to do something about it.
struct Note: View {
  @ObservedObject var m: Model
  let notice: Notice
  var body: some View {
    HStack(spacing: 12) {
      Text(notice.text).font(.callout).fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
      if !notice.button.isEmpty { Button(notice.button) { m.act(on: notice.id) }.fixedSize() }
    }
    .padding(12)
    .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
  }
}
struct Warning: View {
  let text: String
  var body: some View {
    Text(text).font(.callout.weight(.medium)).foregroundStyle(.orange)
      .fixedSize(horizontal: false, vertical: true)
  }
}

func qrCode(_ text: String) -> NSImage? {
  let filter = CIFilter.qrCodeGenerator()
  filter.message = Data(text.utf8)
  filter.correctionLevel = "M"
  guard let code = filter.outputImage?.transformed(by: .init(scaleX: 8, y: 8)),
    let image = CIContext().createCGImage(code, from: code.extent)
  else { return nil }
  return NSImage(cgImage: image, size: code.extent.size)
}

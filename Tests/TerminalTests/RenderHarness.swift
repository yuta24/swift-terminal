import AppKit
@testable import Terminal

/// Draws a `TerminalView` into an offscreen RGBA bitmap at a chosen backing scale, clipping
/// each `draw(_:)` call to its rect the way AppKit clips a view to the rects it marked dirty.
@MainActor final class RenderHarness {
  let context: CGContext
  let scale: CGFloat
  let pixelsWide: Int
  let pixelsHigh: Int
  private let graphics: NSGraphicsContext

  init(size: NSSize, scale: CGFloat) throws {
    self.scale = scale
    pixelsWide = Int((size.width * scale).rounded())
    pixelsHigh = Int((size.height * scale).rounded())
    guard let context = CGContext(
      data: nil, width: pixelsWide, height: pixelsHigh, bitsPerComponent: 8, bytesPerRow: pixelsWide * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { throw HarnessError.context }
    self.context = context
    // The view is flipped: y grows downwards in points.
    context.translateBy(x: 0, y: CGFloat(pixelsHigh))
    context.scaleBy(x: scale, y: -scale)
    graphics = NSGraphicsContext(cgContext: context, flipped: true)
  }

  /// Draws `view` once per rect, each clipped to its rect, over what the bitmap already holds.
  func draw(_ view: TerminalView, rects: [NSRect]) {
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphics
    for rect in rects {
      context.saveGState()
      context.clip(to: rect)
      view.draw(rect)
      context.restoreGState()
    }
    NSGraphicsContext.restoreGraphicsState()
  }

  /// The raw pixels, for comparing two renders byte for byte.
  var pixels: [UInt8] {
    guard let data = context.data else { return [] }
    let count = context.bytesPerRow * pixelsHigh
    return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: count))
  }

  enum HarnessError: Error { case context }
}

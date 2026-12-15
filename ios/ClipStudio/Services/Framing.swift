import AVFoundation
import CoreGraphics

/// How the source footage sits inside the output frame: the vertical 1080×1920 for Reels and Shorts,
/// or the 1080×1350 (4:5) of a carousel. The editor preview and the export both use this,
/// so what you see is what you get.
struct Framing: Hashable, Codable {
    /// 1 = the whole picture is visible (black bars if the shape differs). Higher = zoomed in and cropped.
    var zoom: Double = 1
    /// Shift from center, in output pixels (positive = right / down).
    var offsetX: Double = 0
    var offsetY: Double = 0

    /// The vertical frame (Reels, Shorts).
    static let canvas = ClipRenderer.renderSize
    /// A carousel's frame: 4:5, the tallest Instagram accepts for carousels.
    static let carousel = ClipRenderer.carouselSize

    static func fitScale(_ source: CGSize, in canvas: CGSize = Framing.canvas) -> Double {
        Double(min(canvas.width / max(1, source.width), canvas.height / max(1, source.height)))
    }

    /// The zoom that exactly fills the frame with no black bars.
    static func fillZoom(_ source: CGSize, in canvas: CGSize = Framing.canvas) -> Double {
        Double(max(canvas.width / max(1, source.width), canvas.height / max(1, source.height))) / fitScale(source, in: canvas)
    }

    /// Starting point: footage close to the frame's shape fills it (nothing much is cut off);
    /// anything else shows the whole picture. Carousel items always fill (no black bars).
    static func automatic(for source: CGSize, in canvas: CGSize = Framing.canvas) -> Framing {
        let fill = fillZoom(source, in: canvas)
        if canvas == Framing.carousel { return Framing(zoom: fill) }
        return fill < 1.12 ? Framing(zoom: fill) : Framing(zoom: 1)
    }

    /// Output pixels per source pixel.
    func scale(for source: CGSize, in canvas: CGSize = Framing.canvas) -> Double { Framing.fitScale(source, in: canvas) * zoom }

    /// Keeps the zoom sensible and stops the picture sliding further than its own edges.
    func clamped(for source: CGSize, in canvas: CGSize = Framing.canvas) -> Framing {
        var f = self
        f.zoom = min(max(1, f.zoom), max(4, Framing.fillZoom(source, in: canvas) * 2))
        let s = f.scale(for: source, in: canvas)
        let maxX = max(0, (Double(source.width) * s - Double(canvas.width)) / 2)
        let maxY = max(0, (Double(source.height) * s - Double(canvas.height)) / 2)
        f.offsetX = min(maxX, max(-maxX, f.offsetX))
        f.offsetY = min(maxY, max(-maxY, f.offsetY))
        return f
    }

    /// True when part of the picture is cut off at the edges.
    func crops(_ source: CGSize, in canvas: CGSize = Framing.canvas) -> Bool {
        let s = scale(for: source, in: canvas)
        return Double(source.width) * s > Double(canvas.width) + 1 || Double(source.height) * s > Double(canvas.height) + 1
    }

    /// True when there's black showing around the picture.
    func hasBars(_ source: CGSize, in canvas: CGSize = Framing.canvas) -> Bool {
        let r = placedRect(for: source, in: canvas)
        return r.minX > 1 || r.minY > 1 || r.maxX < canvas.width - 1 || r.maxY < canvas.height - 1
    }

    /// Where the picture lands in the output, in output pixels.
    func placedRect(for source: CGSize, in canvas: CGSize = Framing.canvas) -> CGRect {
        let s = scale(for: source, in: canvas)
        let w = Double(source.width) * s, h = Double(source.height) * s
        return CGRect(x: (Double(canvas.width) - w) / 2 + offsetX, y: (Double(canvas.height) - h) / 2 + offsetY, width: w, height: h)
    }

    /// The same framing moved to another frame shape: keeps how much it's zoomed past filling
    /// the frame and where it's centered, so a clip framed for Reels looks the same in a carousel.
    func converted(for source: CGSize, from a: CGSize, to b: CGSize) -> Framing {
        let fillA = Framing.fillZoom(source, in: a), fillB = Framing.fillZoom(source, in: b)
        var f = Framing(zoom: max(fillB, zoom / fillA * fillB))
        let k = Double(b.width / a.width)
        f.offsetX = offsetX * k
        f.offsetY = offsetY * k
        return f.clamped(for: source, in: b)
    }

    /// The transform for AVFoundation: rotate upright (preferredTransform), then scale and place.
    func transform(preferred: CGAffineTransform, naturalSize: CGSize, in canvas: CGSize = Framing.canvas) -> CGAffineTransform {
        let rect = CGRect(origin: .zero, size: naturalSize).applying(preferred)
        let source = CGSize(width: abs(rect.width), height: abs(rect.height))
        let placed = placedRect(for: source, in: canvas)
        let s = scale(for: source, in: canvas)
        return preferred
            .concatenating(CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
            .concatenating(CGAffineTransform(scaleX: CGFloat(s), y: CGFloat(s)))
            .concatenating(CGAffineTransform(translationX: placed.minX, y: placed.minY))
    }
}

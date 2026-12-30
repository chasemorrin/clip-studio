import AVFoundation
import SwiftUI
import UIKit

/// Shows the video through an AVPlayerLayer (keeps HDR and orientation right).
struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    /// Fill the space (cropping the edges) instead of showing the whole picture.
    var fill = false

    final class LayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> LayerView {
        let v = LayerView()
        v.playerLayer.player = player
        v.playerLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        v.backgroundColor = .clear
        return v
    }

    func updateUIView(_ uiView: LayerView, context: Context) {
        uiView.playerLayer.player = player
        uiView.playerLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
    }
}

/// The vertical frame exactly as it will be exported: same crop, same text size and position.
/// Pinch to zoom, drag to move, tap to pause or play.
struct FramedPreview: View {
    let player: AVPlayer
    let source: CGSize
    @Binding var framing: Framing
    let text: String
    var textColor: UIColor = .white
    let showText: Bool
    /// Where the text sits (output pixels from the top). When set, hold the text and drag to move it.
    var textTop: Binding<Double>? = nil
    /// The output frame: vertical (Reels) or 4:5 (carousel).
    var canvas: CGSize = Framing.canvas
    /// A photo to frame instead of the video.
    var image: UIImage? = nil
    /// False for a preview that only shows (no pinch or drag), e.g. inside a swipeable pager.
    var interactive = true
    /// More on-screen text and captions, each shown while it's on (and draggable when it can move).
    var extras: [PreviewOverlay] = []
    var onTap: () -> Void = {}

    @State private var pinchBase: Framing?
    @State private var dragBase: Framing?
    @State private var textBase: Double?
    @State private var movingText = false
    /// Where the text is while you drag it; saved to the clip once you let go (saving on every
    /// movement made the drag stutter).
    @State private var liveTop: Double?

    private var top: Double { liveTop ?? textTop?.wrappedValue ?? Double(ClipRenderer.textTop) }

    var body: some View {
        GeometryReader { geo in
            let k = geo.size.width / canvas.width   // screen points per output pixel
            let placed = framing.placedRect(for: source, in: canvas)
            ZStack {
                Color.black
                Group {
                    if let image {
                        Image(uiImage: image).resizable()
                    } else {
                        PlayerLayerView(player: player)
                    }
                }
                .frame(width: placed.width * k, height: placed.height * k)
                .position(x: placed.midX * k, y: placed.midY * k)
                .allowsHitTesting(false)
                // The same text image the export uses, scaled down.
                if showText || movingText, let image = ClipRenderer.textImage(text, color: textColor) {
                    // The soft band behind the text, across the whole width, like the export.
                    let band = ClipRenderer.bandHeight(for: image.size.height)
                    LinearGradient(stops: ClipRenderer.bandStops.map { Gradient.Stop(color: Color(ClipRenderer.bandColor(for: textColor)).opacity($0.alpha), location: $0.location) },
                                   startPoint: .top, endPoint: .bottom)
                        .frame(width: canvas.width * k, height: band * k)
                        .position(x: canvas.width / 2 * k,
                                  y: (CGFloat(top) - ClipRenderer.textPad + image.size.height / 2) * k)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                    Image(uiImage: image)
                        .resizable()
                        .frame(width: image.size.width * k, height: image.size.height * k)
                        .scaleEffect(movingText ? 1.06 : 1)
                        .background {
                            if movingText {
                                RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            }
                        }
                        .contentShape(Rectangle())
                        .gesture(moveText(imageHeight: image.size.height, k: k), including: textTop == nil ? .none : .all)
                        .position(x: canvas.width / 2 * k,
                                  y: (CGFloat(top) - ClipRenderer.textPad + image.size.height / 2) * k)
                        .transition(.opacity)
                        .animation(.easeOut(duration: 0.15), value: movingText)
                }
                ForEach(extras) { o in
                    OverlayTextView(overlay: o, canvas: canvas, k: k)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .contentShape(Rectangle())
            .gesture(
                SimultaneousGesture(
                    MagnifyGesture()
                        .onChanged { g in
                            let base = pinchBase ?? framing
                            if pinchBase == nil { pinchBase = framing }
                            var f = base
                            f.zoom = base.zoom * Double(g.magnification)
                            framing = f.clamped(for: source, in: canvas)
                        }
                        .onEnded { _ in pinchBase = nil },
                    DragGesture(minimumDistance: 4)
                        .onChanged { g in
                            let base = dragBase ?? framing
                            if dragBase == nil { dragBase = framing }
                            var f = base
                            f.offsetX = base.offsetX + Double(g.translation.width / k)
                            f.offsetY = base.offsetY + Double(g.translation.height / k)
                            framing = f.clamped(for: source, in: canvas)
                        }
                        .onEnded { _ in dragBase = nil }
                ),
                including: interactive ? .all : .none
            )
            .onTapGesture(perform: onTap)
            .animation(.easeInOut(duration: 0.25), value: showText)
        }
        .aspectRatio(canvas.width / canvas.height, contentMode: .fit)
    }

    /// Hold the text, then drag it up or down.
    private func moveText(imageHeight: CGFloat, k: CGFloat) -> some Gesture {
        LongPressGesture(minimumDuration: 0.3)
            .onEnded { _ in
                movingText = true
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            }
            // Measured on the whole screen, not on the text itself: the text moves under your
            // finger, so measuring on it made the position wobble.
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
            .onChanged { value in
                guard case .second(true, let drag?) = value else { return }
                let base = textBase ?? top
                if textBase == nil { textBase = base }
                let lowest = Double(canvas.height - imageHeight + ClipRenderer.textPad - 40)
                let highest = Double(ClipRenderer.textPad + 40)
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) {
                    liveTop = min(max(base + Double(drag.translation.height / k), highest), lowest)
                }
            }
            .onEnded { _ in
                if let liveTop { textTop?.wrappedValue = liveTop }
                liveTop = nil
                textBase = nil
                movingText = false
            }
    }
}

/// More on-screen text or a caption line in the preview.
struct PreviewOverlay: Identifiable {
    let id: String
    let text: TimedText
    /// It's on at the playhead's moment.
    var visible: Bool
    /// Hold and drag to move it (output pixels from the top); nil = it stays put.
    var move: ((Double) -> Void)? = nil
}

/// One piece of extra text, drawn like the export, with hold-and-drag to move it up or down.
struct OverlayTextView: View {
    let overlay: PreviewOverlay
    let canvas: CGSize
    /// Screen points per output pixel.
    let k: CGFloat
    @State private var moving = false
    @State private var base: Double?
    @State private var liveTop: Double?

    var body: some View {
        if overlay.visible || moving, let image = overlay.text.image {
            let top = liveTop ?? overlay.text.top
            let y = (CGFloat(top) - ClipRenderer.textPad + image.size.height / 2) * k
            ZStack {
                LinearGradient(stops: ClipRenderer.bandStops.map {
                    Gradient.Stop(color: Color(ClipRenderer.bandColor(for: overlay.text.color)).opacity($0.alpha), location: $0.location)
                }, startPoint: .top, endPoint: .bottom)
                    .frame(width: canvas.width * k, height: ClipRenderer.bandHeight(for: image.size.height) * k)
                    .position(x: canvas.width / 2 * k, y: y)
                    .allowsHitTesting(false)
                Image(uiImage: image)
                    .resizable()
                    .frame(width: image.size.width * k, height: image.size.height * k)
                    .scaleEffect(moving ? 1.06 : 1)
                    .background {
                        if moving {
                            RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        }
                    }
                    .contentShape(Rectangle())
                    .gesture(drag(imageHeight: image.size.height), including: overlay.move == nil ? .none : .all)
                    .position(x: canvas.width / 2 * k, y: y)
            }
            .transition(.opacity)
            .animation(.easeOut(duration: 0.15), value: moving)
        }
    }

    private func drag(imageHeight: CGFloat) -> some Gesture {
        LongPressGesture(minimumDuration: 0.3)
            .onEnded { _ in
                moving = true
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            }
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
            .onChanged { value in
                guard case .second(true, let d?) = value else { return }
                let b = base ?? overlay.text.top
                if base == nil { base = b }
                let lowest = Double(canvas.height - imageHeight + ClipRenderer.textPad - 40)
                let highest = Double(ClipRenderer.textPad + 40)
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { liveTop = min(max(b + Double(d.translation.height / k), highest), lowest) }
            }
            .onEnded { _ in
                if let liveTop { overlay.move?(liveTop) }
                liveTop = nil
                base = nil
                moving = false
            }
    }
}

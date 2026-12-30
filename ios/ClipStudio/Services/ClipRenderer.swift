import AVFoundation
import Photos
import QuartzCore
import Speech
import UIKit

/// Turns a suggestion into a finished 9:16 clip: trimmed, standard (non-HDR) color, text overlay, soft audio edges.
enum ClipRenderer {
    static let renderSize = CGSize(width: 1080, height: 1920)
    /// Carousel items: 4:5, the tallest shape Instagram accepts for a carousel.
    static let carouselSize = CGSize(width: 1080, height: 1350)
    /// On-screen text size in output pixels, and how long it stays up.
    static let textSize: CGFloat = 76
    static let textSeconds: Double = 6.0
    /// Where the text block starts from the top, and how wide it can be (output pixels).
    static let textTop: CGFloat = 300
    static let textMaxWidth: CGFloat = renderSize.width - 140
    /// Room around the text in its image.
    static let textPad: CGFloat = 28
    /// Captions for what's said: smaller, and low in the frame (above Instagram's buttons and caption).
    static let captionSize: CGFloat = 60
    static let captionTop: CGFloat = 1280
    private static let textCache = NSCache<NSString, UIImage>()

    /// The soft band behind the text: full width, a little taller than the text, fading out above and below.
    static func bandHeight(for textImageHeight: CGFloat) -> CGFloat { textImageHeight + 120 }
    static let bandStops: [(location: CGFloat, alpha: Double)] = [(0, 0), (0.3, 0.45), (0.7, 0.45), (1, 0)]
    /// Black behind light text; white behind dark text.
    static func bandColor(for text: UIColor) -> UIColor {
        var w: CGFloat = 1, a: CGFloat = 1
        text.getWhite(&w, alpha: &a)
        return w < 0.35 ? .white : .black
    }

    /// The on-screen text drawn as an image in output pixels: wrapped to the frame's width and, if it would
    /// take more than three lines, made a little smaller until it fits. The editor preview shows this same
    /// image, so what you see is what's exported.
    static func textImage(_ text: String, color: UIColor = .white, size startSize: CGFloat = textSize, maxLines: Int = 3) -> UIImage? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let key = "\(color.description)|\(startSize)|\(maxLines)|\(trimmed)" as NSString
        if let cached = textCache.object(forKey: key) { return cached }
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byWordWrapping
        var size = startSize
        var attributed = NSAttributedString()
        var bounds = CGRect.zero
        while true {
            let font = UIFont.systemFont(ofSize: size, weight: .semibold)
            attributed = NSAttributedString(string: trimmed, attributes: [
                .font: font, .foregroundColor: color, .paragraphStyle: para,
            ])
            bounds = attributed.boundingRect(with: CGSize(width: textMaxWidth, height: .greatestFiniteMagnitude),
                                             options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            if bounds.height <= font.lineHeight * CGFloat(maxLines) + 2 || size <= 40 { break }
            size -= 4
        }
        let canvas = CGSize(width: textMaxWidth + textPad * 2, height: ceil(bounds.height) + textPad * 2)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: canvas, format: format).image { _ in
            attributed.draw(with: CGRect(x: textPad, y: textPad, width: textMaxWidth, height: ceil(bounds.height) + 2),
                            options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        }
        textCache.setObject(image, forKey: key)
        return image
    }

    enum RenderError: LocalizedError {
        case cantRead, cantExport
        var errorDescription: String? {
            switch self {
            case .cantRead: return "Couldn't read that video. Try choosing it again."
            case .cantExport: return "Couldn't make the clip. Try again, or restart the app if it keeps happening."
            }
        }
    }

    static func render(source: URL, start: Double, end: Double, text: String, framing: Framing?,
                       textSeconds: Double = ClipRenderer.textSeconds, textColor: UIColor = .white,
                       textTop: Double = Double(ClipRenderer.textTop), canvas: CGSize = ClipRenderer.renderSize,
                       fades: Bool = true, textStart: Double = 0.3, extras: [TimedText] = [],
                       progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let asset = AVURLAsset(url: source)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else { throw RenderError.cantRead }
        let audioTrack = try await asset.loadTracks(withMediaType: .audio).first

        let range = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                end: CMTime(seconds: end, preferredTimescale: 600))
        let comp = AVMutableComposition()
        guard let compVideo = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw RenderError.cantRead }
        try compVideo.insertTimeRange(range, of: videoTrack, at: .zero)
        var compAudio: AVMutableCompositionTrack?
        if let audioTrack, let t = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try t.insertTimeRange(range, of: audioTrack, at: .zero)
            compAudio = t
        }

        // Place the footage in the vertical frame exactly as framed in the editor preview.
        let natural = try await videoTrack.load(.naturalSize)
        let preferred = try await videoTrack.load(.preferredTransform)
        let rect = CGRect(origin: .zero, size: natural).applying(preferred)
        let oriented = CGSize(width: abs(rect.width), height: abs(rect.height))
        let target = canvas
        let place = (framing ?? Framing.automatic(for: oriented, in: canvas)).clamped(for: oriented, in: canvas)
        let transform = place.transform(preferred: preferred, naturalSize: natural, in: canvas)

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: comp.duration)
        instruction.backgroundColor = UIColor.black.cgColor
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: compVideo)
        layer.setTransform(transform, at: .zero)
        instruction.layerInstructions = [layer]

        let video = AVMutableVideoComposition()
        video.renderSize = target
        video.frameDuration = CMTime(value: 1, timescale: 30)
        video.instructions = [instruction]
        // Standard dynamic range output: iPhone HDR footage gets tone-mapped by AVFoundation
        // instead of looking washed out (or orange) on Instagram.
        video.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        video.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        video.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        // Every piece of text with its times: the first on-screen text, then any more text and captions.
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var texts: [TimedText] = []
        if !trimmed.isEmpty {
            let s = min(max(0, textStart), max(0, end - start - 1))
            texts.append(TimedText(text: trimmed, color: textColor, top: textTop, start: s,
                                   end: max(s + 1.2, min(max(textSeconds, 1), end - start)), caption: false))
        }
        texts += extras
        if !texts.isEmpty {
            video.animationTool = overlay(texts, size: canvas)
        }

        // Short fades so the clip doesn't start or stop with a click.
        var mix: AVMutableAudioMix?
        if let compAudio, fades {
            let p = AVMutableAudioMixInputParameters(track: compAudio)
            let d = comp.duration
            let fadeIn = CMTime(seconds: 0.12, preferredTimescale: 600)
            let fadeOut = CMTime(seconds: 0.5, preferredTimescale: 600)
            p.setVolumeRamp(fromStartVolume: 0, toEndVolume: 1, timeRange: CMTimeRange(start: .zero, duration: fadeIn))
            p.setVolumeRamp(fromStartVolume: 1, toEndVolume: 0, timeRange: CMTimeRange(start: d - fadeOut, duration: fadeOut))
            let m = AVMutableAudioMix()
            m.inputParameters = [p]
            mix = m
        }

        // One pass: frames drawn (framing and text) and encoded straight to Instagram's format.
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("clip-\(UUID().uuidString.prefix(8)).mp4")
        do {
            let one = AVMutableVideoComposition()
            one.customVideoCompositorClass = FrameCompositor.self
            one.renderSize = target
            one.frameDuration = CMTime(value: 1, timescale: 30)
            one.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
            one.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
            one.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
            one.instructions = [FrameInstruction(
                timeRange: CMTimeRange(start: .zero, duration: comp.duration), trackID: compVideo.trackID,
                transform: transform, canvas: target,
                overlays: texts.compactMap { t in overlayImage(t, size: target).map { TimedOverlay(image: $0, text: t) } })]
            try await InstagramEncoder.encodeComposition(comp, video: one, videoTrack: compVideo, audioTrack: compAudio,
                                                         audioMix: mix, size: target,
                                                         bitrate: InstagramEncoder.bitrate(forDuration: end - start),
                                                         to: out, progress: progress)
            progress(1)
            return out
        } catch {
            // Fall back to the two-step way below (a separate copy first, then Instagram's format).
            try? FileManager.default.removeItem(at: out)
        }

        guard let session = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetHighestQuality) else { throw RenderError.cantExport }
        session.videoComposition = video
        session.audioMix = mix
        session.shouldOptimizeForNetworkUse = true
        let stage = FileManager.default.temporaryDirectory.appendingPathComponent("stage-\(UUID().uuidString.prefix(8)).mp4")

        let watcher = Task {
            for await state in session.states(updateInterval: 0.25) {
                if case .exporting(let p) = state { progress(p.fractionCompleted * 0.7) }
            }
        }
        try await session.export(to: stage, as: .mp4)
        watcher.cancel()
        defer { try? FileManager.default.removeItem(at: stage) }

        // Second pass: re-encode to Instagram's Reels spec at a sensible size.
        try await InstagramEncoder.encode(stage, to: out, bitrate: InstagramEncoder.bitrate(forDuration: end - start)) { p in
            progress(0.7 + p * 0.3)
        }
        progress(1)
        return out
    }

    /// A finished video imported as is: whole length, original shape and framing, no text, no fades.
    /// Only converted to standard color and Instagram's format (and scaled down if it's larger than Instagram allows).
    static func renderAsIs(source: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let asset = AVURLAsset(url: source)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else { throw RenderError.cantRead }
        let audioTrack = try await asset.loadTracks(withMediaType: .audio).first
        let duration = try await asset.load(.duration)
        let range = CMTimeRange(start: .zero, duration: duration)

        let comp = AVMutableComposition()
        guard let compVideo = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw RenderError.cantRead }
        try compVideo.insertTimeRange(range, of: videoTrack, at: .zero)
        if let audioTrack, let t = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try t.insertTimeRange(range, of: audioTrack, at: .zero)
        }

        let natural = try await videoTrack.load(.naturalSize)
        let preferred = try await videoTrack.load(.preferredTransform)
        let rect = CGRect(origin: .zero, size: natural).applying(preferred)
        let w = abs(rect.width), h = abs(rect.height)
        let maxWidth: CGFloat = h > w ? 1080 : 1920
        let scale = min(1, maxWidth / w)
        let even = { (v: CGFloat) -> CGFloat in CGFloat(Int((v * scale).rounded()) / 2 * 2) }
        let size = CGSize(width: even(w), height: even(h))
        let transform = preferred
            .concatenating(CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: comp.duration)
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: compVideo)
        layer.setTransform(transform, at: .zero)
        instruction.layerInstructions = [layer]
        let video = AVMutableVideoComposition()
        video.renderSize = size
        video.frameDuration = CMTime(value: 1, timescale: 30)
        video.instructions = [instruction]
        video.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        video.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        video.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2

        guard let session = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetHighestQuality) else { throw RenderError.cantExport }
        session.videoComposition = video
        let stage = FileManager.default.temporaryDirectory.appendingPathComponent("stage-\(UUID().uuidString.prefix(8)).mp4")
        let watcher = Task {
            for await state in session.states(updateInterval: 0.25) {
                if case .exporting(let p) = state { progress(p.fractionCompleted * 0.6) }
            }
        }
        try await session.export(to: stage, as: .mp4)
        watcher.cancel()
        defer { try? FileManager.default.removeItem(at: stage) }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("post-\(UUID().uuidString.prefix(8)).mp4")
        try await InstagramEncoder.encode(stage, to: out, bitrate: InstagramEncoder.bitrate(forDuration: duration.seconds)) { p in progress(0.6 + p * 0.4) }
        progress(1)
        return out
    }

    /// Photos for Instagram: JPEG, at most 1440 px wide, and within Instagram's allowed shapes
    /// (from 4:5 tall to 1.91:1 wide). Photos outside that get black bars instead of being cropped.
    static func instagramJPEG(from image: UIImage) -> Data? {
        let w = image.size.width, h = image.size.height
        guard w > 0, h > 0 else { return nil }
        let ratio = w / h
        var canvas = CGSize(width: w, height: h)
        if ratio < 0.8 { canvas.width = h * 0.8 }
        if ratio > 1.91 { canvas.height = w / 1.91 }
        let scale = min(1, 1440 / canvas.width)
        let out = CGSize(width: (canvas.width * scale).rounded(), height: (canvas.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let img = UIGraphicsImageRenderer(size: out, format: format).image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(origin: .zero, size: out))
            let dw = w * scale, dh = h * scale
            image.draw(in: CGRect(x: (out.width - dw) / 2, y: (out.height - dh) / 2, width: dw, height: dh))
        }
        return img.jpegData(compressionQuality: 0.9)
    }

    /// True if Instagram would need bars added to this photo.
    static func needsBars(_ image: UIImage) -> Bool {
        let r = image.size.width / max(1, image.size.height)
        return r < 0.8 || r > 1.91
    }

    /// Renders a suggestion with its trim, text and framing.
    static func render(clip: ClipSuggestion, analysis: VideoAnalysis, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        try await render(source: analysis.url, start: clip.start, end: clip.end, text: clip.onScreenText,
                         framing: clip.framing ?? Framing.automatic(for: analysis.sourceSize),
                         textSeconds: clip.textDuration, textColor: clip.textColorChoice.uiColor,
                         textTop: clip.textTopValue, textStart: clip.textStartValue,
                         extras: clip.timedExtras(), progress: progress)
    }

    /// The clip as a carousel's first item: 4:5, with its own carousel framing (or its Reels framing carried over).
    static func renderCarousel(clip: ClipSuggestion, analysis: VideoAnalysis, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        try await render(source: analysis.url, start: clip.start, end: clip.end, text: clip.onScreenText,
                         framing: clip.carouselFramingValue(source: analysis.sourceSize),
                         textSeconds: clip.textDuration, textColor: clip.textColorChoice.uiColor,
                         textTop: clip.carouselTextTop, canvas: carouselSize, textStart: clip.textStartValue,
                         extras: clip.timedExtras(canvas: carouselSize), progress: progress)
    }

    /// A photo in a carousel frame, exactly as framed in the editor. Full quality JPEG.
    static func framedPhoto(_ image: UIImage, framing: Framing?, canvas: CGSize = carouselSize) -> Data? {
        let source = image.size
        guard source.width > 0, source.height > 0 else { return nil }
        let place = (framing ?? Framing.automatic(for: source, in: canvas)).clamped(for: source, in: canvas)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let out = UIGraphicsImageRenderer(size: canvas, format: format).image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(origin: .zero, size: canvas))
            ctx.cgContext.interpolationQuality = .high
            image.draw(in: place.placedRect(for: source, in: canvas))
        }
        return out.jpegData(compressionQuality: 0.95)
    }

    /// The text and its soft band drawn over a transparent frame, where they sit in the video.
    static func overlayImage(_ text: String, color: UIColor, top: CGFloat, size: CGSize) -> CGImage? {
        overlayImage(TimedText(text: text, color: color, top: Double(top), start: 0, end: 1, caption: false), size: size)
    }

    static func overlayImage(_ text: TimedText, size: CGSize) -> CGImage? {
        guard let image = text.image else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let textFrame = CGRect(x: (size.width - image.size.width) / 2, y: CGFloat(text.top) - textPad,
                                   width: image.size.width, height: image.size.height)
            let h = bandHeight(for: image.size.height)
            let c = bandColor(for: text.color)
            let colors = bandStops.map { c.withAlphaComponent($0.alpha).cgColor } as CFArray
            if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: bandStops.map(\.location)) {
                ctx.cgContext.drawLinearGradient(g, start: CGPoint(x: 0, y: textFrame.midY - h / 2),
                                                 end: CGPoint(x: 0, y: textFrame.midY + h / 2), options: [])
            }
            image.draw(in: textFrame)
        }.cgImage
    }

    /// Each piece of text over a soft band, fading in and out at its own times (the fallback way of making a clip).
    private static func overlay(_ texts: [TimedText], size: CGSize = renderSize) -> AVVideoCompositionCoreAnimationTool {
        let parent = CALayer()
        parent.frame = CGRect(origin: .zero, size: size)
        let videoLayer = CALayer()
        videoLayer.frame = parent.frame
        parent.addSublayer(videoLayer)

        for t in texts {
            guard let image = t.image else { continue }
            // Video layers count y from the bottom.
            let group = CALayer()
            group.frame = parent.frame
            let textFrame = CGRect(x: (size.width - image.size.width) / 2,
                                   y: size.height - (CGFloat(t.top) - textPad) - image.size.height,
                                   width: image.size.width, height: image.size.height)
            let band = CAGradientLayer()
            let h = bandHeight(for: image.size.height)
            band.frame = CGRect(x: 0, y: textFrame.midY - h / 2, width: size.width, height: h)
            let c = bandColor(for: t.color)
            // Layer y runs bottom-up here, but the band is symmetric, so the order doesn't matter.
            band.colors = bandStops.map { c.withAlphaComponent($0.alpha).cgColor }
            band.locations = bandStops.map { NSNumber(value: Double($0.location)) }
            group.addSublayer(band)
            let label = CALayer()
            label.contents = image.cgImage
            label.frame = textFrame
            group.addSublayer(label)
            group.opacity = 0

            let total = max(0.2, t.end - t.start)
            let f = min(t.caption ? 0.1 : 0.5, total / 3)
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, 1, 1, 0]
            fade.keyTimes = [0, NSNumber(value: f / total), NSNumber(value: (total - f) / total), 1]
            fade.duration = total
            fade.beginTime = AVCoreAnimationBeginTimeAtZero + t.start
            fade.isRemovedOnCompletion = false
            fade.fillMode = .forwards
            group.add(fade, forKey: "fade")
            parent.addSublayer(group)
        }
        return AVVideoCompositionCoreAnimationTool(postProcessingAsVideoLayer: videoLayer, in: parent)
    }

    static func saveToPhotos(_ url: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw APIError(code: "photos_denied", message: "Clip Studio isn't allowed to save to Photos. Turn it on in Settings → Clip Studio → Photos.")
        }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.creationRequestForAssetFromVideo(atFileURL: url)
        }
    }
}

/// Captions for what's said in a clip, written on the phone by Apple's speech recognition.
enum SpeechCaptions {
    enum CaptionError: LocalizedError {
        case notAllowed, unavailable, nothingHeard
        var errorDescription: String? {
            switch self {
            case .notAllowed: return "Clip Studio needs Speech Recognition to write captions. Allow it in Settings → Clip Studio."
            case .unavailable: return "Speech recognition isn't available right now. Try again in a moment."
            case .nothingHeard: return "No words were heard in this clip."
            }
        }
    }

    /// Lines of captions for the stretch `start`–`end` of the video, with times in the original video.
    static func make(url: URL, start: Double, end: Double) async throws -> [CaptionLine] {
        let status: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) }
        }
        guard status == .authorized else { throw CaptionError.notAllowed }
        guard let recognizer = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.isAvailable else { throw CaptionError.unavailable }

        // Just the clip's audio, as a small file.
        let asset = AVURLAsset(url: url)
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else { throw ClipRenderer.RenderError.cantRead }
        export.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                       end: CMTime(seconds: end, preferredTimescale: 600))
        let audio = FileManager.default.temporaryDirectory.appendingPathComponent("speech-\(UUID().uuidString.prefix(8)).m4a")
        try await export.export(to: audio, as: .m4a)
        defer { try? FileManager.default.removeItem(at: audio) }

        let request = SFSpeechURLRecognitionRequest(url: audio)
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        // On the phone when it can (private, and no one-minute limit).
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }

        let segments: [SFTranscriptionSegment] = try await withCheckedThrowingContinuation { c in
            let once = OnceBox()
            let task = recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    if once.take() { c.resume(returning: result.bestTranscription.segments) }
                } else if error != nil {
                    // "No speech detected" comes back as an error.
                    if once.take() { c.resume(returning: []) }
                }
            }
            once.task = task
        }
        let lines = group(segments.map { (text: $0.substring, start: $0.timestamp, end: $0.timestamp + $0.duration) })
        guard !lines.isEmpty else { throw CaptionError.nothingHeard }
        return lines.map { CaptionLine(text: $0.text, start: $0.start + start, end: $0.end + start) }
    }

    /// Words into short lines that are easy to read: up to about 32 characters and 3 seconds,
    /// breaking at pauses and at the end of sentences.
    static func group(_ words: [(text: String, start: Double, end: Double)]) -> [(text: String, start: Double, end: Double)] {
        var out: [(text: String, start: Double, end: Double)] = []
        var cur: (text: String, start: Double, end: Double)?
        for w in words {
            let word = w.text.trimmingCharacters(in: .whitespaces)
            guard !word.isEmpty else { continue }
            if var c = cur {
                let joined = c.text + " " + word
                let pause = w.start - c.end
                let sentenceEnded = c.text.last.map { ".?!".contains($0) } ?? false
                if joined.count > 32 || pause > 0.7 || w.end - c.start > 3.0 || sentenceEnded {
                    out.append(c)
                    cur = (word, w.start, w.end)
                } else {
                    c.text = joined
                    c.end = w.end
                    cur = c
                }
            } else {
                cur = (word, w.start, w.end)
            }
        }
        if let cur { out.append(cur) }
        // Hold each line a moment after the last word, without running into the next one.
        for i in out.indices {
            let next = i + 1 < out.count ? out[i + 1].start : .greatestFiniteMagnitude
            out[i].end = min(out[i].end + 0.4, next)
        }
        return out
    }

    /// Resumes a continuation only once, and keeps the recognition task alive until then.
    private final class OnceBox: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        var task: SFSpeechRecognitionTask?
        func take() -> Bool {
            lock.lock(); defer { lock.unlock() }
            if done { return false }
            done = true
            return true
        }
    }
}

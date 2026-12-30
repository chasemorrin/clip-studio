import AVFoundation
import CoreImage

/// Encodes clips to Instagram's spec: H.264 High, BT.709 SDR, AAC 128 kbps 48 kHz stereo, moov atom
/// at the front. As much quality as the upload allows: up to 20 Mbps (Instagram takes up to 25),
/// lower for long videos so the file stays under the 95 MB upload limit.
enum InstagramEncoder {
    static let videoBitrate = 20_000_000

    /// Up to 20 Mbps; lower for long videos so the file stays under the 95 MB upload limit.
    static func bitrate(forDuration seconds: Double) -> Int {
        let budget = 88.0 * 1024 * 1024 * 8 / max(1, seconds) - 128_000
        return Int(max(2_000_000, min(Double(videoBitrate), budget)))
    }

    enum EncodeError: LocalizedError {
        case noVideo, failed(String)
        var errorDescription: String? {
            switch self {
            case .noVideo: return "The clip has no video."
            case .failed(let why): return "Couldn't prepare the clip for Instagram: \(why)"
            }
        }
    }

    private final class Done: @unchecked Sendable { var value = false }

    static func encode(_ input: URL, to output: URL, bitrate: Int? = nil, progress: @escaping @Sendable (Double) -> Void) async throws {
        let asset = AVURLAsset(url: input)
        let rawDuration = try await asset.load(.duration).seconds
        let duration = max(0.1, rawDuration)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else { throw EncodeError.noVideo }
        let audioTrack = try await asset.loadTracks(withMediaType: .audio).first
        let size = try await videoTrack.load(.naturalSize)

        let reader = try AVAssetReader(asset: asset)
        let videoOut = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        videoOut.alwaysCopiesSampleData = false
        reader.add(videoOut)
        var audioOut: AVAssetReaderTrackOutput?
        if let audioTrack {
            let o = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ])
            o.alwaysCopiesSampleData = false
            reader.add(o)
            audioOut = o
        }

        try? FileManager.default.removeItem(at: output)
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate ?? self.bitrate(forDuration: duration),
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoMaxKeyFrameIntervalKey: 60,
                AVVideoExpectedSourceFrameRateKey: 30,
            ],
        ])
        videoIn.expectsMediaDataInRealTime = false
        writer.add(videoIn)
        var audioIn: AVAssetWriterInput?
        if audioOut != nil {
            let i = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 128_000,
            ])
            i.expectsMediaDataInRealTime = false
            writer.add(i)
            audioIn = i
        }

        guard reader.startReading() else { throw EncodeError.failed(reader.error?.localizedDescription ?? "couldn't read it") }
        guard writer.startWriting() else { throw EncodeError.failed(writer.error?.localizedDescription ?? "couldn't write it") }
        writer.startSession(atSourceTime: .zero)

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let group = DispatchGroup()
            func pump(_ input: AVAssetWriterInput, _ output: AVAssetReaderTrackOutput, label: String, reportsProgress: Bool) {
                let done = Done()
                group.enter()
                input.requestMediaDataWhenReady(on: DispatchQueue(label: label)) {
                    guard !done.value else { return }
                    while input.isReadyForMoreMediaData {
                        guard reader.status == .reading, let buffer = output.copyNextSampleBuffer() else {
                            input.markAsFinished()
                            done.value = true
                            group.leave()
                            return
                        }
                        if reportsProgress {
                            progress(min(1, CMSampleBufferGetPresentationTimeStamp(buffer).seconds / duration))
                        }
                        if !input.append(buffer) {
                            reader.cancelReading()
                            input.markAsFinished()
                            done.value = true
                            group.leave()
                            return
                        }
                    }
                }
            }
            pump(videoIn, videoOut, label: "clipstudio.encode.video", reportsProgress: true)
            if let audioIn, let audioOut { pump(audioIn, audioOut, label: "clipstudio.encode.audio", reportsProgress: false) }
            group.notify(queue: .global()) { cont.resume() }
        }

        if reader.status == .failed || writer.status == .failed {
            writer.cancelWriting()
            throw EncodeError.failed(reader.error?.localizedDescription ?? writer.error?.localizedDescription ?? "unknown error")
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw EncodeError.failed(writer.error?.localizedDescription ?? "the file didn't finish")
        }
    }
}


// MARK: - One pass: framing, text and Instagram's format in a single encode

/// Draws each frame of a clip: the footage placed by its framing, then the on-screen text and its band
/// fading in and out. Used so a clip is encoded once, straight to Instagram's format (no in-between copy).
final class FrameInstruction: NSObject, AVVideoCompositionInstructionProtocol {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let trackID: CMPersistentTrackID
    /// Source pixels to the output frame, top-left origin (as AVFoundation's layer transforms).
    let transform: CGAffineTransform
    let canvas: CGSize
    /// Each piece of text (with its band) over the whole frame, and when it shows.
    let overlays: [(image: CIImage, text: TimedText)]

    init(timeRange: CMTimeRange, trackID: CMPersistentTrackID, transform: CGAffineTransform, canvas: CGSize,
         overlays: [TimedOverlay]) {
        self.timeRange = timeRange
        self.trackID = trackID
        self.requiredSourceTrackIDs = [NSNumber(value: trackID)]
        self.transform = transform
        self.canvas = canvas
        self.overlays = overlays.map { (image: CIImage(cgImage: $0.image), text: $0.text) }
    }
}

/// A piece of text drawn over the frame, with its times.
struct TimedOverlay {
    let image: CGImage
    let text: TimedText
}

final class FrameCompositor: NSObject, AVVideoCompositing {
    let sourcePixelBufferAttributes: [String: any Sendable]? = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    /// No color management: the frames are already standard range (the composition asks for BT.709).
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .cacheIntermediates: false])

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let instruction = request.videoCompositionInstruction as? FrameInstruction,
              let source = request.sourceFrame(byTrackID: instruction.trackID),
              let out = request.renderContext.newPixelBuffer() else {
            request.finish(with: NSError(domain: "ClipStudio", code: 1, userInfo: [NSLocalizedDescriptionKey: "Couldn't draw a frame."]))
            return
        }
        let canvas = instruction.canvas
        let sourceHeight = CGFloat(CVPixelBufferGetHeight(source))
        // Core Image counts y from the bottom: flip into top-left space, place, and flip back.
        let toTop = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: sourceHeight)
        let toBottom = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: canvas.height)
        let frameRect = CGRect(origin: .zero, size: canvas)
        var image = CIImage(cvPixelBuffer: source)
            .transformed(by: toTop.concatenating(instruction.transform).concatenating(toBottom), highQualityDownsample: true)
            .composited(over: CIImage(color: .black).cropped(to: frameRect))
        let t = request.compositionTime.seconds - instruction.timeRange.start.seconds
        for (overlay, text) in instruction.overlays {
            let alpha = text.alpha(at: t)
            if alpha > 0 {
                let faded = overlay.applyingFilter("CIColorMatrix", parameters: [
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(alpha)),
                    "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                    "inputRVector": CIVector(x: CGFloat(alpha), y: 0, z: 0, w: 0),
                    "inputGVector": CIVector(x: 0, y: CGFloat(alpha), z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: CGFloat(alpha), w: 0),
                ])
                image = faded.composited(over: image)
            }
        }
        context.render(image.cropped(to: frameRect), to: out)
        request.finish(withComposedVideoFrame: out)
    }
}

extension InstagramEncoder {
    /// Encodes a composition straight to Instagram's format, drawing each frame with `FrameCompositor`.
    static func encodeComposition(_ comp: AVComposition, video: AVVideoComposition, videoTrack: AVCompositionTrack,
                                  audioTrack: AVCompositionTrack?, audioMix: AVAudioMix?, size: CGSize, bitrate: Int,
                                  to output: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let duration = max(0.1, comp.duration.seconds)
        let reader = try AVAssetReader(asset: comp)
        let videoOut = AVAssetReaderVideoCompositionOutput(videoTracks: [videoTrack], videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        videoOut.videoComposition = video
        videoOut.alwaysCopiesSampleData = false
        reader.add(videoOut)
        var audioOut: AVAssetReaderAudioMixOutput?
        if let audioTrack {
            let o = AVAssetReaderAudioMixOutput(audioTracks: [audioTrack], audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ])
            o.audioMix = audioMix
            o.alwaysCopiesSampleData = false
            reader.add(o)
            audioOut = o
        }

        try? FileManager.default.removeItem(at: output)
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoMaxKeyFrameIntervalKey: 60,
                AVVideoExpectedSourceFrameRateKey: 30,
            ],
        ])
        videoIn.expectsMediaDataInRealTime = false
        writer.add(videoIn)
        var audioIn: AVAssetWriterInput?
        if audioOut != nil {
            let i = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 128_000,
            ])
            i.expectsMediaDataInRealTime = false
            writer.add(i)
            audioIn = i
        }

        guard reader.startReading() else { throw EncodeError.failed(reader.error?.localizedDescription ?? "couldn't read it") }
        guard writer.startWriting() else { throw EncodeError.failed(writer.error?.localizedDescription ?? "couldn't write it") }
        writer.startSession(atSourceTime: .zero)

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let group = DispatchGroup()
            func pump(_ input: AVAssetWriterInput, _ output: AVAssetReaderOutput, label: String, reportsProgress: Bool) {
                let done = Done()
                group.enter()
                input.requestMediaDataWhenReady(on: DispatchQueue(label: label)) {
                    guard !done.value else { return }
                    while input.isReadyForMoreMediaData {
                        guard reader.status == .reading, let buffer = output.copyNextSampleBuffer() else {
                            input.markAsFinished()
                            done.value = true
                            group.leave()
                            return
                        }
                        if reportsProgress {
                            progress(min(1, CMSampleBufferGetPresentationTimeStamp(buffer).seconds / duration))
                        }
                        if !input.append(buffer) {
                            reader.cancelReading()
                            input.markAsFinished()
                            done.value = true
                            group.leave()
                            return
                        }
                    }
                }
            }
            pump(videoIn, videoOut, label: "clipstudio.onepass.video", reportsProgress: true)
            if let audioIn, let audioOut { pump(audioIn, audioOut, label: "clipstudio.onepass.audio", reportsProgress: false) }
            group.notify(queue: .global()) { cont.resume() }
        }

        if reader.status == .failed || writer.status == .failed {
            writer.cancelWriting()
            throw EncodeError.failed(reader.error?.localizedDescription ?? writer.error?.localizedDescription ?? "unknown error")
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw EncodeError.failed(writer.error?.localizedDescription ?? "the file didn't finish")
        }
    }
}

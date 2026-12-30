import Foundation
import Photos
import AVFoundation

/// Everything needed to reopen a scheduled clip in the editor: which video in Photos it came from,
/// the trim, text and framing. Stored with the post on the server.
struct ClipPlan: Codable, Hashable {
    var kind = "clip"
    var assetId: String
    var start: Double
    var end: Double
    var title: String
    var onScreenText: String
    var caption: String
    var hashtags: [String]
    var why: String
    var zoom: Double?
    var offsetX: Double?
    var offsetY: Double?
    var textSeconds: Double?
    var textColor: String?
    var textTop: Double?
    var textStart: Double?
    var moreText: [TextOverlay]?
    var spokenCaptions: [CaptionLine]?
    var captionsOn: Bool?
    var captionsTop: Double?
    /// Its place in Your footage on this phone, which keeps a copy of videos that aren't in Photos.
    var projectId: String?

    init(clip: ClipSuggestion, assetId: String, projectId: UUID? = nil) {
        self.assetId = assetId
        self.projectId = projectId?.uuidString
        start = clip.start
        end = clip.end
        title = clip.title
        onScreenText = clip.onScreenText
        caption = clip.caption
        hashtags = clip.hashtags
        why = clip.why
        zoom = clip.framing?.zoom
        offsetX = clip.framing?.offsetX
        offsetY = clip.framing?.offsetY
        textSeconds = clip.textSeconds
        textColor = clip.textColor
        textTop = clip.textTop
        textStart = clip.textStart
        moreText = clip.moreText
        spokenCaptions = clip.spokenCaptions
        captionsOn = clip.captionsOn
        captionsTop = clip.captionsTop
    }

    /// The suggestion to put back in the editor.
    var suggestion: ClipSuggestion {
        var c = ClipSuggestion(start: start, end: end, title: title, why: why, onScreenText: onScreenText,
                               caption: caption, hashtags: hashtags)
        if let zoom { c.framing = Framing(zoom: zoom, offsetX: offsetX ?? 0, offsetY: offsetY ?? 0) }
        c.textSeconds = textSeconds
        c.textColor = textColor
        c.textTop = textTop
        c.textStart = textStart
        c.moreText = moreText
        c.spokenCaptions = spokenCaptions
        c.captionsOn = captionsOn
        c.captionsTop = captionsTop
        c.keep = true
        return c
    }

    /// The plan to store with a post: the clip's trim, text and framing, so it can always be edited again
    /// from its original footage (in Photos, Your footage, or the copy this phone keeps for the post).
    /// `offset`: where the file the clip was edited on starts in the original (its times are moved back to the original's).
    static func json(clip: ClipSuggestion, assetId: String?, projectId: UUID?, offset: Double = 0) -> [String: Any]? {
        return ClipPlan(clip: clip.shifted(by: offset), assetId: assetId ?? "", projectId: projectId).json
    }

    /// As a JSON object for the server.
    var json: [String: Any]? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    init?(json: Any?) {
        guard let dict = json as? [String: Any], dict["kind"] as? String == "clip",
              let data = try? JSONSerialization.data(withJSONObject: dict),
              let plan = try? JSONDecoder().decode(ClipPlan.self, from: data) else { return nil }
        self = plan
    }
}

enum SourceVideo {
    enum LoadError: LocalizedError {
        case noAccess, missing, unsupported
        var errorDescription: String? {
            switch self {
            case .noAccess: return "Clip Studio needs access to your photo library to reopen the original video. Allow it in Settings → Clip Studio → Photos."
            case .missing: return "The original video isn't in your photo library anymore. You can still change the title, caption and time."
            case .unsupported: return "That video can't be reopened (it may be a slow-motion or edited version). You can still change the title, caption and time."
            }
        }
    }

    /// Finds the original video in Photos (downloading it from iCloud if needed) and returns a file URL.
    static func load(assetId: String) async throws -> URL {
        var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined { status = await PHPhotoLibrary.requestAuthorization(for: .readWrite) }
        guard status == .authorized || status == .limited else { throw LoadError.noAccess }
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetId], options: nil).firstObject else { throw LoadError.missing }
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.version = .current
        return try await withCheckedThrowingContinuation { cont in
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, info in
                if let url = (avAsset as? AVURLAsset)?.url {
                    cont.resume(returning: url)
                } else if (info?[PHImageErrorKey] as? Error) != nil {
                    cont.resume(throwing: LoadError.missing)
                } else {
                    cont.resume(throwing: LoadError.unsupported)
                }
            }
        }
    }
}

/// The footage behind each scheduled clip, kept on this phone: the clip's stretch of the original with
/// 10 seconds to spare on each side, copied as is (no re-encoding, so no quality lost). Editing the
/// post again always starts from here when the video isn't in Photos or Your footage anymore, so
/// on-screen text, trim and framing can always be changed. Removed a few days after the post is up.
enum KeptFootage {
    private struct Entry: Codable { var file: String; var offset: Double; var savedAt: Date }
    static let margin = 10.0

    private static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("KeptFootage", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    private static var index: URL { folder.appendingPathComponent("index.json") }
    private static func load() -> [String: Entry] {
        guard let data = try? Data(contentsOf: index) else { return [:] }
        return (try? JSONDecoder().decode([String: Entry].self, from: data)) ?? [:]
    }
    private static func save(_ all: [String: Entry]) {
        if let data = try? JSONEncoder().encode(all) { try? data.write(to: index, options: .atomic) }
    }

    /// Keeps the stretch from `start` to `end` (seconds in `source`, which starts `sourceOffset` into the
    /// original) for a post, replacing what was kept for it before.
    static func keep(postID: String, source: URL, sourceOffset: Double = 0, start: Double, end: Double) async {
        let asset = AVURLAsset(url: source)
        guard let duration = try? await asset.load(.duration).seconds, duration.isFinite,
              let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else { return }
        let from = max(0, start - margin), to = min(duration, end + margin)
        guard to > from else { return }
        session.timeRange = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 600),
                                        end: CMTime(seconds: to, preferredTimescale: 600))
        let name = "\(postID)-\(UUID().uuidString.prefix(6)).mov"
        let dest = folder.appendingPathComponent(name)
        do { try await session.export(to: dest, as: .mov) } catch { return }
        var all = load()
        if let old = all[postID] { try? FileManager.default.removeItem(at: folder.appendingPathComponent(old.file)) }
        all[postID] = Entry(file: name, offset: sourceOffset + from, savedAt: Date())
        save(all)
    }

    /// The kept footage for a post, and where it starts in the original.
    static func find(postID: String) -> (url: URL, offset: Double)? {
        guard let e = load()[postID] else { return nil }
        let url = folder.appendingPathComponent(e.file)
        return FileManager.default.fileExists(atPath: url.path) ? (url, e.offset) : nil
    }

    /// Lets go of footage for posts that are gone or fully posted, a few days on.
    static func prune(keeping ids: Set<String>) {
        var all = load()
        let old = Date().addingTimeInterval(-3 * 86400)
        let gone = all.filter { !ids.contains($0.key) && $0.value.savedAt < old }
        guard !gone.isEmpty else { return }
        for (id, e) in gone {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(e.file))
            all.removeValue(forKey: id)
        }
        save(all)
    }
}

import Foundation
import UIKit

struct ClipSuggestion: Identifiable, Hashable {
    var id = UUID()
    var start: Double
    var end: Double
    var title: String
    var why: String
    var onScreenText: String
    var caption: String
    var hashtags: [String]
    var keep = false
    var fromClaude = true
    var framing: Framing? = nil   // nil until the editor sets it up
    var renderedURL: URL? = nil   // the finished clip, once made
    var scheduledFor: Date? = nil

    var length: Double { end - start }
    /// The Short's title on YouTube (the clip's title if empty).
    var youtubeTitle: String? = nil
    /// The Short's hashtags, if different from Instagram's (nil = the same).
    var youtubeHashtags: [String]? = nil
    /// Seconds into the clip for the Reel's cover frame (nil = Instagram picks).
    var coverSeconds: Double? = nil
    /// Photos or videos added after the clip to make a carousel (optional so older saved clips still load).
    var extras: [ExtraMedia]? = nil
    var carousel: [ExtraMedia] { extras ?? [] }
    /// How long the on-screen text stays up (nil = the usual 6 seconds, 0 = the whole clip).
    var textSeconds: Double? = nil
    /// The on-screen text's color (nil = white).
    var textColor: String? = nil
    /// Where the text sits, in output pixels from the top (nil = the usual spot near the top).
    var textTop: Double? = nil
    var textTopValue: Double { textTop ?? Double(ClipRenderer.textTop) }
    /// How the clip sits in a carousel's 4:5 frame (nil = its Reels framing carried over).
    var carouselFraming: Framing? = nil
    /// Where the text sits in the 4:5 frame (nil = the same spot as in the Reel, scaled).
    var carouselTextTopSet: Double? = nil
    /// When the on-screen text comes up, in seconds into the clip (nil = 0.3).
    var textStart: Double? = nil
    var textStartValue: Double { min(max(0, textStart ?? 0.3), max(0, length - 0.5)) }
    /// More on-screen text, each with its own times. Times are in the original video, so trimming keeps them in step.
    var moreText: [TextOverlay]? = nil
    /// Captions for what's said (times in the original video), and whether they show.
    var spokenCaptions: [CaptionLine]? = nil
    var captionsOn: Bool? = nil
    /// Where the captions sit, in output pixels from the top (nil = low in the frame).
    var captionsTop: Double? = nil
    var captionsTopValue: Double { captionsTop ?? Double(ClipRenderer.captionTop) }
    var showsCaptions: Bool { captionsOn == true && !(spokenCaptions ?? []).isEmpty }

    /// The same clip with every time moved (start, end, more text and captions), e.g. onto another copy of the video.
    func shifted(by d: Double) -> ClipSuggestion {
        var c = self
        c.start += d
        c.end += d
        c.moreText = moreText?.map { var t = $0; t.start += d; t.end += d; return t }
        c.spokenCaptions = spokenCaptions?.map { var l = $0; l.start += d; l.end += d; return l }
        return c
    }

    /// The more text and captions as they fall in this clip (seconds into it), sized for the frame.
    /// The first on-screen text isn't included: it has its own settings.
    func timedExtras(canvas: CGSize = ClipRenderer.renderSize) -> [TimedText] {
        let k = Double(canvas.height / ClipRenderer.renderSize.height)
        var out: [TimedText] = []
        for t in moreText ?? [] {
            let s = max(0, t.start - start), e = min(length, t.end - start)
            guard e - s >= 0.3, !t.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            out.append(TimedText(text: t.text, color: t.colorChoice.uiColor, top: t.topValue * k, start: s, end: e, caption: false))
        }
        if showsCaptions {
            for l in spokenCaptions ?? [] {
                let s = max(0, l.start - start), e = min(length, l.end - start)
                guard e - s >= 0.15, !l.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                out.append(TimedText(text: l.text, color: .white, top: captionsTopValue * k, start: s, end: e, caption: true))
            }
        }
        return out
    }

    func carouselFramingValue(source: CGSize) -> Framing {
        if let carouselFraming { return carouselFraming }
        let tall = framing ?? Framing.automatic(for: source)
        return tall.converted(for: source, from: Framing.canvas, to: Framing.carousel)
    }
    var carouselTextTop: Double {
        carouselTextTopSet ?? textTopValue * Double(Framing.carousel.height / Framing.canvas.height)
    }

    /// Seconds the text is shown in this clip.
    var textDuration: Double {
        let s = textSeconds ?? TextDefaults.seconds
        return s <= 0 ? length : min(s, length)
    }
    var textColorChoice: TextColorChoice { textColor.flatMap(TextColorChoice.init(rawValue:)) ?? TextDefaults.color }
}

/// Your defaults for on-screen text (Settings → On-screen text), used by clips you haven't changed.
enum TextDefaults {
    static let secondsKey = "defaultTextSeconds"
    static let colorKey = "defaultTextColor"
    static let secondsChoices: [Double] = [3, 4, 5, 6, 8, 10, 15]

    /// 0 means the whole clip.
    static var seconds: Double { UserDefaults.standard.object(forKey: secondsKey) as? Double ?? ClipRenderer.textSeconds }
    static var color: TextColorChoice {
        UserDefaults.standard.string(forKey: colorKey).flatMap(TextColorChoice.init(rawValue:)) ?? .white
    }
}


/// Colors for the on-screen text.
enum TextColorChoice: String, CaseIterable, Identifiable {
    case white, black, gold, yellow, orange, red, pink, purple, blue, green

    var id: String { rawValue }
    var name: String { rawValue.capitalized }
    var uiColor: UIColor {
        switch self {
        case .white: return .white
        case .black: return .black
        case .gold: return UIColor(red: 0.85, green: 0.68, blue: 0.32, alpha: 1)
        case .yellow: return UIColor(red: 1.0, green: 0.86, blue: 0.2, alpha: 1)
        case .orange: return UIColor(red: 1.0, green: 0.58, blue: 0.2, alpha: 1)
        case .red: return UIColor(red: 1.0, green: 0.32, blue: 0.3, alpha: 1)
        case .pink: return UIColor(red: 1.0, green: 0.5, blue: 0.72, alpha: 1)
        case .purple: return UIColor(red: 0.72, green: 0.55, blue: 1.0, alpha: 1)
        case .blue: return UIColor(red: 0.4, green: 0.72, blue: 1.0, alpha: 1)
        case .green: return UIColor(red: 0.45, green: 0.88, blue: 0.5, alpha: 1)
        }
    }
}

/// Saved with the project so its clips come back after leaving the screen. The exported file
/// (renderedURL) lives in a temporary folder, so it isn't saved; it's made again when needed.
extension ClipSuggestion: Codable {
    enum CodingKeys: String, CodingKey {
        case id, start, end, title, why, onScreenText, caption, hashtags, keep, fromClaude, framing, scheduledFor, youtubeTitle, youtubeHashtags, extras, textSeconds, textColor, textTop, carouselFraming, carouselTextTopSet, coverSeconds
        case textStart, moreText, spokenCaptions, captionsOn, captionsTop
    }
}

/// Another on-screen text, shown between its own start and end (seconds in the original video).
struct TextOverlay: Codable, Hashable, Identifiable {
    var id = UUID()
    var text = ""
    var start: Double
    var end: Double
    var color: String? = nil
    /// Output pixels from the top (nil = a little below the first text's usual spot).
    var top: Double? = nil
    var colorChoice: TextColorChoice { color.flatMap(TextColorChoice.init(rawValue:)) ?? TextDefaults.color }
    var topValue: Double { top ?? Double(ClipRenderer.textTop + 230) }
}

/// One line of captions for what's said (seconds in the original video).
struct CaptionLine: Codable, Hashable, Identifiable {
    var id = UUID()
    var text: String
    var start: Double
    var end: Double
}

/// A piece of text over the video, in seconds into the clip: more on-screen text, or a caption line.
struct TimedText: Hashable {
    var text: String
    var color: UIColor
    var top: Double
    var start: Double
    var end: Double
    /// Caption style: smaller, quick to come and go.
    var caption: Bool

    var image: UIImage? {
        caption ? ClipRenderer.textImage(text, color: color, size: ClipRenderer.captionSize, maxLines: 2)
                : ClipRenderer.textImage(text, color: color)
    }
    /// Its opacity at a moment: a 0.5 s fade in and out (0.1 s for captions).
    func alpha(at t: Double) -> Double {
        if t < start || t > end { return 0 }
        let f = min(caption ? 0.1 : 0.5, (end - start) / 3)
        guard f > 0 else { return 1 }
        return min(1, (t - start) / f, (end - t) / f)
    }
}

func timecode(_ t: Double, tenths: Bool = false) -> String {
    let t = max(0, t)
    let m = Int(t) / 60
    let s = t - Double(m * 60)
    return tenths ? String(format: "%d:%04.1f", m, s) : String(format: "%d:%02d", m, Int(s))
}

/// Asks Claude to pick clips, using what the phone measured plus a handful of frames.
enum ClipSuggester {
    static func suggest(_ a: VideoAnalysis) async throws -> [ClipSuggestion] {
        let system = """
        You are the video editor for a jazz pianist's Instagram. You pick the strongest short clips from longer performance footage.

        About him, in his words: "\(Config.profile)"
        \(IdeaLink.brief.map { "\nThis post is for an idea he planned. Pick the clips that fit it best, and write captions for it:\n\($0)\n" } ?? "")\(PerformanceNotes.promptSection)
        How to pick and cut (learned from his feedback):
        - Start and end every clip on one of the listed breath times (quiet dips between phrases) whenever possible. Never cut mid-phrase.
        - Phone audio is compressed, so loudness alone won't show the climax. Use musical activity, the camera sections, and what the frames show (a piano solo close-up, dancers, the full band).
        - Favor moments that feature him at the piano, strong band interplay, builds, and endings that land. A clip that ends on the final hit of a tune is great.
        - Each clip 15–60 seconds, ideally 20–35. Suggest 3 to 6 clips that don't overlap much.
        - On-screen text: minimal and lowercase, like "piano solo, live" or "the trio, with dancers". Use an empty string if the music should speak for itself.
        - Captions: short and human, in the style of Danilo Pérez or Sullivan Fortner. Use [brackets] for anything you can't know, like the tune, venue, date or band members. Never invent names or places.

        - Hashtags: \(DefaultHashtags.list.isEmpty ? "pick 8–12 that fit the clip." : "his usual hashtags are \(DefaultHashtags.format(DefaultHashtags.list)). Keep the ones that fit this clip and add a few specific to it (instrument, style, setting), 8–12 in all.")

        Reply with only JSON, no other text:
        {"clips":[{"start":seconds,"end":seconds,"title":"short name for the moment","why":"one sentence on why it works","onScreenText":"","caption":"","hashtags":["8–12 tags without #"]}]}
        """

        var content: [[String: Any]] = []
        for f in pickFrames(a) {
            guard let jpeg = UIImage(cgImage: f.image).jpegData(compressionQuality: 0.6) else { continue }
            content.append(["type": "text", "text": "Frame at \(timecode(f.time)) (\(Int(f.time))s):"])
            content.append(["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()]])
        }
        content.append(["type": "text", "text": describe(a)])

        let text = try await APIClient.shared.askClaude(system: system, content: content, maxTokens: 3000)
        let clips = parse(text, analysis: a)
        if clips.isEmpty { throw APIError(code: "bad_answer", message: "Claude's answer didn't include any clips. Try again.") }
        return clips
    }

    /// Up to 16 frames: the start of every camera section, then evenly spaced extras.
    private static func pickFrames(_ a: VideoAnalysis) -> [VideoAnalysis.Frame] {
        guard !a.frames.isEmpty else { return [] }
        var chosen: [VideoAnalysis.Frame] = []
        func add(near t: Double) {
            guard let f = a.frames.min(by: { abs($0.time - t) < abs($1.time - t) }),
                  !chosen.contains(where: { abs($0.time - f.time) < 3 }) else { return }
            chosen.append(f)
        }
        for s in a.sections.prefix(10) { add(near: s.lowerBound + min(3, (s.upperBound - s.lowerBound) / 2)) }
        let target = 16
        var i = 0
        while chosen.count < target && i < target * 2 {
            add(near: a.duration * (Double(i) + 0.5) / Double(target))
            i += 1
        }
        return chosen.sorted { $0.time < $1.time }
    }

    private static func describe(_ a: VideoAnalysis) -> String {
        var s = "Video length: \(timecode(a.duration)) (\(Int(a.duration))s). \(a.isPortrait ? "Filmed vertically." : "Filmed horizontally.")\n"
        s += "Camera sections (seconds): " + a.sections.map { "\(Int($0.lowerBound))–\(Int($0.upperBound))" }.joined(separator: ", ") + "\n"
        s += "Breaths, good cut points (seconds): " + a.breaths.map { String(format: "%.1f", $0) }.joined(separator: ", ") + "\n"
        s += "Audio every 2 seconds: time s | loudness dB | activity 0-100 | noisiness 0-100 (high noisiness with low activity can mean applause or crowd)\n"
        let per = Int(2 / a.hop)
        var i = 0
        while i < a.loudness.count {
            let r = i..<min(a.loudness.count, i + per)
            let db = r.map { a.loudness[$0] }.reduce(0, +) / Float(r.count)
            let act = r.map { a.activity[$0] }.reduce(0, +) / Float(r.count)
            let noi = r.map { a.noisiness[$0] }.reduce(0, +) / Float(r.count)
            s += "\(Int(Double(i) * a.hop)) | \(Int(db.rounded())) | \(Int((act * 100).rounded())) | \(Int((noi * 100).rounded()))\n"
            i += per
        }
        return s
    }

    private static func parse(_ text: String, analysis a: VideoAnalysis) -> [ClipSuggestion] {
        guard let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"),
              let data = String(text[open...close]).data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = obj["clips"] as? [[String: Any]] else { return [] }
        return list.compactMap { c in
            guard var start = (c["start"] as? NSNumber)?.doubleValue, var end = (c["end"] as? NSNumber)?.doubleValue else { return nil }
            start = a.nearestBreath(to: start) ?? start
            end = a.nearestBreath(to: end) ?? end
            start = max(0, min(start, a.duration - 5))
            end = min(a.duration, max(end, start + 8))
            if end - start > 90 { end = start + 90 }
            return ClipSuggestion(start: start, end: end,
                                  title: c["title"] as? String ?? "Clip",
                                  why: c["why"] as? String ?? "",
                                  onScreenText: c["onScreenText"] as? String ?? "",
                                  caption: c["caption"] as? String ?? "",
                                  hashtags: hashtags(c["hashtags"]))
        }
        .sorted { $0.start < $1.start }
    }

    /// Claude's hashtags, or your defaults if it didn't give any.
    private static func hashtags(_ value: Any?) -> [String] {
        let tags = DefaultHashtags.parse((value as? [String] ?? []).joined(separator: " "))
        return tags.isEmpty ? DefaultHashtags.list : tags
    }

    /// Used when Claude can't be reached: the busiest stretches, cut on breaths.
    static func fallback(_ a: VideoAnalysis) -> [ClipSuggestion] {
        let starts = [0.0] + a.breaths
        var scored: [(Double, Double, Double)] = []
        for s in starts {
            guard let e = a.breaths.first(where: { $0 - s >= 20 && $0 - s <= 40 }) ?? (s + 30 <= a.duration ? s + 30 : nil) else { continue }
            let lo = Int(s / a.hop), hi = min(a.activity.count, Int(e / a.hop))
            guard hi > lo else { continue }
            let score = (lo..<hi).map { Double(a.activity[$0]) }.reduce(0, +) / Double(hi - lo)
            scored.append((s, e, score))
        }
        var picks: [(Double, Double, Double)] = []
        for c in scored.sorted(by: { $0.2 > $1.2 }) where picks.count < 4 {
            if picks.allSatisfy({ c.1 <= $0.0 || c.0 >= $0.1 }) { picks.append(c) }
        }
        return picks.sorted { $0.0 < $1.0 }.enumerated().map { i, p in
            ClipSuggestion(start: p.0, end: p.1, title: "Busy stretch \(i + 1)", why: "One of the most active passages, cut on breaths.",
                           onScreenText: "", caption: "[Tune], live at [venue].", hashtags: DefaultHashtags.list, fromClaude: false)
        }
    }
}

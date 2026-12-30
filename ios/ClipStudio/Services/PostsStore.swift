import AuthenticationServices
import Foundation
import SwiftUI
import UIKit
import WidgetKit

struct MediaRef: Hashable {
    let key: String
    let type: String
    var isVideo: Bool { type == "video" }
}

/// A post on the server's calendar.
struct Post: Identifiable, Hashable {
    let id: String
    var title: String
    var caption: String
    var notes: String = ""
    var pillar: String = ""
    var createdAt: Date?
    var date: String
    var status: String
    var format: String
    var publishAt: Date?
    var postState: String?
    var postError: String?
    var permalink: URL?
    /// What posts on Instagram, in order.
    var media: [MediaRef] = []
    /// A carousel's clip at full height, for YouTube only.
    var youtubeMedia: MediaRef?
    /// A Reel's cover frame, in milliseconds into the video (nil = Instagram picks).
    var coverMs: Int?
    var isCarousel: Bool { media.count > 1 }
    /// Posted to Instagram / YouTube right away as a separate copy (that post's id), while this one
    /// stays scheduled for the rest.
    var instagramSentTo: String?
    var youtubeSentTo: String?
    /// This post is such a copy, of the post with this id.
    var copyOf: String?
    /// Posted straight in Instagram or YouTube, not with Clip Studio ("instagram" / "youtube"):
    /// only in Results, never on the calendar.
    var importedFrom: String?
    /// Instagram usernames invited as collaborators (up to 3), and why they were left off if Instagram refused.
    var collaborators: [String] = []
    var collaboratorsNote: String?
    /// Boosted with an ad (its views and follows are partly paid). boostedBy: "you" or "instagram".
    var boosted = false
    var boostedBy: String?
    var plan: ClipPlan?
    var youtube = YouTubeStatus()

    /// YouTube Shorts posting, tracked separately from Instagram.
    struct YouTubeStatus: Hashable {
        enum State { case off, scheduled, uploading, posted, failed }
        var state: State = .off
        var title: String?
        var privacy: String?
        var error: String?
        var url: URL?

        init() {}
        init(_ d: [String: Any]?) {
            guard let d else { return }
            switch d["state"] as? String {
            case "queued": state = .scheduled
            case "uploading": state = .uploading
            case "posted": state = .posted
            case "failed": state = .failed
            default: state = .off
            }
            title = d["title"] as? String
            description = d["description"] as? String
            privacy = d["privacy"] as? String
            error = d["error"] as? String
            url = (d["url"] as? String).flatMap(URL.init(string:))
        }

        var isOn: Bool { state != .off }
        /// Still has work to do (or failed and could be retried).
        var isPending: Bool { state == .scheduled || state == .uploading || state == .failed }
        /// The Short's description, if it differs from the Instagram caption.
        var description: String?
    }

    init?(_ d: [String: Any]) {
        guard let id = d["id"] as? String else { return nil }
        self.id = id
        title = d["title"] as? String ?? ""
        caption = d["caption"] as? String ?? ""
        notes = d["notes"] as? String ?? ""
        pillar = d["pillar"] as? String ?? ""
        createdAt = (d["createdAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        date = d["date"] as? String ?? ""
        status = d["status"] as? String ?? "idea"
        format = d["format"] as? String ?? "reel"
        publishAt = (d["publishAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        postState = d["postState"] as? String
        postError = d["postError"] as? String
        permalink = (d["permalink"] as? String).flatMap(URL.init(string:))
        let all = (d["media"] as? [[String: Any]] ?? []).compactMap { m in
            (m["key"] as? String).map { MediaRef(key: $0, type: m["type"] as? String ?? "video") }
        }
        media = all.filter { $0.type != "youtube" }
        youtubeMedia = all.first { $0.type == "youtube" }
        coverMs = (d["coverMs"] as? NSNumber)?.intValue
        instagramSentTo = d["instagramSentTo"] as? String
        youtubeSentTo = d["youtubeSentTo"] as? String
        copyOf = d["copyOf"] as? String
        importedFrom = d["importedFrom"] as? String
        collaborators = d["collaborators"] as? [String] ?? []
        collaboratorsNote = d["collaboratorsNote"] as? String
        boosted = d["boosted"] as? Bool ?? false
        boostedBy = d["boostedBy"] as? String
        plan = ClipPlan(json: d["plan"])
        youtube = YouTubeStatus(d["youtube"] as? [String: Any])
    }

    enum State { case scheduled, posting, posted, failed, notAutoPosting }

    var state: State {
        switch postState {
        case "queued": return .scheduled
        case "children", "publishing": return .posting
        case "posted": return .posted
        case "failed": return .failed
        default: return status == "posted" ? .posted : .notAutoPosting
        }
    }

    /// Everything that was going to post has posted (Instagram and, if it's on, YouTube).
    var isFullyPosted: Bool {
        switch state {
        case .posted: return !youtube.isPending
        case .notAutoPosting: return youtube.state == .posted
        default: return false
        }
    }

    var isEditable: Bool { !isFullyPosted && state != .posting && youtube.state != .uploading }

    var hasVideo: Bool { media.contains(where: \.isVideo) }

    /// Still just an idea (from the Ideas tab, no media yet). It can sit on the calendar as a plan.
    var isIdea: Bool { pillar == "idea" && media.isEmpty }

    /// Something failed on either platform and can be retried.
    var canRetry: Bool { state == .failed || youtube.state == .failed }
}

/// Your posting days and time, chosen in Settings.
enum PostingSchedule {
    /// Calendar weekday numbers: 1 = Sunday … 7 = Saturday. Default Mon, Wed, Fri.
    static var days: Set<Int> {
        get {
            let raw = UserDefaults.standard.string(forKey: "postDays") ?? "2,4,6"
            return Set(raw.split(separator: ",").compactMap { Int($0) })
        }
        set { UserDefaults.standard.set(newValue.sorted().map(String.init).joined(separator: ","), forKey: "postDays") }
    }

    /// Minutes after midnight. Default 6:30 PM.
    static var minutes: Int {
        get { UserDefaults.standard.object(forKey: "postMinutes") as? Int ?? 18 * 60 + 30 }
        set { UserDefaults.standard.set(newValue, forKey: "postMinutes") }
    }

    /// The next `count` posting slots on days that don't already have a scheduled post.
    static func nextSlots(_ count: Int, taken: Set<String>, after start: Date = Date()) -> [Date] {
        let cal = Calendar.current
        let days = self.days.isEmpty ? Set([2, 4, 6]) : self.days
        var slots: [Date] = []
        var takenDays = taken
        var day = cal.startOfDay(for: start)
        for _ in 0..<400 where slots.count < count {
            if days.contains(cal.component(.weekday, from: day)),
               let slot = cal.date(byAdding: .minute, value: minutes, to: day),
               slot > start.addingTimeInterval(10 * 60),
               !takenDays.contains(dayKey(slot)) {
                slots.append(slot)
                takenDays.insert(dayKey(slot))
            }
            day = cal.date(byAdding: .day, value: 1, to: day)!
        }
        return slots
    }

    /// Your usual posting time on `day`; an hour from now if that time has already passed today.
    static func time(on day: Date) -> Date {
        let cal = Calendar.current
        let t = cal.date(byAdding: .minute, value: minutes, to: cal.startOfDay(for: day)) ?? day
        return t > Date().addingTimeInterval(10 * 60) ? t : Date().addingTimeInterval(3600)
    }

    static func dayKey(_ date: Date) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
}

@MainActor
final class PostsStore: ObservableObject {
    /// Posts made in Clip Studio (the calendar, ideas, everything you schedule).
    @Published private(set) var posts: [Post] = []
    /// Posts made straight in Instagram or YouTube, for Results only.
    @Published private(set) var imported: [Post] = []
    /// Both, for Results.
    var allPosts: [Post] { posts + imported }
    @Published var loading = false
    @Published var error: String?

    /// Ideas (including ones planned on the calendar), newest first.
    var ideas: [Post] {
        posts.filter { $0.publishAt == nil || $0.isIdea }
            .sorted { ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast) }
    }

    @discardableResult
    func createIdea(title: String, notes: String, caption: String = "", format: String = "reel",
                    publishAt: Date? = nil) async throws -> String {
        var body: [String: Any] = [
            "title": String(title.prefix(300)), "notes": notes, "caption": caption,
            "format": format, "status": "idea", "pillar": "idea",
        ]
        if let publishAt { body["publishAt"] = Int(publishAt.timeIntervalSince1970) }
        let r = try await APIClient.shared.request("POST", "v1/items", json: body)
        await refresh()
        return (r["item"] as? [String: Any])?["id"] as? String ?? ""
    }

    func updateIdea(_ idea: Post, title: String, notes: String, caption: String, format: String, status: String,
                    publishAt: Date?) async throws {
        try await APIClient.shared.request("PATCH", "v1/items/\(idea.id)", json: [
            "title": title, "notes": notes, "caption": caption, "format": format, "status": status,
            "publishAt": publishAt.map { $0.timeIntervalSince1970 as Any } ?? NSNull(),
        ])
        await refresh()
    }

    var upcoming: [Post] {
        posts.filter { $0.publishAt != nil && !$0.isFullyPosted }.sorted { ($0.publishAt ?? .distantFuture) < ($1.publishAt ?? .distantFuture) }
    }

    var recentlyPosted: [Post] {
        posts.filter { $0.isFullyPosted && $0.publishAt != nil }.sorted { ($0.publishAt ?? .distantPast) > ($1.publishAt ?? .distantPast) }
    }

    /// Days that already have something scheduled (so new clips go to open days).
    var takenDays: Set<String> {
        Set(posts.filter { !$0.isFullyPosted && $0.publishAt != nil }.compactMap { $0.publishAt.map(PostingSchedule.dayKey) })
    }

    func refresh() async {
        loading = true
        defer { loading = false }
        do {
            let r = try await APIClient.shared.request("GET", "v1/items")
            let all = (r["items"] as? [[String: Any]] ?? []).compactMap(Post.init)
            posts = all.filter { $0.importedFrom == nil }
            imported = all.filter { $0.importedFrom != nil }
            error = nil
            // For the "Posting…" bar at the top of every screen.
            let going = posts.flatMap { p -> [String] in
                let name = p.title.isEmpty ? "Post" : p.title
                var out: [String] = []
                if p.state == .posting { out.append("\(name) to Instagram") }
                if p.youtube.state == .uploading { out.append("\(name) to YouTube") }
                return out
            }
            if PostingStatus.shared.lines != going { PostingStatus.shared.lines = going }
            if !posts.isEmpty {
                let keys = posts.flatMap { $0.media.map(\.key) + ($0.youtubeMedia.map { [$0.key] } ?? []) }
                CarouselOriginals.prune(keeping: Set(keys))
                KeptFootage.prune(keeping: Set(posts.filter { !$0.isFullyPosted }.map(\.id)))
            }
            updateWidget()
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Hands the home-screen widget the next posts.
    private func updateWidget() {
        let today = Calendar.current.startOfDay(for: Date())
        let next = upcoming.filter { ($0.publishAt ?? .distantPast) >= today }.prefix(10).map { p in
            UpcomingPost(id: p.id, title: p.title, date: p.publishAt ?? Date(), format: p.format,
                         autoPost: p.state == .scheduled || p.state == .posting || p.youtube.state == .scheduled || p.youtube.state == .uploading,
                         failed: p.state == .failed || p.youtube.state == .failed, made: !p.media.isEmpty)
        }
        // Today's posts that already went out stay on the widget (in green) until midnight.
        let postedToday = recentlyPosted.filter { p in p.publishAt.map { Calendar.current.isDateInToday($0) } ?? false }.map { p in
            UpcomingPost(id: p.id, title: p.title, date: p.publishAt ?? Date(), format: p.format,
                         autoPost: true, failed: false, posted: true)
        }
        let list = (postedToday + next).sorted { $0.date < $1.date }
        WidgetSync.saveLogin(server: Config.serverURL, token: APIClient.shared.token)
        if list != UpcomingPosts.load() {
            UpcomingPosts.save(list)
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    /// Uploads a finished clip and puts it on the calendar. Returns the new post's id.
    @discardableResult
    func schedule(file: URL, carouselFile: URL? = nil, clip: ClipSuggestion, at date: Date, autoPost: Bool, youtube: Bool = false,
                  youtubeTitle: String? = nil, extraMedia: [(key: String, type: String)] = [], sourceAssetID: String? = nil,
                  sourceProjectID: UUID? = nil, collaborators: [String] = []) async throws -> String {
        let tall = try await APIClient.shared.upload(file: file)
        var media: [(key: String, type: String)] = [tall]
        if !extraMedia.isEmpty {
            // A carousel: the clip at 4:5 first, then the photos and videos, plus the tall clip for YouTube only.
            let first = try await APIClient.shared.upload(file: carouselFile ?? file)
            media = [first] + extraMedia + [(key: tall.key, type: "youtube")]
        }
        return try await create(title: clip.title, caption: clip.fullCaption, notes: clip.why,
                                format: extraMedia.isEmpty ? "reel" : "carousel",
                                media: media, at: date, autoPost: autoPost, youtube: youtube, youtubeTitle: youtubeTitle,
                                youtubeDescription: clip.youtubeDescription,
                                plan: ClipPlan.json(clip: clip, assetId: sourceAssetID, projectId: sourceProjectID),
                                coverMs: extraMedia.isEmpty ? CoverDefaults.ms(clip.coverSeconds, length: clip.length) : nil,
                                collaborators: collaborators)
    }

    /// Replaces a scheduled clip's video after re-editing it, and removes the old file.
    /// `carouselFile`: the clip at 4:5, for a carousel (the tall `file` then goes to YouTube).
    func replaceClip(_ post: Post, file: URL, carouselFile: URL? = nil, clip: ClipSuggestion, sourceAssetID: String?,
                     sourceProjectID: UUID? = nil) async throws {
        let tall = try await APIClient.shared.upload(file: file)
        var items: [[String: Any]]
        var removed: [String] = []
        if post.isCarousel {
            // The clip (the first item) changes; the carousel's other items stay.
            let first = try await APIClient.shared.upload(file: carouselFile ?? file)
            items = [["key": first.key, "type": first.type]]
                + post.media.dropFirst().map { ["key": $0.key, "type": $0.type] }
                + [["key": tall.key, "type": "youtube"]]
            if let old = post.media.first { removed.append(old.key) }
            if let old = post.youtubeMedia { removed.append(old.key) }
        } else {
            items = [["key": tall.key, "type": tall.type]]
            if let old = post.media.first { removed.append(old.key) }
        }
        // Only the video (and a Reel's cover) changes here; the title and caption are edited on the post's page.
        var body: [String: Any] = ["media": items]
        if !post.isCarousel { body["coverMs"] = CoverDefaults.ms(clip.coverSeconds, length: clip.length) }
        if let plan = ClipPlan.json(clip: clip, assetId: sourceAssetID, projectId: sourceProjectID) { body["plan"] = plan }
        try await APIClient.shared.request("PATCH", "v1/items/\(post.id)", json: body)
        let kept = Set(items.compactMap { $0["key"] as? String })
        for key in removed where !kept.contains(key) {
            _ = try? await APIClient.shared.request("DELETE", "v1/media/\(key)")
        }
        await refresh()
    }

    /// Changes a post's media (Edit Post's carousel: added, removed or reordered items).
    /// `youtube`: the tall clip kept for YouTube, if any. Files no longer used are removed.
    func setMedia(_ post: Post, media: [(key: String, type: String)], youtube: (key: String, type: String)?,
                  keepsPlan: Bool = true, plan: [String: Any]? = nil, coverMs: Int? = nil) async throws {
        var items = media.map { ["key": $0.key, "type": $0.type] as [String: Any] }
        if media.count > 1, let youtube { items.append(["key": youtube.key, "type": "youtube"]) }
        var body: [String: Any] = ["media": items]
        if !keepsPlan { body["plan"] = NSNull() } else if let plan { body["plan"] = plan }
        if let coverMs { body["coverMs"] = coverMs }
        let format = media.count > 1 ? "carousel" : (media.first?.type == "video" ? "reel" : "photo")
        body["format"] = format
        let r = try await APIClient.shared.request("PATCH", "v1/items/\(post.id)", json: body)
        // An older server turns the YouTube copy into another carousel item: say so instead of posting it twice.
        if media.count > 1, youtube != nil,
           let saved = (r["item"] as? [String: Any])?["media"] as? [[String: Any]],
           !saved.contains(where: { $0["type"] as? String == "youtube" }) {
            items.removeLast()
            _ = try? await APIClient.shared.request("PATCH", "v1/items/\(post.id)", json: ["media": items])
            await refresh()
            throw APIError(code: "old_server", message: "The server needs updating for carousels. In the server folder, run: npx wrangler deploy")
        }
        let kept = Set(items.compactMap { $0["key"] as? String })
        let before = post.media.map(\.key) + (post.youtubeMedia.map { [$0.key] } ?? [])
        for key in before where !kept.contains(key) {
            _ = try? await APIClient.shared.request("DELETE", "v1/media/\(key)")
        }
        await refresh()
    }

    /// Sets a Reel's cover frame (milliseconds into the video, or nil to let Instagram pick).
    /// Marks a post as boosted with an ad (true / false), or nil to go by what Instagram says.
    func setBoosted(_ post: Post, _ boosted: Bool?) async throws {
        try await APIClient.shared.request("PATCH", "v1/items/\(post.id)", json: ["boosted": boosted.map { $0 as Any } ?? NSNull()])
        await refresh()
    }

    func setCover(_ post: Post, ms: Int?) async throws {
        try await APIClient.shared.request("PATCH", "v1/items/\(post.id)", json: ["coverMs": ms.map { $0 as Any } ?? NSNull()])
        await refresh()
    }

    /// A temporary link to preview a post's file.
    func previewURL(for media: MediaRef) async throws -> URL {
        let r = try await APIClient.shared.request("GET", "v1/media-url/\(media.key)")
        guard let s = r["url"] as? String, let url = URL(string: s) else {
            throw APIError(code: "bad_response", message: "the server's answer didn't include a link")
        }
        return url
    }

    /// Puts already-uploaded media on the calendar. Returns the new post's id.
    @discardableResult
    func create(title: String, caption: String, notes: String = "", format: String,
                media: [(key: String, type: String)], at date: Date, autoPost: Bool, youtube: Bool = false, youtubeTitle: String? = nil,
                youtubeDescription: String? = nil, plan: [String: Any]? = nil, coverMs: Int? = nil,
                collaborators: [String] = []) async throws -> String {
        var body: [String: Any] = [
            "title": title,
            "pillar": "live",
            "format": format,
            "status": "edited",
            "notes": notes,
            "caption": caption,
            "date": PostingSchedule.dayKey(date),
            "publishAt": Int(date.timeIntervalSince1970),
            "media": media.map { ["key": $0.key, "type": $0.type] },
        ]
        if autoPost { body["autoPost"] = true }
        if youtube { body["youtube"] = true }
        if let youtubeTitle, !youtubeTitle.isEmpty { body["ytTitle"] = String(youtubeTitle.prefix(100)) }
        if let youtubeDescription, youtubeDescription != caption { body["ytDescription"] = youtubeDescription }
        if let plan { body["plan"] = plan }
        if let coverMs { body["coverMs"] = coverMs }
        if !collaborators.isEmpty { body["collaborators"] = collaborators }
        // Made from an idea (Ideas → Add media): the idea becomes this post, keeping its title and breakdown.
        if let idea = IdeaLink.shared.idea {
            body["title"] = idea.title.isEmpty ? title : idea.title
            body["notes"] = idea.notes
            body["status"] = "planned"
            try await APIClient.shared.request("PATCH", "v1/items/\(idea.id)", json: body)
            IdeaLink.shared.finish()
            IdeaLink.shared.plannedDay = nil
            await refresh()
            return idea.id
        }
        let r = try await APIClient.shared.request("POST", "v1/items", json: body)
        IdeaLink.shared.plannedDay = nil
        await refresh()
        return (r["item"] as? [String: Any])?["id"] as? String ?? ""
    }

    /// True while something is posting or due within two minutes, so the Calendar should check often.
    var somethingIsHappening: Bool {
        let soon = Date().addingTimeInterval(120)
        return posts.contains {
            $0.state == .posting || $0.youtube.state == .uploading
                || (($0.state == .scheduled || $0.youtube.state == .scheduled) && ($0.publishAt ?? .distantFuture) <= soon)
        }
    }

    /// Start publishing right away instead of waiting for the scheduled time.
    /// Posts right away. By default: Instagram, plus YouTube when it's switched on for the post.
    /// `all`: every platform that's switched on for the post.
    func postNow(id: String, instagram: Bool? = nil, youtube: Bool? = nil, all: Bool = false) async throws {
        // Today on this phone, so the post lands on the right day on the calendar.
        var body: [String: Any] = ["date": PostingSchedule.dayKey(Date())]
        if all { body["all"] = true }
        if let instagram { body["instagram"] = instagram }
        if let youtube { body["youtube"] = youtube }
        try await APIClient.shared.request("POST", "v1/items/\(id)/publish-now", json: body)
        await refresh()
    }

    func postNow(_ post: Post) async {
        do { try await postNow(id: post.id) } catch { self.error = error.localizedDescription }
    }

    func update(_ post: Post, title: String, publishAt: Date, caption: String, autoPost: Bool,
                youtube: Bool? = nil, youtubeTitle: String? = nil, youtubeDescription: String? = nil,
                collaborators: [String]? = nil) async throws {
        var body: [String: Any] = [
            "title": title,
            "publishAt": Int(publishAt.timeIntervalSince1970),
            "date": PostingSchedule.dayKey(publishAt),
            "caption": caption,
        ]
        let wasAuto = post.state == .scheduled || post.state == .failed
        if post.state != .posted, autoPost != wasAuto || (autoPost && post.state == .failed) { body["autoPost"] = autoPost }
        if let youtube, post.youtube.state != .posted, youtube != post.youtube.isOn || (youtube && post.youtube.state == .failed) {
            body["youtube"] = youtube
        }
        if let youtubeTitle { body["ytTitle"] = String(youtubeTitle.prefix(100)) }
        // Same as the caption → nil, so YouTube follows later caption edits.
        if let youtubeDescription { body["ytDescription"] = youtubeDescription == caption ? (NSNull() as Any) : (youtubeDescription as Any) }
        if let collaborators { body["collaborators"] = collaborators }
        try await APIClient.shared.request("PATCH", "v1/items/\(post.id)", json: body)
        await refresh()
    }

    /// Moves a post to another day, keeping its time of day. Shows the move right away,
    /// then saves it (and puts it back if saving fails).
    func move(_ post: Post, toDay day: Date) async throws {
        guard let old = post.publishAt else { return }
        let cal = Calendar.current
        let time = cal.dateComponents([.hour, .minute, .second], from: old)
        guard let new = cal.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: time.second ?? 0,
                                 of: cal.startOfDay(for: day)) else { return }
        guard !cal.isDate(new, inSameDayAs: old) else { return }
        if let i = posts.firstIndex(where: { $0.id == post.id }) {
            posts[i].publishAt = new
            posts[i].date = PostingSchedule.dayKey(new)
        }
        do {
            try await APIClient.shared.request("PATCH", "v1/items/\(post.id)", json: [
                "publishAt": Int(new.timeIntervalSince1970),
                "date": PostingSchedule.dayKey(new),
            ])
        } catch {
            await refresh()
            throw error
        }
        await refresh()
    }

    /// Moves a post to an exact date and time (used when it takes another post's slot).
    func moveTo(_ post: Post, at time: Date) async throws {
        if let i = posts.firstIndex(where: { $0.id == post.id }) {
            posts[i].publishAt = time
            posts[i].date = PostingSchedule.dayKey(time)
        }
        do {
            try await APIClient.shared.request("PATCH", "v1/items/\(post.id)", json: [
                "publishAt": Int(time.timeIntervalSince1970),
                "date": PostingSchedule.dayKey(time),
            ])
        } catch {
            await refresh()
            throw error
        }
        await refresh()
    }

    /// Swaps two posts' dates and times. Shows the swap right away, then saves it.
    func swapTimes(_ a: Post, _ b: Post) async throws {
        guard let ta = a.publishAt, let tb = b.publishAt, a.id != b.id else { return }
        for (id, t) in [(a.id, tb), (b.id, ta)] {
            if let i = posts.firstIndex(where: { $0.id == id }) {
                posts[i].publishAt = t
                posts[i].date = PostingSchedule.dayKey(t)
            }
        }
        do {
            for (id, t) in [(a.id, tb), (b.id, ta)] {
                try await APIClient.shared.request("PATCH", "v1/items/\(id)", json: [
                    "publishAt": Int(t.timeIntervalSince1970),
                    "date": PostingSchedule.dayKey(t),
                ])
            }
        } catch {
            await refresh()
            throw error
        }
        await refresh()
    }

    /// Upcoming posts already on this day (not yet posted), leaving out one post (the one being edited).
    func conflicts(on day: Date, excluding id: String? = nil) -> [Post] {
        upcoming.filter { p in
            p.id != id && p.state != .posted && p.publishAt.map { Calendar.current.isDate($0, inSameDayAs: day) } == true
        }
    }

    struct PushMove: Identifiable {
        let post: Post
        let to: Date
        var id: String { post.id }
    }

    /// What happens if a new post takes `day`: the posts on that day move to the next open posting slot,
    /// and any post in the way moves along too, so every post keeps its own day and its order.
    func pushBackPlan(from day: Date, excluding id: String? = nil) -> [PushMove] {
        let cal = Calendar.current
        let start = cal.startOfDay(for: day)
        let later = upcoming.filter { $0.id != id && ($0.publishAt ?? .distantPast) >= start }
        var taken: Set<String> = [PostingSchedule.dayKey(day)]
        // Posts that are publishing right now stay put; keep their days free of others.
        for p in later where !p.isEditable { if let at = p.publishAt { taken.insert(PostingSchedule.dayKey(at)) } }
        var moves: [PushMove] = []
        for p in later where p.isEditable {
            guard let at = p.publishAt else { continue }
            let key = PostingSchedule.dayKey(at)
            if taken.contains(key) {
                guard let slot = PostingSchedule.nextSlots(1, taken: taken, after: max(at, Date())).first else { continue }
                taken.insert(PostingSchedule.dayKey(slot))
                moves.append(PushMove(post: p, to: slot))
            } else {
                taken.insert(key)
            }
        }
        return moves
    }

    /// After a new post is saved on `day`: pushes the others back if asked. A failure here is shown
    /// on the Calendar rather than thrown, because the new post itself did get scheduled.
    func pushBackAfterScheduling(_ on: Bool, day: Date, newID: String) async {
        guard on, !conflicts(on: day, excluding: newID).isEmpty else { return }
        do {
            try await pushBack(from: day, excluding: newID)
        } catch {
            self.error = "Your post is scheduled, but moving the other posts back didn't finish: \(error.localizedDescription)"
        }
    }

    /// Applies `pushBackPlan`.
    func pushBack(from day: Date, excluding id: String? = nil) async throws {
        let moves = pushBackPlan(from: day, excluding: id)
        do {
            for m in moves {
                try await APIClient.shared.request("PATCH", "v1/items/\(m.post.id)", json: [
                    "publishAt": Int(m.to.timeIntervalSince1970),
                    "date": PostingSchedule.dayKey(m.to),
                ])
            }
        } catch {
            await refresh()
            throw error
        }
        await refresh()
    }

    func setAutoPost(_ post: Post, _ on: Bool) async {
        do {
            try await APIClient.shared.request("PATCH", "v1/items/\(post.id)", json: ["autoPost": on])
            await refresh()
        } catch { self.error = error.localizedDescription }
    }

    /// Switches off auto-posting for Instagram and/or YouTube. The post stays on the calendar.
    func stopPosting(_ post: Post, instagram: Bool, youtube: Bool) async {
        var body: [String: Any] = [:]
        if instagram { body["autoPost"] = false }
        if youtube { body["youtube"] = false }
        guard !body.isEmpty else { return }
        do {
            try await APIClient.shared.request("PATCH", "v1/items/\(post.id)", json: body)
            await refresh()
        } catch { self.error = error.localizedDescription }
    }

    func retry(_ post: Post) async {
        do {
            try await APIClient.shared.request("POST", "v1/items/\(post.id)/retry")
            await refresh()
        } catch { self.error = error.localizedDescription }
    }

    func delete(_ post: Post) async {
        do {
            try await APIClient.shared.request("DELETE", "v1/items/\(post.id)")
            posts.removeAll { $0.id == post.id }
            updateWidget()
        } catch { self.error = error.localizedDescription }
    }
}

extension ClipSuggestion {
    /// The Short's description: the caption with YouTube's hashtags (Instagram's unless changed).
    var youtubeDescription: String {
        DefaultHashtags.caption(caption, tags: DefaultHashtags.format(youtubeHashtags ?? hashtags))
    }

    /// Caption plus hashtags, as it will appear on Instagram.
    var fullCaption: String {
        let tags = hashtags.map { "#" + $0.trimmingCharacters(in: CharacterSet(charactersIn: "# ")) }.joined(separator: " ")
        return tags.isEmpty ? caption : "\(caption)\n\n\(tags)"
    }
}

/// Opens Instagram's (or Google's, for YouTube) login in a secure browser sheet and comes back to the app.
@MainActor
final class InstagramConnector: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first { $0.isKeyWindow } ?? ASPresentationAnchor()
        }
    }

    /// Returns the connected Instagram username.
    func connect() async throws -> String {
        try await connect(path: "v1/instagram/connect", service: "Instagram", valueKey: "username")
    }

    /// Returns the connected YouTube channel's name.
    func connectYouTube() async throws -> String {
        try await connect(path: "v1/youtube/connect", service: "YouTube", valueKey: "channel")
    }

    private func connect(path: String, service: String, valueKey: String) async throws -> String {
        let r = try await APIClient.shared.request("GET", path)
        guard let s = r["url"] as? String, let url = URL(string: s) else {
            throw APIError(code: "bad_response", message: "The server didn't return a \(service) login link.")
        }
        return try await withCheckedThrowingContinuation { cont in
            let auth = ASWebAuthenticationSession(url: url, callbackURLScheme: "clipstudio") { callback, error in
                if let error {
                    if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                        cont.resume(throwing: APIError(code: "cancelled", message: "\(service) connection cancelled."))
                    } else {
                        cont.resume(throwing: APIError(code: "connect_failed", message: error.localizedDescription))
                    }
                    return
                }
                // The server form-encodes the answer (spaces as "+"), so decode it that way.
                let items = URLComponents(url: callback ?? url, resolvingAgainstBaseURL: false)?.percentEncodedQueryItems ?? []
                let value = { (name: String) in
                    items.first { $0.name == name }?.value?
                        .replacingOccurrences(of: "+", with: "%20")
                        .removingPercentEncoding
                }
                switch value("status") {
                case "connected": cont.resume(returning: value(valueKey) ?? "")
                case "cancelled": cont.resume(throwing: APIError(code: "cancelled", message: "\(service) connection cancelled."))
                default: cont.resume(throwing: APIError(code: "connect_failed", message: value("message") ?? "\(service) connection failed. Try again."))
                }
            }
            auth.presentationContextProvider = self
            auth.prefersEphemeralWebBrowserSession = false
            self.session = auth
            if !auth.start() {
                cont.resume(throwing: APIError(code: "connect_failed", message: "Couldn't open the \(service) login. Try again."))
            }
        }
    }
}


/// "Add media" on an idea: the Clips tab makes the post for that idea, and the first post scheduled
/// from it turns the idea into that post.
@MainActor
final class IdeaLink: ObservableObject {
    static let shared = IdeaLink()
    @Published private(set) var idea: Post?
    /// Asks the app to switch to the Clips tab (something shared from Photos).
    @Published var openClips = false
    /// Shows "Make a post" as a pop-up over the screen you're on (Calendar → + → Add a clip, or an idea's Add media).
    @Published var showMaker = false
    /// The pop-up closed because the post was scheduled (so the idea and day stay until it's made).
    var makerFinished = false
    /// Calendar → + → Add a clip: the day the new post should go on.
    @Published var plannedDay: Date?

    func startClip(on day: Date) {
        idea = nil
        plannedDay = day
        presentMaker()
    }

    /// After a short wait, so a screen that's closing (like an idea) is gone first.
    private func presentMaker() {
        makerFinished = false
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            showMaker = true
        }
    }

    /// A post was scheduled from the pop-up: close it (the post is made in the background).
    func makerScheduled() {
        guard showMaker else { return }
        makerFinished = true
        showMaker = false
    }

    /// The pop-up was closed: without scheduling, forget the idea and day.
    func makerClosed() {
        if !makerFinished {
            finish()
            plannedDay = nil
        }
        makerFinished = false
    }

    /// The posting time on the planned day (your usual time, or an hour from now if that's passed).
    var plannedTime: Date? {
        guard let day = plannedDay else { return nil }
        return PostingSchedule.time(on: day)
    }

    /// The idea's brief and caption, for Claude's clip picks while making the post (read off the main thread).
    nonisolated(unsafe) static var brief: String?
    nonisolated(unsafe) static var caption: String?
    nonisolated(unsafe) static var title: String?

    func start(_ idea: Post) {
        self.idea = idea
        Self.brief = "\(idea.title)\n\(idea.notes)"
        Self.caption = idea.caption.isEmpty ? nil : idea.caption
        Self.title = idea.title.isEmpty ? nil : idea.title
        plannedDay = nil
        presentMaker()
    }

    func finish() {
        idea = nil
        Self.brief = nil
        Self.caption = nil
        Self.title = nil
    }
}

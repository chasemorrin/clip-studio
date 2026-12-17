import Foundation
import SwiftUI

/// How a posted video is doing on one platform, at one moment.
struct PostMetrics: Hashable, Identifiable {
    let platform: String            // "instagram" | "youtube"
    let fetchedAt: Date
    let ageHours: Double
    var views: Int?
    var reach: Int?
    var likes: Int?
    var comments: Int?
    var saves: Int?
    var shares: Int?
    var avgWatchSec: Double?
    var watchPct: Double?
    var skipRate: Double?
    /// Instagram: people who followed from this post (photos and carousels only; Instagram doesn't say for reels).
    var follows: Int?
    var profileVisits: Int?
    /// YouTube: subscribers gained / lost from this video.
    var subsGained: Int?
    var subsLost: Int?

    /// New followers / subscribers this post brought, when the platform reports it exactly.
    var newFollowers: Int? { isInstagram ? follows : subsGained.map { $0 - (subsLost ?? 0) } }

    var id: String { "\(platform)-\(fetchedAt.timeIntervalSince1970)" }
    var isInstagram: Bool { platform == "instagram" }

    init?(_ d: [String: Any]) {
        guard let p = d["platform"] as? String, let f = d["fetchedAt"] as? Double else { return nil }
        platform = p
        fetchedAt = Date(timeIntervalSince1970: f)
        ageHours = d["ageHours"] as? Double ?? 0
        views = d["views"] as? Int
        reach = d["reach"] as? Int
        likes = d["likes"] as? Int
        comments = d["comments"] as? Int
        saves = d["saves"] as? Int
        shares = d["shares"] as? Int
        avgWatchSec = d["avgWatchSec"] as? Double
        watchPct = d["watchPct"] as? Double
        skipRate = d["skipRate"] as? Double
        follows = d["follows"] as? Int
        profileVisits = d["profileVisits"] as? Int
        subsGained = d["subsGained"] as? Int
        subsLost = d["subsLost"] as? Int
    }
}

/// Followers (Instagram) or subscribers (YouTube) for the whole account.
struct Audience: Hashable {
    struct Day: Hashable, Identifiable {
        let day: Date
        let gained: Int
        var id: Date { day }
    }
    var total: Int?
    var gained30: Int?
    var days: [Day] = []

    init?(_ d: [String: Any]?) {
        guard let d else { return nil }
        total = d["total"] as? Int
        gained30 = d["gained30"] as? Int
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone(identifier: "UTC")
        days = (d["days"] as? [[String: Any]] ?? []).compactMap { x in
            guard let s = x["day"] as? String, let day = f.date(from: s) else { return nil }
            return Day(day: day, gained: x["gained"] as? Int ?? 0)
        }
    }

    /// New followers on the day something posted and the day after (an estimate of what it brought).
    func gainedAround(_ date: Date) -> Int? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let start = cal.startOfDay(for: date)
        let window = days.filter { $0.day >= start && $0.day < start.addingTimeInterval(2 * 86400) }
        return window.isEmpty ? nil : window.reduce(0) { $0 + $1.gained }
    }
}

/// How many new followers + subscribers a post brought, and whether any of it is an estimate.
struct FollowersBrought: Hashable {
    var count: Int
    var estimated: Bool
    var label: String { "\(estimated ? "≈ " : "")+\(count)" }
}

/// A comment on a posted video.
struct PostComment: Hashable, Identifiable {
    let id: String
    let itemId: String
    let platform: String
    let author: String?
    let text: String
    let likes: Int
    let createdAt: Date
    let seen: Bool
    let postTitle: String?

    init?(_ d: [String: Any]) {
        guard let id = d["id"] as? String, let item = d["itemId"] as? String else { return nil }
        self.id = id
        itemId = item
        platform = d["platform"] as? String ?? ""
        author = d["author"] as? String
        text = d["text"] as? String ?? ""
        likes = d["likes"] as? Int ?? 0
        createdAt = Date(timeIntervalSince1970: d["createdAt"] as? Double ?? 0)
        seen = d["seen"] as? Bool ?? true
        postTitle = d["postTitle"] as? String
    }
}

/// "What's working": Claude's read of your results.
struct Insights: Hashable {
    struct Finding: Hashable, Identifiable {
        let title: String
        let detail: String
        let strength: String
        var id: String { title }
    }
    var summary = ""
    var findings: [Finding] = []
    var onScreenText = ""
    var captions = ""
    var length = ""
    var timing = ""
    var bestPosts: [String] = []
    var followers = ""
    var notesForSuggestions = ""
    var createdAt = Date()
    var postCount = 0

    init?(_ d: [String: Any]?) {
        guard let d, let summary = d["summary"] as? String else { return nil }
        self.summary = summary
        findings = (d["findings"] as? [[String: Any]] ?? []).compactMap { f in
            guard let t = f["title"] as? String else { return nil }
            return Finding(title: t, detail: f["detail"] as? String ?? "", strength: f["strength"] as? String ?? "early")
        }
        onScreenText = d["onScreenText"] as? String ?? ""
        captions = d["captions"] as? String ?? ""
        length = d["length"] as? String ?? ""
        timing = d["timing"] as? String ?? ""
        bestPosts = d["bestPosts"] as? [String] ?? []
        followers = d["followers"] as? String ?? ""
        notesForSuggestions = d["notesForSuggestions"] as? String ?? ""
        createdAt = Date(timeIntervalSince1970: d["createdAt"] as? Double ?? Date().timeIntervalSince1970)
        postCount = d["postCount"] as? Int ?? 0
    }
}

/// What Claude has learned from your results, passed along when it suggests clips, on-screen text,
/// captions and ideas. Empty until "What's working" has enough posts.
enum PerformanceNotes {
    private static let key = "performanceNotes"
    static var text: String { UserDefaults.standard.string(forKey: key) ?? "" }
    static func save(_ s: String) { UserDefaults.standard.set(s, forKey: key) }

    /// A paragraph for Claude's instructions, or "" when there's nothing learned yet.
    static var promptSection: String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return "" }
        return "\nWhat has worked best for his audience so far (from his own post results). Lean on this when choosing clips and writing on-screen text and captions, without copying old posts word for word:\n\(t)\n"
    }
}

/// Results for posted videos: numbers, comments and "What's working".
@MainActor
final class ResultsStore: ObservableObject {
    static let shared = ResultsStore()

    @Published private(set) var metrics: [String: [PostMetrics]] = [:]   // latest per platform, by post id
    @Published private(set) var comments: [PostComment] = []
    @Published private(set) var unseenComments = 0
    @Published private(set) var instagramProblem: String?
    @Published private(set) var youtubeProblem: String?
    @Published private(set) var have = 0
    @Published private(set) var need = 15
    @Published private(set) var insights: Insights?
    @Published private(set) var instagramAudience: Audience?
    @Published private(set) var youtubeAudience: Audience?
    @Published private(set) var updatingInsights = false
    @Published var error: String?
    private var loadedOnce = false

    var insightsReady: Bool { have >= need }

    func load() async {
        do {
            let r = try await APIClient.shared.request("GET", "v1/results")
            var m: [String: [PostMetrics]] = [:]
            for (id, list) in r["metrics"] as? [String: [[String: Any]]] ?? [:] {
                m[id] = list.compactMap(PostMetrics.init)
            }
            metrics = m
            comments = (r["comments"] as? [[String: Any]] ?? []).compactMap(PostComment.init)
            unseenComments = r["unseenComments"] as? Int ?? 0
            let status = r["status"] as? [String: Any] ?? [:]
            instagramProblem = (status["instagram"] as? [String: Any])?["problem"] as? String
            youtubeProblem = (status["youtube"] as? [String: Any])?["problem"] as? String
            let audience = r["audience"] as? [String: Any] ?? [:]
            instagramAudience = Audience(audience["instagram"] as? [String: Any])
            youtubeAudience = Audience(audience["youtube"] as? [String: Any])
            let ins = r["insights"] as? [String: Any] ?? [:]
            have = ins["have"] as? Int ?? 0
            need = ins["need"] as? Int ?? 15
            insights = Insights(ins["latest"] as? [String: Any])
            if let notes = insights?.notesForSuggestions { PerformanceNotes.save(notes) }
            error = nil
            loadedOnce = true
            // Enough posts: keep "What's working" fresh on its own (first time, every 3 new posts, or weekly).
            // After a failure, wait half an hour before trying again on its own (Update now still works).
            if insightsReady, !updatingInsights,
               Date().timeIntervalSince(insightsFailedAt ?? .distantPast) > 1800,
               insights == nil || have >= (insights?.postCount ?? 0) + 3
                || Date().timeIntervalSince(insights?.createdAt ?? .distantPast) > 7 * 86400 {
                Task { await refreshInsights() }
            }
        } catch {
            if !loadedOnce { self.error = error.localizedDescription }
        }
    }

    /// Why "What's working" couldn't be made last time, and when.
    @Published var insightsError: String?
    private var insightsFailedAt: Date?

    func refreshInsights() async {
        guard insightsReady, !updatingInsights else { return }
        updatingInsights = true
        insightsError = nil
        defer { updatingInsights = false }
        do {
            let r = try await APIClient.shared.request("POST", "v1/insights/refresh",
                                                       json: ["timeZone": TimeZone.current.identifier])
            if let i = Insights(r) {
                insights = i
                PerformanceNotes.save(i.notesForSuggestions)
            }
        } catch {
            insightsError = error.localizedDescription
            insightsFailedAt = Date()
        }
    }

    /// Asks the server to check every recent post again (shows up within a few minutes).
    func refreshAll() async {
        _ = try? await APIClient.shared.request("POST", "v1/results/refresh")
        await load()
    }

    func markCommentsSeen() async {
        guard unseenComments > 0 else { return }
        _ = try? await APIClient.shared.request("POST", "v1/comments/seen")
        unseenComments = 0
    }

    /// One post's full history and comments.
    func detail(_ postID: String, refresh: Bool = false) async throws -> (history: [PostMetrics], comments: [PostComment]) {
        if refresh { _ = try await APIClient.shared.request("POST", "v1/items/\(postID)/results/refresh") }
        let r = try await APIClient.shared.request("GET", "v1/items/\(postID)/results")
        let history = (r["history"] as? [[String: Any]] ?? []).compactMap(PostMetrics.init)
        let comments = (r["comments"] as? [[String: Any]] ?? []).compactMap(PostComment.init)
        if refresh { await load() }
        return (history, comments)
    }

    /// New followers + subscribers a post brought. YouTube and Instagram photo/carousel posts are exact;
    /// for a reel, Instagram doesn't say, so it's estimated from followers gained the day it posted and the next.
    func followersBrought(_ post: Post) -> FollowersBrought? {
        let list = metrics[post.id] ?? []
        var count = 0, estimated = false, any = false
        if let yt = list.first(where: { !$0.isInstagram }), let n = yt.newFollowers {
            count += n; any = true
        }
        if let ig = list.first(where: { $0.isInstagram }) {
            if let n = ig.follows {
                count += n; any = true
            } else if let at = post.publishAt, let n = instagramAudience?.gainedAround(at) {
                count += n; any = true; estimated = true
            }
        }
        return any ? FollowersBrought(count: count, estimated: estimated) : nil
    }

    /// Views across both platforms for a post.
    func totalViews(_ postID: String) -> Int {
        (metrics[postID] ?? []).reduce(0) { $0 + ($1.views ?? 0) }
    }
}

/// 1234 → "1.2K", 1_500_000 → "1.5M".
func shortCount(_ n: Int?) -> String {
    guard let n else { return "–" }
    switch n {
    case 1_000_000...: return String(format: "%.1fM", Double(n) / 1_000_000).replacingOccurrences(of: ".0M", with: "M")
    case 10_000...: return "\(n / 1000)K"
    case 1_000...: return String(format: "%.1fK", Double(n) / 1000).replacingOccurrences(of: ".0K", with: "K")
    default: return "\(n)"
    }
}

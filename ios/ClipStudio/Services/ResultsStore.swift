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
    var retention = ""
    var engagement = ""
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
        retention = d["retention"] as? String ?? ""
        engagement = d["engagement"] as? String ?? ""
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

    /// "Best posts": each post ranked against your own others on how the content landed, not on follower guesses.
    /// Views (35%), engagement per view (35%: likes, comments ×2, shares ×3, saves ×3) and retention (30%: % watched,
    /// or 100 − skip rate). Each is a percentile among your posts, so one huge number can't swamp the rest.
    /// A post boosted with an ad is scored on its rates only: its views were partly paid for.
    func bestPosts(_ posts: [Post]) -> [ScoredPost] {
        struct Raw { let post: Post; let views: Int; let engagement: Double?; let retention: Double? }
        let raws: [Raw] = posts.compactMap { p in
            let list = metrics[p.id] ?? []
            // A day of results at least, so a post from this morning isn't judged on a few hours.
            guard !list.isEmpty, list.contains(where: { $0.ageHours >= 24 }) else { return nil }
            let views = list.reduce(0) { $0 + ($1.views ?? 0) }
            guard views > 0 else { return nil }
            let acts = list.reduce(0.0) { a, m in
                a + Double(m.likes ?? 0) + 2 * Double(m.comments ?? 0) + 3 * Double(m.shares ?? 0) + 3 * Double(m.saves ?? 0)
            }
            let length = p.plan.map { $0.end - $0.start }
            var watched: [Double] = []
            for m in list {
                if let pct = m.watchPct {
                    watched.append(pct)
                } else if let s = m.avgWatchSec, let length, length > 0 {
                    watched.append(min(100, s / length * 100))
                } else if let skip = m.skipRate {
                    watched.append(100 - skip)
                }
            }
            return Raw(post: p, views: views, engagement: acts / Double(views),
                       retention: watched.isEmpty ? nil : watched.reduce(0, +) / Double(watched.count))
        }
        /// Where a value sits among the others (0 = lowest, 1 = highest).
        func percentile(_ v: Double, in all: [Double]) -> Double {
            guard all.count > 1 else { return 0.5 }
            let below = all.filter { $0 < v }.count, same = all.filter { $0 == v }.count
            return (Double(below) + Double(same - 1) / 2) / Double(all.count - 1)
        }
        let organicViews = raws.filter { !$0.post.boosted }.map { Double($0.views) }
        let engagements = raws.compactMap(\.engagement)
        let retentions = raws.compactMap(\.retention)
        return raws.map { r in
            var parts: [(Double, Double)] = []
            if !r.post.boosted { parts.append((0.35, percentile(Double(r.views), in: organicViews))) }
            if let e = r.engagement { parts.append((0.35, percentile(e, in: engagements))) }
            if let w = r.retention { parts.append((0.30, percentile(w, in: retentions))) }
            let weight = parts.reduce(0) { $0 + $1.0 }
            let score = weight > 0 ? parts.reduce(0) { $0 + $1.0 * $1.1 } / weight : 0
            return ScoredPost(post: r.post, score: Int((score * 100).rounded()), views: r.views,
                              watched: r.retention.map { Int($0.rounded()) }, perThousand: r.engagement.map { $0 * 1000 })
        }
        .sorted { $0.score != $1.score ? $0.score > $1.score : $0.views > $1.views }
    }

    /// Views across both platforms for a post.
    func totalViews(_ postID: String) -> Int {
        (metrics[postID] ?? []).reduce(0) { $0 + ($1.views ?? 0) }
    }
}

/// A post's place in "Best posts".
struct ScoredPost: Identifiable {
    let post: Post
    /// 0–100, against your own other posts.
    let score: Int
    let views: Int
    /// About how much of the clip people watched, in %.
    let watched: Int?
    /// Likes, comments, shares and saves (weighted) per 1,000 views.
    let perThousand: Double?
    var id: String { post.id }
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

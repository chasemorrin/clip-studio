import Charts
import SwiftUI

/// The Results tab: how your posts are doing, new comments, and "What's working".
struct ResultsView: View {
    @EnvironmentObject var posts: PostsStore
    @ObservedObject private var results = ResultsStore.shared
    @State private var open: Post?

    /// Posted posts, newest first.
    private var posted: [Post] {
        posts.posts.filter { results.metrics[$0.id] != nil }
            .sorted { ($0.publishAt ?? .distantPast) > ($1.publishAt ?? .distantPast) }
    }

    private var last30: [Post] {
        let since = Date().addingTimeInterval(-30 * 86400)
        return posted.filter { ($0.publishAt ?? .distantPast) > since }
    }

    var body: some View {
        NavigationStack {
            List {
                problems
                totalsSection
                WhatsWorkingSection()
                topPostsSection
                commentsSection
                if let error = results.error {
                    Section { Text(error).foregroundStyle(.red) }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                PageHeader(title: "Results").background(Color(.systemGroupedBackground), ignoresSafeAreaEdges: .top)
            }
            .navigationTitle("Results")
            .toolbar(.hidden, for: .navigationBar)
            .refreshable {
                await posts.refresh()
                await results.refreshAll()
            }
            .task {
                await posts.refresh()
                await results.load()
            }
            .sheet(item: $open) { post in PostResultsView(post: post).withJobBanner() }
        }
    }

    // MARK: sections

    @ViewBuilder
    private var problems: some View {
        if let p = results.instagramProblem {
            Section { problemRow(p, icon: "camera.fill", tint: Theme.accent) }
        }
        if let p = results.youtubeProblem {
            Section { problemRow(p, icon: "play.rectangle.fill", tint: .red) }
        }
    }

    private func problemRow(_ text: String, icon: String, tint: Color) -> some View {
        Label {
            Text(text).font(.footnote)
        } icon: {
            Image(systemName: icon).foregroundStyle(tint)
        }
    }

    private var totalsSection: some View {
        Section {
            if posted.isEmpty {
                Text("Numbers show up here about an hour after something posts through Clip Studio.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                let latest = last30.flatMap { results.metrics[$0.id] ?? [] }
                let sum: (KeyPath<PostMetrics, Int?>) -> Int = { k in latest.reduce(0) { $0 + ($1[keyPath: k] ?? 0) } }
                Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                    GridRow {
                        StatTile(label: "Views", value: shortCount(sum(\.views)), icon: "eye")
                        StatTile(label: "Likes", value: shortCount(sum(\.likes)), icon: "heart")
                        StatTile(label: "Comments", value: shortCount(sum(\.comments)), icon: "bubble.left")
                    }
                    GridRow {
                        StatTile(label: "Saves", value: shortCount(sum(\.saves)), icon: "bookmark")
                        StatTile(label: "Shares", value: shortCount(sum(\.shares)), icon: "paperplane")
                        StatTile(label: "Posts", value: "\(last30.count)", icon: "film")
                    }
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text("Last 30 days")
        } footer: {
            if !posted.isEmpty {
                Text("Instagram and YouTube together. Pull down to check for new numbers.")
            }
        }
    }

    @ViewBuilder
    private var topPostsSection: some View {
        if !posted.isEmpty {
            Section("Your posts") {
                ForEach(posted.prefix(40)) { post in
                    Button { open = post } label: { PostResultRow(post: post, metrics: results.metrics[post.id] ?? []) }
                        .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private var commentsSection: some View {
        if !results.comments.isEmpty {
            Section {
                ForEach(results.comments.prefix(30)) { c in
                    CommentRow(comment: c, showPost: true, link: link(for: c))
                }
            } header: {
                HStack {
                    Text("Comments")
                    if results.unseenComments > 0 {
                        Text("\(results.unseenComments) new").foregroundStyle(Theme.accent)
                    }
                }
            } footer: {
                Text("To reply, tap a comment to open the post in Instagram or YouTube.")
            }
            .onAppear {
                // Counted as seen once you've had a look.
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    await results.markCommentsSeen()
                }
            }
        }
    }

    private func link(for c: PostComment) -> URL? {
        guard let post = posts.posts.first(where: { $0.id == c.itemId }) else { return nil }
        return c.platform == "youtube" ? post.youtube.url : post.permalink
    }
}

/// "What's working": waits for enough posts, then shows Claude's findings.
struct WhatsWorkingSection: View {
    @ObservedObject private var results = ResultsStore.shared

    var body: some View {
        Section {
            if let i = results.insights {
                VStack(alignment: .leading, spacing: 8) {
                    Text(i.summary).font(.subheadline)
                    Text("From \(i.postCount) posts · updated \(i.createdAt.formatted(.relative(presentation: .named)))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(i.findings) { f in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(f.title).font(.subheadline.weight(.semibold))
                            Spacer()
                            StrengthChip(strength: f.strength)
                        }
                        Text(f.detail).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                guidance("On-screen text", i.onScreenText, icon: "textformat")
                guidance("Captions", i.captions, icon: "text.quote")
                guidance("Length", i.length, icon: "timer")
                guidance("When to post", i.timing, icon: "clock")
                Button {
                    Task { await results.refreshInsights() }
                } label: {
                    if results.updatingInsights {
                        HStack { ProgressView(); Text("Claude is reading your results…") }
                    } else {
                        Label("Update now", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(results.updatingInsights)
            } else if results.insightsReady {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Claude is reading your results for the first time…").font(.footnote)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("This starts once \(results.need) posts have a few days of results. Claude then compares what each clip was like (length, on-screen text, caption, when it posted) with how it did, and its suggestions start following what works for your audience.")
                        .font(.footnote).foregroundStyle(.secondary)
                    ProgressView(value: Double(min(results.have, results.need)), total: Double(results.need))
                        .tint(Theme.accent)
                    Text("\(results.have) of \(results.need) posts so far").font(.caption.weight(.semibold))
                }
                .padding(.vertical, 4)
            }
        } header: {
            Label("What's working", systemImage: "sparkles")
        } footer: {
            if results.insights != nil {
                Text("Claude also uses this when it suggests clips, on-screen text, captions and ideas.")
            }
        }
    }

    @ViewBuilder
    private func guidance(_ title: String, _ text: String, icon: String) -> some View {
        if !text.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Label(title, systemImage: icon).font(.caption.weight(.semibold)).foregroundStyle(Theme.accent)
                Text(text).font(.footnote)
            }
        }
    }
}

struct StrengthChip: View {
    let strength: String
    var body: some View {
        let (label, color): (String, Color) = switch strength {
        case "strong": ("Strong", .green)
        case "some": ("Likely", Theme.accent)
        default: ("Early sign", .secondary)
        }
        Text(label)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .foregroundStyle(color)
            .background(color.opacity(0.15), in: Capsule())
    }
}

struct StatTile: View {
    let label: String
    let value: String
    let icon: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(label, systemImage: icon).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold).monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// A post's latest numbers in one line per platform.
struct PostResultRow: View {
    let post: Post
    let metrics: [PostMetrics]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(post.title.isEmpty ? "Untitled" : post.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Spacer()
                if let at = post.publishAt {
                    Text(at.formatted(.dateTime.month(.abbreviated).day())).font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(metrics.sorted { $0.platform < $1.platform }) { m in
                MetricsLine(m: m)
            }
        }
        .contentShape(Rectangle())
    }
}

/// "📷 1.2K views · 85 likes · 4 comments · 12 saves" for one platform.
struct MetricsLine: View {
    let m: PostMetrics

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: m.isInstagram ? "camera.fill" : "play.rectangle.fill")
                .foregroundStyle(m.isInstagram ? Theme.accent : .red)
                .frame(width: 16)
            item("eye", m.views)
            item("heart", m.likes)
            item("bubble.left", m.comments)
            if m.isInstagram {
                item("bookmark", m.saves)
            } else if let pct = m.watchPct {
                HStack(spacing: 2) {
                    Image(systemName: "timer")
                    Text("\(Int(pct.rounded()))%")
                }
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
    }

    private func item(_ icon: String, _ n: Int?) -> some View {
        HStack(spacing: 2) {
            Image(systemName: icon)
            Text(shortCount(n))
        }
    }
}

struct CommentRow: View {
    let comment: PostComment
    var showPost = false
    var link: URL?
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button {
            if let link { openURL(link) }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: comment.platform == "youtube" ? "play.rectangle.fill" : "camera.fill")
                    .foregroundStyle(comment.platform == "youtube" ? .red : Theme.accent)
                    .font(.caption)
                    .padding(.top, 3)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(comment.author.map { $0.hasPrefix("@") ? $0 : "@\($0)" } ?? "Someone")
                            .font(.caption.weight(.semibold))
                        if !comment.seen {
                            Circle().fill(Theme.accent).frame(width: 6, height: 6).accessibilityLabel("New")
                        }
                        Spacer()
                        Text(comment.createdAt.formatted(.relative(presentation: .named)))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    Text(comment.text).font(.footnote)
                    if showPost, let t = comment.postTitle, !t.isEmpty {
                        Text("on \(t)").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// One posted video's results: latest numbers, how views grew, and its comments.
struct PostResultsView: View {
    let post: Post
    @Environment(\.dismiss) private var dismiss
    @State private var history: [PostMetrics] = []
    @State private var comments: [PostComment] = []
    @State private var loading = true
    @State private var error: String?

    private func latest(_ platform: String) -> PostMetrics? {
        history.filter { $0.platform == platform }.max { $0.fetchedAt < $1.fetchedAt }
    }

    var body: some View {
        NavigationStack {
            List {
                if loading && history.isEmpty {
                    Section { HStack { ProgressView(); Text("Loading results…") } }
                }
                if let ig = latest("instagram") { platformSection(ig, title: "Instagram", link: post.permalink) }
                if let yt = latest("youtube") { platformSection(yt, title: "YouTube Shorts", link: post.youtube.url) }
                if history.contains(where: { $0.views != nil }) {
                    Section("Views over time") {
                        Chart(history.filter { $0.views != nil }) { m in
                            LineMark(x: .value("Days", m.ageHours / 24), y: .value("Views", m.views ?? 0))
                                .foregroundStyle(by: .value("Platform", m.isInstagram ? "Instagram" : "YouTube"))
                                .symbol(by: .value("Platform", m.isInstagram ? "Instagram" : "YouTube"))
                        }
                        .chartForegroundStyleScale(["Instagram": Theme.accent, "YouTube": Color.red])
                        .chartXAxisLabel("Days after posting")
                        .frame(height: 180)
                        .padding(.vertical, 6)
                    }
                }
                Section("Comments") {
                    if comments.isEmpty {
                        Text(loading ? "Loading…" : "No comments yet.").font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(comments) { c in
                        CommentRow(comment: c, link: c.platform == "youtube" ? post.youtube.url : post.permalink)
                    }
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
            }
            .navigationTitle(post.title.isEmpty ? "Results" : post.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .refreshable { await load(refresh: true) }
            .task { await load(refresh: false) }
        }
    }

    private func platformSection(_ m: PostMetrics, title: String, link: URL?) -> some View {
        Section {
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    StatTile(label: "Views", value: shortCount(m.views), icon: "eye")
                    StatTile(label: "Likes", value: shortCount(m.likes), icon: "heart")
                    StatTile(label: "Comments", value: shortCount(m.comments), icon: "bubble.left")
                }
                GridRow {
                    if m.isInstagram {
                        StatTile(label: "Reach", value: shortCount(m.reach), icon: "person.2")
                        StatTile(label: "Saves", value: shortCount(m.saves), icon: "bookmark")
                        StatTile(label: "Shares", value: shortCount(m.shares), icon: "paperplane")
                    } else {
                        StatTile(label: "Watched", value: m.watchPct.map { "\(Int($0.rounded()))%" } ?? "–", icon: "timer")
                        StatTile(label: "Avg. watch", value: m.avgWatchSec.map { String(format: "%.1fs", $0) } ?? "–", icon: "stopwatch")
                        StatTile(label: "Shares", value: shortCount(m.shares), icon: "paperplane")
                    }
                }
                if m.isInstagram, m.avgWatchSec != nil || m.skipRate != nil {
                    GridRow {
                        StatTile(label: "Avg. watch", value: m.avgWatchSec.map { String(format: "%.1fs", $0) } ?? "–", icon: "stopwatch")
                        StatTile(label: "Skipped", value: m.skipRate.map { "\(Int($0.rounded()))%" } ?? "–", icon: "forward")
                        Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    }
                }
            }
            .padding(.vertical, 4)
            if let link { Link("Open on \(m.isInstagram ? "Instagram" : "YouTube")", destination: link).font(.footnote) }
        } header: {
            HStack {
                Image(systemName: m.isInstagram ? "camera.fill" : "play.rectangle.fill")
                    .foregroundStyle(m.isInstagram ? Theme.accent : .red)
                Text(title)
            }
        } footer: {
            Text("Checked \(m.fetchedAt.formatted(.relative(presentation: .named))). Pull down to check now.")
        }
    }

    private func load(refresh: Bool) async {
        loading = true
        defer { loading = false }
        do {
            let r = try await ResultsStore.shared.detail(post.id, refresh: refresh)
            history = r.history
            comments = r.comments
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

import Charts
import SwiftUI

/// The Results tab: how your posts are doing, new comments, and "What's working".
struct ResultsView: View {
    @EnvironmentObject var posts: PostsStore
    @ObservedObject private var results = ResultsStore.shared
    @State private var open: Post?
    /// How many comments are showing; See more adds 20.
    @State private var commentsShown = 20
    /// How many posts are showing; See more adds 10.
    @State private var postsShown = 10

    /// Posted posts, newest first.
    private var posted: [Post] {
        posts.allPosts.filter { results.metrics[$0.id] != nil }
            .sorted { ($0.publishAt ?? .distantPast) > ($1.publishAt ?? .distantPast) }
    }

    private var last30: [Post] {
        let since = Date().addingTimeInterval(-30 * 86400)
        return posted.filter { ($0.publishAt ?? .distantPast) > since }
    }

    var body: some View {
        NavigationStack {
          ScrollViewReader { proxy in
            List {
                problems
                followersSection
                bestPostsSection
                totalsSection
                WhatsWorkingSection()
                topPostsSection
                commentsSection
                if let error = results.error {
                    Section { Text(error).foregroundStyle(.red) }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                PageHeader(title: "Results") {
                    if results.unseenComments > 0 {
                        // New comments: tap to jump down to them.
                        Button {
                            // Make sure the first new one is in the list, then jump to it.
                            if let i = results.comments.firstIndex(where: { !$0.seen }), i >= commentsShown {
                                commentsShown = (i / 20 + 1) * 20
                            }
                            let target = results.comments.first(where: { !$0.seen })?.id ?? "comments"
                            // Next moment, once the extra comments are in the list.
                            DispatchQueue.main.async { withAnimation { proxy.scrollTo(target, anchor: .top) } }
                        } label: {
                            Label("\(results.unseenComments) new", systemImage: "bubble.left.fill")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .foregroundStyle(.black)
                                .background(Theme.accent, in: Capsule())
                        }
                        .accessibilityLabel("\(results.unseenComments) new comments. Show them.")
                        .transition(.scale.combined(with: .opacity))
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: results.unseenComments)
                .background(Color(.systemGroupedBackground), ignoresSafeAreaEdges: .top)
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

    // MARK: followers

    @ViewBuilder
    private var followersSection: some View {
        let ig = results.instagramAudience, yt = results.youtubeAudience
        if ig != nil || yt != nil {
            Section {
                HStack(spacing: 10) {
                    if let ig {
                        AudienceTile(label: "Instagram followers", icon: "camera.fill", tint: Theme.accent, audience: ig)
                    }
                    if let yt {
                        AudienceTile(label: "YouTube subscribers", icon: "play.rectangle.fill", tint: .red, audience: yt)
                    }
                }
                .padding(.vertical, 4)
                let bars = (ig?.days.map { GainBar(platform: "Instagram", day: $0.day, gained: $0.gained) } ?? [])
                    + (yt?.days.map { GainBar(platform: "YouTube", day: $0.day, gained: $0.gained) } ?? [])
                if !bars.isEmpty {
                    Chart(bars) { b in
                        BarMark(x: .value("Day", b.day, unit: .day), y: .value("New", b.gained))
                            .foregroundStyle(by: .value("Platform", b.platform))
                    }
                    .chartForegroundStyleScale(["Instagram": Theme.accent, "YouTube": Color.red])
                    .chartLegend(position: .bottom)
                    .frame(height: 150)
                    .padding(.vertical, 4)
                }
            } header: {
                Label("New followers", systemImage: "person.badge.plus")
            } footer: {
                Text("New followers and subscribers each day for the last 30 days. Instagram only reports daily new followers for accounts with 100+ followers.")
            }
        }
    }

    /// Your best posts, by how the content landed (views, % watched, likes, comments, shares, saves).
    @ViewBuilder
    private var bestPostsSection: some View {
        let ranked = results.bestPosts(posted)
        if ranked.count >= 2 {
            Section {
                ForEach(ranked.prefix(5)) { r in
                    Button { open = r.post } label: { BestPostRow(scored: r) }
                        .buttonStyle(.plain)
                }
            } header: {
                Label("Best posts", systemImage: "trophy")
            } footer: {
                Text("Ranked against your own posts on views, how much of the clip people watched, and likes, comments, shares and saves per view. Posts boosted with an ad are ranked on watching and engagement only, since their views were partly paid for.")
            }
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
                Text("Instagram and YouTube together. Pull down to update everything.")
            }
        }
    }

    @ViewBuilder
    private var topPostsSection: some View {
        if !posted.isEmpty {
            Section("Your posts") {
                ForEach(posted.prefix(postsShown)) { post in
                    Button { open = post } label: { PostResultRow(post: post, metrics: results.metrics[post.id] ?? []) }
                        .buttonStyle(.plain)
                }
                if posted.count > postsShown {
                    Button {
                        postsShown += 10
                    } label: {
                        Text("See more (\(posted.count - postsShown) more)")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var commentsSection: some View {
        if !results.comments.isEmpty {
            Section {
                ForEach(results.comments.prefix(commentsShown)) { c in
                    CommentRow(comment: c, showPost: true, link: link(for: c))
                        .id(c.id)
                }
                if results.comments.count > commentsShown {
                    Button {
                        commentsShown += 20
                    } label: {
                        Text("See more (\(results.comments.count - commentsShown) more)")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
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
            .id("comments")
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
        guard let post = posts.allPosts.first(where: { $0.id == c.itemId }) else { return nil }
        return c.platform == "youtube" ? post.youtube.url : post.permalink
    }
}

/// "What's working": waits for enough posts, then shows Claude's findings.
struct WhatsWorkingSection: View {
    @ObservedObject private var results = ResultsStore.shared
    /// The summary and first two findings show; the rest waits behind Show more.
    @State private var expanded = false

    var body: some View {
        Section {
            if let i = results.insights {
                VStack(alignment: .leading, spacing: 8) {
                    Text(i.summary).font(.subheadline)
                    Text("From \(i.postCount) posts · updated \(i.createdAt.formatted(.relative(presentation: .named)))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(expanded ? i.findings : Array(i.findings.prefix(2))) { f in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(f.title).font(.subheadline.weight(.semibold))
                            Spacer()
                            StrengthChip(strength: f.strength)
                        }
                        Text(f.detail).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if expanded {
                    guidance("Keeping people watching", i.retention, icon: "eye")
                    guidance("Shares, saves and comments", i.engagement, icon: "paperplane")
                    guidance("On-screen text", i.onScreenText, icon: "textformat")
                    guidance("Captions", i.captions, icon: "text.quote")
                    guidance("Length", i.length, icon: "timer")
                    guidance("When to post", i.timing, icon: "clock")
                }
                Button {
                    withAnimation { expanded.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Text(expanded ? "Show less" : "Show more")
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                }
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
                if let e = results.insightsError {
                    Text("Couldn't update: \(e)").font(.caption).foregroundStyle(.orange)
                }
            } else if results.insightsReady && results.updatingInsights {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Claude is reading your results for the first time. This takes about a minute.").font(.footnote)
                }
            } else if results.insightsReady {
                VStack(alignment: .leading, spacing: 8) {
                    Text(results.insightsError.map { "Couldn't read your results: \($0)" } ?? "Ready to read your results.")
                        .font(.footnote).foregroundStyle(results.insightsError != nil ? .orange : .secondary)
                    Button {
                        Task { await results.refreshInsights() }
                    } label: {
                        Label("Try again", systemImage: "arrow.clockwise")
                    }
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

/// One day's new followers on one platform, for the chart.
struct GainBar: Identifiable {
    let platform: String
    let day: Date
    let gained: Int
    var id: String { "\(platform)-\(day.timeIntervalSince1970)" }
}

/// One of your best posts: title, why it ranks, and its views in green.
struct BestPostRow: View {
    let scored: ScoredPost

    var body: some View {
        let post = scored.post
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(post.title.isEmpty ? "Untitled" : post.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    if post.boosted { BoostedTag() }
                }
                Text(details).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 1) {
                Text(shortCount(scored.views)).font(.headline.monospacedDigit()).foregroundStyle(.green)
                Text("views").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }

    private var details: String {
        var parts: [String] = []
        if let at = scored.post.publishAt { parts.append(at.formatted(.dateTime.month(.abbreviated).day())) }
        if let w = scored.watched { parts.append("\(w)% watched") }
        if let e = scored.perThousand { parts.append(String(format: "%.0f engagements per 1K views", e)) }
        return parts.joined(separator: " · ")
    }
}

/// "Ad" tag for a post boosted with an ad.
struct BoostedTag: View {
    var body: some View {
        Label("Boosted", systemImage: "megaphone.fill")
            .font(.caption2.weight(.semibold))
            .labelStyle(.titleAndIcon)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .foregroundStyle(.orange)
            .background(Color.orange.opacity(0.15), in: Capsule())
    }
}

struct AudienceTile: View {
    let label: String
    let icon: String
    let tint: Color
    let audience: Audience

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(label, systemImage: icon)
                .font(.caption2).foregroundStyle(tint).lineLimit(1)
            Text(audience.total.map { shortCount($0) } ?? "–").font(.title2.weight(.semibold).monospacedDigit())
            if let g = audience.gained30 {
                Text("\(g >= 0 ? "+" : "")\(g) in 30 days")
                    .font(.caption.weight(.semibold)).foregroundStyle(g > 0 ? .green : .secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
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
            if post.importedFrom != nil || post.boosted {
                HStack(spacing: 8) {
                    if post.boosted { BoostedTag() }
                    if post.importedFrom != nil {
                        Label("Posted outside the app", systemImage: "arrow.down.circle")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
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
            if let n = m.newFollowers {
                HStack(spacing: 2) {
                    Image(systemName: "person.badge.plus")
                    Text("+\(n)")
                }
                .foregroundStyle(n > 0 ? Color.green : Color.secondary)
            }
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
    @State private var savingBoost = false
    @EnvironmentObject private var posts: PostsStore
    /// The post as it is now (so the Boosted switch shows its latest state).
    private var current: Post { posts.allPosts.first { $0.id == post.id } ?? post }

    private func latest(_ platform: String) -> PostMetrics? {
        history.filter { $0.platform == platform }.max { $0.fetchedAt < $1.fetchedAt }
    }

    var body: some View {
        NavigationStack {
            List {
                if loading && history.isEmpty {
                    Section { HStack { ProgressView(); Text("Loading results…") } }
                }
                followersBroughtSection
                if post.importedFrom != "youtube" { boostedSection }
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

    /// Exact follows and subscribers only (Instagram doesn't say which reel brought a follower).
    @ViewBuilder
    private var followersBroughtSection: some View {
        let ig = latest("instagram"), yt = latest("youtube")
        if ig?.follows != nil || yt?.subsGained != nil || ig?.profileVisits != nil {
            Section {
                if let n = yt?.newFollowers {
                    followerRow("YouTube subscribers from this video", value: "\(n >= 0 ? "+" : "")\(n)", icon: "play.rectangle.fill", tint: .red)
                }
                if let n = ig?.follows {
                    followerRow("Instagram follows from this post", value: "+\(n)", icon: "camera.fill", tint: Theme.accent)
                }
                if let v = ig?.profileVisits {
                    followerRow("Profile visits from this post", value: shortCount(v), icon: "person.crop.circle", tint: Theme.accent)
                }
            } header: {
                Label("New followers", systemImage: "person.badge.plus")
            } footer: {
                if current.boosted { Text("Boosted with an ad, so some of these came from the ad.") }
            }
        }
    }

    /// Boosted with an ad: Instagram says so when it can; you can always set it yourself.
    private var boostedSection: some View {
        Section {
            Toggle(isOn: Binding(get: { current.boosted }, set: { v in
                Task {
                    savingBoost = true
                    defer { savingBoost = false }
                    do { try await posts.setBoosted(current, v) } catch { self.error = error.localizedDescription }
                }
            })) {
                Label("Boosted with an ad", systemImage: "megaphone.fill")
            }
            .disabled(savingBoost)
            if current.boostedBy == "you" {
                Button("Go by what Instagram says") {
                    Task { try? await posts.setBoosted(current, nil) }
                }
                .font(.footnote)
            }
        } footer: {
            Text(current.boostedBy == "instagram" ? "Instagram says this post was boosted with an ad."
                 : "Turn this on if you put money behind this post. Best posts and What's working then judge it on watching and engagement, not its paid views.")
        }
    }

    private func followerRow(_ label: String, value: String, icon: String, tint: Color) -> some View {
        HStack {
            Label {
                Text(label).font(.footnote)
            } icon: {
                Image(systemName: icon).foregroundStyle(tint)
            }
            Spacer()
            Text(value).font(.headline.monospacedDigit()).foregroundStyle(.green)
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
            if let link {
                Link("Open on \(m.isInstagram ? "Instagram" : "YouTube")", destination: link).font(.footnote)
                    .foregroundStyle(m.isInstagram ? Theme.accent : .red)
            }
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

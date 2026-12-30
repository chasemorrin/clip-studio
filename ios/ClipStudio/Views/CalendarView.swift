import Photos
import AVKit
import SwiftUI

/// What's scheduled and what's been posted.
struct CalendarView: View {
    @EnvironmentObject var posts: PostsStore
    @EnvironmentObject var session: SessionStore
    @ObservedObject private var calendarLink = CalendarLink.shared

    private func openLinkedDay() {
        guard let day = calendarLink.showDay else { return }
        editing = nil
        mode = .month
        selectedDay = Calendar.current.startOfDay(for: day)
        calendarLink.showDay = nil
    }
    @State private var editing: Post?
    @State private var swapTarget: String?
    @State private var swapError: String?
    @State private var pendingSwap: PendingSwap?
    @State private var selectedDay: Date? = Calendar.current.startOfDay(for: Date())
    @State private var newIdeaDay: NewIdeaDay?

    struct NewIdeaDay: Identifiable {
        let id = UUID()
        let day: Date
    }

    /// The day the + button adds to: the selected day in Month view (if it isn't past),
    /// otherwise the next open posting day.
    private var addDay: Date {
        let today = Calendar.current.startOfDay(for: Date())
        if mode == .month, let d = selectedDay, d >= today { return d }
        return PostingSchedule.nextSlots(1, taken: posts.takenDays).first ?? today
    }

    /// One post dropped on another, waiting for "swap" or "push back".
    struct PendingSwap: Identifiable {
        let id = UUID()
        let dragged: Post
        let target: Post
    }

    private struct DayGroup: Identifiable {
        let day: Date
        let posts: [Post]
        var id: Date { day }
    }

    private var groups: [DayGroup] {
        let cal = Calendar.current
        let grouped = Dictionary(grouping: posts.upcoming) { cal.startOfDay(for: $0.publishAt ?? .distantFuture) }
        return grouped.keys.sorted().map { DayGroup(day: $0, posts: grouped[$0] ?? []) }
    }

    enum Mode: String, CaseIterable { case list = "List", month = "Month" }
    @AppStorage("calendarMode") private var mode: Mode = .list

    var body: some View {
        NavigationStack {
            Group {
                switch mode {
                case .list: listView
                case .month: MonthCalendarView(editing: $editing, selectedDay: $selectedDay)
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    PageHeader(title: "Calendar") {
                        Menu {
                            let day = addDay
                            Section(day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())) {
                                Button { IdeaLink.shared.startClip(on: day) } label: {
                                    Label("Add a clip", systemImage: "film")
                                }
                                Button { newIdeaDay = NewIdeaDay(day: day) } label: {
                                    Label("Add an idea", systemImage: "lightbulb")
                                }
                            }
                        } label: {
                            HeaderAddButton()
                        }
                        .accessibilityLabel("Add")
                    }
                    Picker("View", selection: $mode) {
                        ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal)
                    .padding(.bottom, 8)
                }
                .background(.bar)
            }
            .navigationTitle("Calendar")
            .toolbar(.hidden, for: .navigationBar)
            .sheet(item: $newIdeaDay) { d in NewIdeaSheet(day: d.day).withJobBanner() }
            .task { await posts.refresh() }
            .sheet(item: $editing) { post in
                Group {
                    if post.isIdea {
                        IdeaDetailView(idea: post)
                    } else if post.isFullyPosted {
                        PostResultsView(post: post)
                    } else {
                        PostEditSheet(post: post)
                    }
                }
                .withJobBanner()
            }
            // Just scheduled something: show its day in Month view.
            .onAppear { openLinkedDay() }
            .onChange(of: calendarLink.showDay) { _, _ in openLinkedDay() }
        }
    }

    private var listView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                if let error = posts.error {
                    Text(error).foregroundStyle(.red).font(.footnote)
                }
                if posts.upcoming.isEmpty && !posts.loading {
                    ContentUnavailableView {
                        Label("Nothing scheduled", systemImage: "calendar")
                    } description: {
                        Text("Make clips in the Clips tab, then tap Schedule.")
                    }
                    .padding(.top, 40)
                }
                if !posts.upcoming.isEmpty {
                    Text("Tap a post to edit it. Touch and hold for more options, or drag it onto another post to swap their times.")
                        .font(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }
                ForEach(groups) { group in
                    dayHeader(group.day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                    ForEach(group.posts) { post in
                        swappable(card(post), post: post)
                            .dropDestination(for: String.self) { ids, _ in
                                swap(ids.first, onto: post)
                            } isTargeted: { on in
                                if on { swapTarget = post.id } else if swapTarget == post.id { swapTarget = nil }
                            }
                    }
                }
                if !posts.recentlyPosted.isEmpty {
                    dayHeader("Posted")
                    ForEach(posts.recentlyPosted.prefix(20)) { post in card(post) }
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 24)
        }
        .refreshable { await posts.refresh() }
        .alert("Can't move these posts", isPresented: Binding(get: { swapError != nil }, set: { if !$0 { swapError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(swapError ?? "")
        }
        .confirmationDialog(pendingSwap.map { "Move \"\($0.dragged.title.isEmpty ? "Untitled" : $0.dragged.title)\"" } ?? "",
                            isPresented: Binding(get: { pendingSwap != nil }, set: { if !$0 { pendingSwap = nil } }),
                            titleVisibility: .visible, presenting: pendingSwap) { p in
            Button("Swap the two posts") {
                Task { do { try await posts.swapTimes(p.dragged, p.target) } catch { swapError = error.localizedDescription } }
            }
            Button("Take its place and push the others back") {
                Task {
                    guard let slot = p.target.publishAt else { return }
                    do {
                        try await posts.moveTo(p.dragged, at: slot)
                        try await posts.pushBack(from: slot, excluding: p.dragged.id)
                    } catch { swapError = error.localizedDescription }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { p in
            Text("Swap trades their dates and times. Pushing back puts it at \(p.target.publishAt?.formatted(whenFormatShort) ?? "that time") and moves \"\(p.target.title.isEmpty ? "Untitled" : p.target.title)\", and any posts after it that are in the way, to your next open posting slots.")
        }
    }

    private func dayHeader(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.top, 14)
            .padding(.leading, 4)
    }

    /// One post as a card: tap to edit, touch and hold for actions.
    private func card(_ post: Post) -> some View {
        let target = swapTarget == post.id
        return PostRow(post: post)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(target ? Theme.accent.opacity(0.25) : Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(target ? Theme.accent : Color.clear, lineWidth: 2))
            .contentShape(RoundedRectangle(cornerRadius: 14))
            .onTapGesture { editing = post }  // posting ones open too (read-only until done)
            .contextMenu { PostMenu(post: post, editing: $editing) }
    }

    /// Posts that can still change can be picked up and dropped on another post.
    @ViewBuilder
    private func swappable(_ row: some View, post: Post) -> some View {
        if post.isEditable {
            row.draggable(post.id) {
                Text(post.title.isEmpty ? "Untitled" : post.title)
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .foregroundStyle(.white)
                    .background(post.displayColor, in: Capsule())
            }
        } else {
            row
        }
    }

    /// Drop one post on another: they trade dates and times.
    private func swap(_ id: String?, onto target: Post) -> Bool {
        swapTarget = nil
        guard let id, id != target.id, let dragged = posts.posts.first(where: { $0.id == id }) else { return false }
        guard dragged.isEditable, target.isEditable else {
            swapError = "Posts that are posting or already posted can't be moved."
            return false
        }
        let soon = Date().addingTimeInterval(120)
        guard (dragged.publishAt ?? .distantPast) > soon, (target.publishAt ?? .distantPast) > soon else {
            swapError = "One of these posts' times has already passed. Open it and pick a new time instead."
            return false
        }
        pendingSwap = PendingSwap(dragged: dragged, target: target)
        return true
    }
}

/// Touch and hold a post (List or Month): Edit, Post Now, Don't Post, Delete.
struct PostMenu: View {
    let post: Post
    @Binding var editing: Post?
    @EnvironmentObject var posts: PostsStore
    @EnvironmentObject var session: SessionStore

    /// Instagram is switched on for this post (and can still post).
    private var instagramOn: Bool {
        session.instagramUsername != nil && (post.state == .scheduled || post.state == .failed)
    }

    /// YouTube is switched on for this post (and can still post).
    private var youtubeOn: Bool {
        session.youtubeChannel != nil && post.hasVideo
            && (post.youtube.state == .scheduled || post.youtube.state == .failed)
    }

    var body: some View {
        if post.isEditable {
            Button { editing = post } label: { item("Edit", "pencil") }
            if instagramOn || youtubeOn {
                // Posts now to whichever platforms are switched on for this post.
                Button {
                    let ig = instagramOn, yt = youtubeOn
                    Task {
                        do { try await posts.postNow(id: post.id, instagram: ig, youtube: yt) }
                        catch { posts.error = error.localizedDescription }
                    }
                } label: { item("Post Now", "paperplane.fill") }
                // Switches off whichever platforms are on; it stays on the calendar.
                Button {
                    let ig = instagramOn, yt = youtubeOn
                    Task { await posts.stopPosting(post, instagram: ig, youtube: yt) }
                } label: { item("Don't Post", "xmark.circle") }
            }
        }
        if post.state != .posting && post.youtube.state != .uploading {
            Button(role: .destructive) { Task { await posts.delete(post) } } label: {
                item("Delete", "trash", color: .systemRed)
            }
        }
    }

    /// Menus tint icons with the app's gold; an "original" white image keeps its color.
    private func item(_ title: String, _ icon: String, color: UIColor = .white) -> some View {
        MenuLabel(title: title, icon: icon, color: color)
    }
}

/// A menu item whose icon keeps its own color (menus otherwise tint icons with the app's gold).
struct MenuLabel: View {
    let title: String
    let icon: String
    var color: UIColor = .white

    var body: some View {
        Label {
            Text(title)
        } icon: {
            if let ui = UIImage(systemName: icon)?.withTintColor(color, renderingMode: .alwaysOriginal) {
                Image(uiImage: ui)
            } else {
                Image(systemName: icon)
            }
        }
    }
}

struct PostRow: View {
    let post: Post
    @ObservedObject private var results = ResultsStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(post.title.isEmpty ? "Untitled" : post.title).font(.headline).lineLimit(2)
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    if post.isIdea {
                        IdeaOnlyPill()
                    } else {
                        // A YouTube-only post isn't a reminder: don't show "Reminder only" for its Instagram side.
                        if !(post.youtube.isOn && post.state == .notAutoPosting) {
                            HStack(spacing: 4) {
                                if let id = post.instagramSentTo { PostedBeforeBadge(copyID: id) }
                                StatusPill(state: post.state)
                            }
                        }
                        if post.youtube.isOn {
                            HStack(spacing: 4) {
                                if let id = post.youtubeSentTo { PostedBeforeBadge(copyID: id) }
                                YouTubePill(status: post.youtube)
                            }
                        }
                    }
                }
            }
            if let at = post.publishAt {
                Text(at.formatted(.dateTime.hour().minute()))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if !post.caption.isEmpty {
                Text(post.caption).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
            if post.state == .failed, let e = post.postError {
                Text(e).font(.footnote).foregroundStyle(.red)
            } else if let e = post.postError, post.state == .scheduled || post.state == .posting {
                Text(e).font(.footnote).foregroundStyle(.orange)
            }
            if let e = post.youtube.error {
                Text("YouTube: \(e)").font(.footnote).foregroundStyle(post.youtube.state == .failed ? Color.red : Color.orange)
            }
            // How it's doing (once posted and checked).
            ForEach((results.metrics[post.id] ?? []).sorted { $0.platform < $1.platform }) { m in
                MetricsLine(m: m)
            }
            if post.permalink != nil || post.youtube.url != nil {
                HStack(spacing: 14) {
                    if let link = post.permalink { Link("Open on Instagram", destination: link) }
                    if let link = post.youtube.url { Link("Open on YouTube", destination: link).foregroundStyle(.red) }
                }
                .font(.footnote)
            }
        }
        .padding(.vertical, 3)
    }
}

/// Next to a platform's status on a post that already went out there once (with "Post now"): a small
/// reminder that posting it at its time would post the same clip again.
struct PostedBeforeBadge: View {
    let copyID: String
    @EnvironmentObject var posts: PostsStore

    var body: some View {
        let when = posts.posts.first { $0.id == copyID }?.publishAt
        Label {
            Text(when.map { "Posted \($0.formatted(.dateTime.month(.abbreviated).day()))" } ?? "Posted before")
        } icon: {
            Image(systemName: "arrow.triangle.2.circlepath")
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.orange)
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(Color.orange.opacity(0.15), in: Capsule())
        .accessibilityLabel(when.map { "Already posted \($0.formatted(whenFormatShort))" } ?? "Already posted before")
    }
}

/// On a post that was sent to one platform right away: when it went (the copy on the calendar at that time).
struct SentNote: View {
    let post: Post
    @EnvironmentObject var posts: PostsStore

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let id = post.instagramSentTo { line("camera.fill", "Instagram", Theme.accent, copy: id) }
            if let id = post.youtubeSentTo { line("play.rectangle.fill", "YouTube", .red, copy: id) }
        }
    }

    private func line(_ icon: String, _ platform: String, _ tint: Color, copy id: String) -> some View {
        let copy = posts.posts.first { $0.id == id }
        let when = copy?.publishAt.map { $0.formatted(whenFormatShort) } ?? ""
        let state = platform == "Instagram" ? copy.map { $0.state == .posted } : copy.map { $0.youtube.state == .posted }
        let text = copy == nil ? "Already posted before" : state == true ? "Already posted \(when)" : "Posting now (sent \(when))"
        return Label { Text("\(platform): \(text)") } icon: { Image(systemName: icon).foregroundStyle(tint) }
            .font(.footnote)
            .foregroundStyle(.secondary)
    }
}

/// Short date and time for dialogs, e.g. "Wed, Nov 26, 11:30 AM".
let whenFormatShort = Date.FormatStyle().weekday(.abbreviated).month(.abbreviated).day().hour().minute()

/// An idea planned on the calendar: nothing posts, it's a placeholder until you make the post.
struct IdeaOnlyPill: View {
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "lightbulb.fill").font(.caption2)
            Text("Idea only")
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .foregroundStyle(.gray)
        .background(Color.gray.opacity(0.14), in: Capsule())
    }
}

struct StatusPill: View {
    let state: Post.State

    var body: some View {
        let (text, color): (String, Color) = {
            switch state {
            case .scheduled: return ("Scheduled", Theme.accent)
            case .posting: return ("Posting…", .blue)
            case .posted: return ("Posted", .green)
            case .failed: return ("Failed", .red)
            case .notAutoPosting: return ("Reminder only", .gray)
            }
        }()
        HStack(spacing: 3) {
            Image(systemName: "camera.fill").font(.caption2)
            Text(text)
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .foregroundStyle(color)
        .background(color.opacity(0.14), in: Capsule())
    }
}

struct PostEditSheet: View {
    @ObservedObject private var jobs = JobCenter.shared
    let post: Post
    @EnvironmentObject var posts: PostsStore
    @EnvironmentObject var session: SessionStore
    @Environment(\.dismiss) private var dismiss
    @State private var when = Date()
    @State private var earliest = Date()
    @State private var title = ""
    @State private var caption = ""
    @State private var autoPost = false
    @State private var youtube = false
    @State private var youtubeTitle = ""
    @State private var youtubeTags = ""
    @State private var pushBack = false
    @State private var saving = false
    @State private var error: String?
    @State private var previewFiles: [URL] = []
    @State private var savingToPhotos = false
    @State private var savedToPhotos = false
    /// The fields as they were when the screen opened, to tell whether anything changed.
    @State private var original: [String] = []
    /// One shared player, so the video keeps playing (and isn't loaded again) when you scroll it off screen.
    @StateObject private var preview = PreviewPlayer()
    /// The post's photos and videos while you edit them (added, removed, reordered, re-framed).
    @State private var entries: [PostEntry] = []
    @State private var originalEntries: [String] = []
    @State private var collaborators: [String] = []
    /// The carousel item open in its editor.
    @State private var editingItem: UUID?
    /// The carousel item showing in the preview.
    @State private var page = 0
    /// Downloaded copies of the post's files, for the carousel preview (by file key).
    @State private var entryFiles: [String: URL] = [:]
    /// Opening the post's clip in the clip editor.
    @State private var reeditClip = false
    @State private var preparingItem = false
    /// The post's clip, re-edited here and not saved yet (made and uploaded when you tap Save).
    @State private var pendingClip: PendingClip?
    /// Ask Claude: true shows the last answer, false asks again.
    @State private var coach: CoachOpen?
    @State private var coachSaved: PostCoachResult?
    /// On-screen text picked in Ask Claude, put in place when the clip editor opens.
    @State private var presetText: String?
    enum CoachOpen: String, Identifiable {
        case ask, previous
        var id: String { rawValue }
    }

    private var editableFields: [String] {
        [title, caption, String(Int(when.timeIntervalSince1970 / 60)), String(autoPost), String(youtube),
         youtubeTitle, youtubeTags, collaborators.joined(separator: ",")]
    }
    private var mediaChanged: Bool {
        pendingClip != nil || (!originalEntries.isEmpty && entries.map(\.signature) != originalEntries)
    }

    /// What the preview shows for each item: the saved file, or your unsaved version of it.
    private var previewSpecs: [PreviewSpec] {
        let carousel = entries.count > 1
        return entries.map { e -> PreviewSpec in
            // The post's clip, re-edited: from its original, with the new trim, text and framing.
            if e.wasFirst, e.local == nil, let p = pendingClip {
                let c = p.clip, src = p.analysis.sourceSize
                return PreviewSpec(source: .local(p.analysis.url), isVideo: true, start: c.start, end: c.end,
                                   framing: carousel ? c.carouselFramingValue(source: src) : (c.framing ?? Framing.automatic(for: src)),
                                   sourceWidth: src.width, sourceHeight: src.height, text: c.onScreenText, textColor: c.textColor,
                                   textTop: carousel ? c.carouselTextTop : c.textTopValue, textSeconds: c.textDuration, tall: !carousel,
                                   textStart: c.textStartValue,
                                   extras: c.timedExtras(canvas: carousel ? Framing.carousel : Framing.canvas))
            }
            if let l = e.local {
                let src = l.sourceSize
                // One video on its own posts as a vertical Reel; in a carousel, at 4:5.
                let tall = !carousel && l.isVideo
                return PreviewSpec(source: .local(l.url), isVideo: l.isVideo, start: l.startValue, end: l.isVideo ? l.endValue : nil,
                                   framing: tall ? l.tallFramingValue : l.framingValue,
                                   sourceWidth: src.width, sourceHeight: src.height, text: l.isVideo ? l.textValue : "",
                                   textColor: l.textColor,
                                   textTop: tall ? l.tallTextTopValue : l.textTopValue,
                                   textSeconds: l.textDuration, tall: tall)
            }
            // Back to just the clip: its original full-height version (kept for YouTube).
            if !carousel, e.wasFirst, let tall = current.youtubeMedia {
                return PreviewSpec(source: .remote(tall), isVideo: true, tall: true)
            }
            let m = e.remote ?? MediaRef(key: "", type: "video")
            return PreviewSpec(source: .remote(m), isVideo: m.isVideo, tall: !carousel && m.isVideo)
        }
    }
    private var hasChanges: Bool { !original.isEmpty && (editableFields != original || mediaChanged) }

    /// What the link under the preview says: the clip, or the carousel item that's showing.
    private var editLabel: String? {
        if entries.count > 1 {
            let i = min(page, entries.count - 1)
            return entries[i].isVideo ? "Edit video \(i + 1)" : "Edit photo \(i + 1)"
        }
        guard let only = entries.first, only.isVideo else { return nil }
        if only.local != nil || current.isCarousel { return "Edit video" }
        return current.plan != nil ? "Edit clip: trim, text, framing and cover" : "Edit video: trim, framing and cover"
    }

    /// Ask Claude's on-screen text: opens the post's clip (wherever it sits in a carousel).
    private func openClipForText() {
        if let i = entries.firstIndex(where: \.wasFirst), entries[i].local == nil, current.plan != nil {
            page = i
            preview.player?.pause()
            preview.playing = false
            reeditClip = true
        } else {
            openShownItem()
        }
    }

    /// Opens the item showing in the preview, the same way as tapping it in the carousel strip.
    private func openShownItem() {
        preview.player?.pause()
        preview.playing = false
        guard !entries.isEmpty else { return }
        let entry = entries[min(page, entries.count - 1)]
        // The post's own single video, unchanged: the clip editor with its cover.
        if entries.count == 1, !current.isCarousel, entry.local == nil { reeditClip = true; return }
        open(entry)
    }

    /// Opens one item: the post's clip in the clip editor, a video in the full clip editor at 4:5,
    /// a photo in the framing editor. An item still on the server is downloaded first.
    private func open(_ entry: PostEntry) {
        preview.player?.pause()
        preview.playing = false
        if entry.wasFirst, entry.local == nil, current.plan != nil, current.media.first?.key == entry.remote?.key {
            reeditClip = true
            return
        }
        if entry.local != nil { editingItem = entry.id; return }
        // Posted from this phone: start from the original, with its framing, trim and text.
        if let key = entry.remote?.key, let original = CarouselOriginals.item(for: key),
           let i = entries.firstIndex(where: { $0.id == entry.id }) {
            entries[i].local = original
            editingItem = entry.id
            return
        }
        // The clip without its plan: edit from its full-height copy (kept for YouTube) so nothing is lost.
        guard let m = (entry.wasFirst ? current.youtubeMedia : nil) ?? entry.remote else { return }
        Task {
            preparingItem = true
            error = nil
            defer { preparingItem = false }
            do {
                let file = try await PostFiles.download(m, posts: posts)
                let item: ExtraMedia?
                if m.type == "image" {
                    item = (try? Data(contentsOf: file)).flatMap(ExtraMedia.photo(data:))
                    try? FileManager.default.removeItem(at: file)
                } else {
                    item = try await ExtraMedia.video(at: file, moving: true)
                }
                guard let item, let i = entries.firstIndex(where: { $0.id == entry.id }) else { return }
                entries[i].local = item
                editingItem = entry.id
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// The latest copy from the server (it changes after re-editing the clip).
    private var current: Post { posts.posts.first { $0.id == post.id } ?? post }

    /// The Short's description: the Instagram caption's text with YouTube's hashtags.
    var youtubeDescription: String {
        DefaultHashtags.caption(DefaultHashtags.split(caption).body, tags: youtubeTags)
    }

    /// True when the date picker is on a different day than the post's saved day.
    private var movedDay: Bool {
        guard let at = current.publishAt else { return true }
        return !Calendar.current.isDate(at, inSameDayAs: when)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if jobs.isReplacingMedia(current.id) {
                        // The new version is still being made: don't show the old one.
                        VStack(spacing: 10) {
                            ProgressView()
                            Text("Saving the new version…").font(.footnote.weight(.semibold))
                            Text("It shows here when it's ready.").font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 260)
                        .background(Color.black.opacity(0.25))
                        .listRowInsets(EdgeInsets())
                        .transition(.opacity)
                    } else if !entries.isEmpty {
                        // The post as it will go out, with your changes (saved when you tap Save).
                        PostItemsPreview(specs: previewSpecs, files: $entryFiles, page: $page, holder: preview)
                            .listRowInsets(EdgeInsets())
                            .transition(.opacity)
                    } else {
                        PostMediaPreview(post: current, files: $previewFiles, holder: preview, page: $page)
                            .listRowInsets(EdgeInsets())
                            .transition(.opacity)
                    }
                    if current.isEditable, let label = editLabel {
                        Button { openShownItem() } label: {
                            HStack {
                                Label(label, systemImage: "scissors")
                                Spacer()
                                if preparingItem { ProgressView().controlSize(.small) }
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(preparingItem)
                    }
                }
                if current.isEditable && !current.media.isEmpty && !entries.isEmpty && current.state != .posted {
                    PostCarouselSection(entries: $entries, post: current, disabled: jobs.isReplacingMedia(current.id) || preparingItem,
                                        onOpen: { open($0) },
                                        // The item in the preview is always the one picked below, and the other way round.
                                        selection: Binding(get: { entries.indices.contains(page) ? entries[page].id : nil },
                                                           set: { id in
                                                               if let i = entries.firstIndex(where: { $0.id == id }) {
                                                                   withAnimation { page = i }
                                                               }
                                                           }))
                }
                if !current.isEditable && !current.isFullyPosted {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Posting now. You can change it again once it's up.")
                                .font(.subheadline)
                        }
                    }
                }
                Group {
                Section("Title") {
                    TextField("Title", text: $title)
                }
                WhenSection(when: $when, earliest: earliest, excluding: post.id,
                            postNow: current.isEditable && (autoPost || youtube) ? { Task { await postNow(.all) } } : nil,
                            busy: saving)
                if movedDay {
                    PushBackSection(day: when, excluding: post.id, isOn: $pushBack)
                }
                if current.instagramSentTo != nil || current.youtubeSentTo != nil {
                    Section {
                        SentNote(post: current)
                    } footer: {
                        Text("That went out as its own post (on the calendar on that day). This one is still scheduled and would post the same clip again at its time. Turn a platform off below if you don't want that, or change the time.")
                    }
                }
                InstagramPostSection(autoPost: $autoPost, post: current, busy: saving,
                                     postNow: { Task { await postNow(.instagram) } }, caption: $caption,
                                     collaborators: $collaborators)
                if current.hasVideo || current.youtube.isOn {
                    YouTubeOptionsSection(isOn: $youtube, title: $youtubeTitle, status: current.youtube, busy: saving,
                                          postNow: current.hasVideo ? { Task { await postNow(.youtube) } } : nil,
                                          hashtags: $youtubeTags, compact: true, editableTitle: true,
                                          instagramCaption: caption)
                }
                }
                .disabled(!current.isEditable)
                if !current.media.isEmpty {
                    Section {
                        Button {
                            Task { await saveToPhotos() }
                        } label: {
                            Label(savingToPhotos ? "Saving…" : savedToPhotos ? "Saved to Photos" : "Save to Photos",
                                  systemImage: savedToPhotos ? "checkmark" : "square.and.arrow.down")
                        }
                        .disabled(savingToPhotos || savedToPhotos)
                    } footer: {
                        Text("Saves the \(current.media.count > 1 ? "photos" : current.media.first?.isVideo == true ? "video" : "photo") exactly as it will post.")
                    }
                }
                Section {
                    Button {
                        coach = .ask
                    } label: {
                        Label("Ask Claude: rate this post and suggest text and caption", systemImage: "sparkles")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    if coachSaved != nil {
                        Button {
                            coach = .previous
                        } label: {
                            Label("See previous suggestions", systemImage: "clock.arrow.circlepath")
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                    }
                } footer: {
                    Text("Uses what's working in your results.")
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
            }
            .sheet(item: $coach) { open in
                PostCoachSheet(postID: post.id, context: coachContext, editable: current.isEditable,
                               canSetText: current.plan != nil,
                               previous: open == .previous ? coachSaved : nil,
                               onAnswer: { coachSaved = $0 },
                               useCaption: { caption = $0 }, useYouTubeTitle: { youtubeTitle = $0 },
                               useText: { t in
                                   presetText = current.plan != nil ? t : nil
                                   // After the sheet closes: open the clip with the text in place (or to paste it).
                                   DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { openClipForText() }
                               })
            }
            .onAppear { if coachSaved == nil { coachSaved = PostCoachHistory.load(post.id) } }
            .onChange(of: reeditClip) { _, open in if !open { presetText = nil } }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Edit post")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        // Saves in the background (the bar at the top shows it) and closes right away.
                        let push = pushBack && movedDay
                        let target = current, posts = self.posts, when = self.when
                        let title = self.title, caption = self.caption, autoPost = self.autoPost
                        let yt: Bool? = session.youtubeChannel != nil ? youtube : nil
                        let ytTitle = youtube ? fullYouTubeTitle : nil
                        let ytDescription = youtubeDescription
                        let newMedia = mediaChanged ? entries : nil
                        let collab = collaborators
                        let clipEdit = pendingClip
                        JobCenter.shared.add(title.isEmpty ? "Post" : title, postID: target.id, replacesMedia: newMedia != nil) { report in
                            if let newMedia {
                                try await PostCarouselSave.run(newMedia, post: target, posts: posts, clipEdit: clipEdit, report: report)
                            }
                            report("Saving changes…", nil)
                            try await posts.update(target, title: title, publishAt: when, caption: caption, autoPost: autoPost,
                                                   youtube: yt, youtubeTitle: ytTitle, youtubeDescription: ytDescription,
                                                   collaborators: collab)
                            await posts.pushBackAfterScheduling(push, day: when, newID: target.id)
                            return "Saved"
                        }
                        dismiss()
                    }
                    .disabled(saving || !hasChanges || !current.isEditable)
                }
            }
            .onAppear {
                // Only the first time: this runs again on coming back from an editor, and must not
                // undo what you've changed here (caption, collaborators, time…).
                guard original.isEmpty else { return }
                when = max(post.publishAt ?? Date(), Date().addingTimeInterval(120))
                caption = post.caption
                title = post.title
                collaborators = post.collaborators
                if entries.isEmpty {
                    entries = post.media.enumerated().map { PostEntry(remote: $1, wasFirst: $0 == 0) }
                    originalEntries = entries.map(\.signature)
                }
                autoPost = post.state == .scheduled || post.state == .failed
                youtube = post.youtube.isOn
                // The saved title already ends in its hashtags: split them back out to edit.
                let saved = YouTubeText.split(post.youtube.title ?? post.title)
                youtubeTitle = saved.base
                youtubeTags = DefaultHashtags.format(saved.tags.isEmpty
                    ? DefaultHashtags.split(post.youtube.description ?? post.caption).tags : saved.tags)
                if original.isEmpty { original = editableFields }
            }
            .onDisappear { preview.stop() }
            .navigationDestination(item: Binding(get: { editingItem.map(EditingID.init) }, set: { editingItem = $0?.id })) { e in
                if let i = entries.firstIndex(where: { $0.id == e.id }), entries[i].local != nil {
                    ExtraItemEditor(item: Binding(get: { entries[i].local! }, set: { entries[i].local = $0 }), number: i + 1,
                                    alone: entries.count == 1)
                }
            }
            .navigationDestination(isPresented: $reeditClip) {
                ClipReeditView(post: current, plan: current.plan, pending: pendingClip, inCarousel: entries.count > 1,
                               presetText: presetText,
                               editorTitle: entries.count > 1
                                   ? "Video \((entries.firstIndex(where: \.wasFirst) ?? 0) + 1)" : "Video") { clip, analysis, usingOriginal in
                    pendingClip = PendingClip(clip: clip, analysis: analysis, usingOriginal: usingOriginal)
                }
            }
            .onChange(of: current.media.map(\.key)) { _, _ in
                savedToPhotos = false
                // The clip was re-edited (new files): follow it, unless you've changed the items here.
                if entries.map(\.signature) == originalEntries {
                    entries = current.media.enumerated().map { PostEntry(remote: $1, wasFirst: $0 == 0) }
                    originalEntries = entries.map(\.signature)
                }
            }
            // After re-editing the clip, pick up its new title and caption.
            // Only when you haven't changed it here: never overwrite your own edits (or a caption from Ask Claude).
            .onChange(of: current.caption) { old, v in
                guard caption == old else { return }
                caption = v; original = editableFields
            }
            .onChange(of: current.title) { old, v in
                guard title == old else { return }
                title = v; original = editableFields
            }
        }
    }
}

extension PostEditSheet {
    /// The post as it stands on screen (unsaved edits included), for Ask Claude.
    var coachContext: PostCoachContext {
        var c = PostCoachContext()
        c.title = title
        c.notes = current.notes
        c.pillar = current.pillar
        c.caption = caption
        c.youtubeOn = youtube
        c.youtubeTitle = youtubeTitle
        c.when = when
        c.collaborators = collaborators
        let items = entries.isEmpty ? current.media.map { PostEntry(remote: $0) } : entries
        c.videos = items.filter(\.isVideo).count
        c.photos = items.count - c.videos
        var texts: [String] = []
        if let clip = pendingClip?.clip {
            texts.append(clip.onScreenText)
            c.clipSeconds = clip.end - clip.start
        } else if let plan = current.plan {
            texts.append(plan.onScreenText)
            c.clipSeconds = plan.end - plan.start
        }
        for e in items where !(e.wasFirst && !texts.isEmpty) {
            if let t = e.local?.text { texts.append(t) }
            if c.clipSeconds == nil, let l = e.local, l.isVideo { c.clipSeconds = l.endValue - l.startValue }
        }
        c.onScreenText = texts
        return c
    }

    /// The title YouTube gets: the title with the hashtags at the end (as many as fit).
    var fullYouTubeTitle: String {
        YouTubeText.title(youtubeTitle, tags: DefaultHashtags.parse(youtubeTags))
    }

    /// Saves the changes, then posts to one platform right away. The other keeps its scheduled time.
    func postNow(_ target: PostNowTarget) async {
        saving = true
        defer { saving = false }
        do {
            try await posts.update(current, title: title, publishAt: when, caption: caption, autoPost: autoPost,
                                   youtube: session.youtubeChannel != nil ? youtube : nil, youtubeTitle: fullYouTubeTitle,
                                   youtubeDescription: youtubeDescription, collaborators: collaborators)
            if target == .all {
                try await posts.postNow(id: post.id, all: true)
                CalendarLink.shared.show(Date())
            } else {
                try await posts.postNow(id: post.id, instagram: target == .instagram, youtube: target == .youtube)
                CalendarLink.shared.show(Date())
            }
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func saveToPhotos() async {
        savingToPhotos = true
        defer { savingToPhotos = false }
        do {
            let files = previewFiles.count == current.media.count ? previewFiles : try await PostFiles.download(current, posts: posts)
            for (file, m) in zip(files, current.media) {
                try await PostFiles.saveToPhotos(file, isVideo: m.isVideo)
            }
            savedToPhotos = true
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Downloads a post's files to the phone, and saves them to Photos.
enum PostFiles {
    static func download(_ post: Post, posts: PostsStore) async throws -> [URL] {
        var got: [URL] = []
        for m in post.media { got.append(try await download(m, posts: posts)) }
        return got
    }

    /// One of a post's files, downloaded to a temporary file.
    static func download(_ m: MediaRef, posts: PostsStore) async throws -> URL {
        let remote = try await posts.previewURL(for: m)
        let (tmp, response) = try await URLSession.shared.download(from: remote)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw APIError(code: "http_\(code)", message: "the server answered \(code).") }
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("post-\(UUID().uuidString.prefix(8)).\(m.type == "image" ? "jpg" : "mp4")")
        try FileManager.default.moveItem(at: tmp, to: dest)
        return dest
    }

    static func saveToPhotos(_ file: URL, isVideo: Bool) async throws {
        if isVideo { return try await ClipRenderer.saveToPhotos(file) }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw APIError(code: "photos_denied", message: "Clip Studio isn't allowed to save to Photos. Turn it on in Settings → Clip Studio → Photos.")
        }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.creationRequestForAssetFromImage(atFileURL: file)
        }
    }
}

/// Plays a post's video (or shows its photos). Downloads the file to the phone first,
/// which is more reliable than streaming it.
/// The Edit Post screen's video player. Owned by the screen (not the preview row), so scrolling
/// the preview off screen doesn't stop it or load it again.
@MainActor
final class PreviewPlayer: ObservableObject {
    @Published var player: AVPlayer?
    @Published var playing = false
    /// Which media the player is showing (the post's file keys).
    var key = ""
    /// The playhead and length, kept apart so only the scrubber redraws as it plays.
    let clock = PreviewClock()
    private var start = 0.0
    private var loopObserver: NSObjectProtocol?
    private var timeObserver: Any?

    /// Plays a file, or just the part from `start` to `end` (a trimmed clip), on a loop like Instagram.
    func load(_ url: URL, key: String, start: Double = 0, end: Double? = nil) {
        stop()
        self.key = key
        self.start = start
        let item = AVPlayerItem(url: url)
        if let end { item.forwardPlaybackEndTime = CMTime(seconds: end, preferredTimescale: 600) }
        let p = AVPlayer(playerItem: item)
        if start > 0 { p.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }
        loopObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                              object: item, queue: .main) { [weak self] _ in
            p.seek(to: CMTime(seconds: self?.start ?? 0, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            p.play()
        }
        timeObserver = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1.0 / 20, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.clock.time = max(0, t.seconds - self.start)
            }
        }
        clock.time = 0
        clock.length = end.map { $0 - start } ?? 0
        if end == nil {
            Task { [weak self] in
                let d = (try? await item.asset.load(.duration).seconds) ?? 0
                if let self, self.player === p, d.isFinite { self.clock.length = max(0, d - start) }
            }
        }
        player = p
    }

    func toggle() {
        guard let player else { return }
        if playing { player.pause() } else { player.play() }
        playing.toggle()
    }

    /// Moves the playhead (seconds from the start of the part that plays).
    func seek(to t: Double) {
        clock.time = t
        player?.seek(to: CMTime(seconds: start + t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func stop() {
        player?.pause()
        playing = false
        if let loopObserver { NotificationCenter.default.removeObserver(loopObserver) }
        loopObserver = nil
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        player = nil
        key = ""
        clock.time = 0
        clock.length = 0
    }
}

/// The preview's playhead and length.
@MainActor
final class PreviewClock: ObservableObject {
    @Published var time: Double = 0
    @Published var length: Double = 0
}

/// The clip's length, for the top corner of the preview.
struct PreviewLengthLabel: View {
    @ObservedObject var clock: PreviewClock

    var body: some View {
        Text(timecode(clock.length, tenths: true))
            .font(.caption.monospacedDigit().weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(.black.opacity(0.5), in: Capsule())
            .padding(8)
            .opacity(clock.length > 0 ? 1 : 0)
            .allowsHitTesting(false)
    }
}

/// A bar along the bottom of the preview with the playhead on a yellow dot showing the time.
/// Drag anywhere on it to move through the clip.
struct PreviewScrubBar: View {
    @ObservedObject var clock: PreviewClock
    let seek: (Double) -> Void
    @State private var dragging: Double?

    var body: some View {
        let length = max(clock.length, 0.01)
        let t = min(dragging ?? clock.time, length)
        GeometryReader { geo in
            let w = geo.size.width
            let x = CGFloat(t / length) * w
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.3)).frame(height: 4)
                Capsule().fill(Theme.accent).frame(width: max(0, x), height: 4)
                Text(timecode(t, tenths: true))
                    .font(.caption2.monospacedDigit().weight(.bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(Theme.accent, in: Capsule())
                    .fixedSize()
                    .position(x: min(max(x, 22), w - 22), y: geo.size.height / 2)
            }
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        let v = Double(min(max(0, g.location.x), w) / max(1, w)) * length
                        dragging = v
                        seek(v)
                    }
                    .onEnded { _ in dragging = nil }
            )
        }
        .frame(height: 36)
        .padding(.horizontal, 14)
        .padding(.bottom, 6)
        .opacity(clock.length > 0 ? 1 : 0)
    }
}

struct PostMediaPreview: View {
    let post: Post
    @Binding var files: [URL]
    @ObservedObject var holder: PreviewPlayer
    /// Which carousel item is showing (swipe left and right).
    var page: Binding<Int>? = nil
    @EnvironmentObject var posts: PostsStore
    @State private var loading = false
    @State private var failure: String?

    private var player: AVPlayer? { holder.player }
    private var playing: Bool { holder.playing }
    private var mediaKey: String { post.media.map(\.key).joined(separator: ",") }

    var body: some View {
        ZStack {  // a real container, so .task below runs once instead of restarting whenever the content switches
            if post.media.isEmpty {
                placeholder(post.state == .posted ? "Posted. The file was removed from the server after posting." : "No media attached.")
            } else if let failure {
                placeholder("Couldn't load the preview: \(failure)")
            } else if loading || files.isEmpty {
                VStack(spacing: 8) {
                    ProgressView()
                    Text("Loading preview…").font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 200)
            } else if post.media.count > 1 {
                carouselPager
            } else if post.media.first?.isVideo == true, let player {
                // A plain video layer with our own controls. Apple's full player inside this scrolling
                // form can lock the app up when you scroll while it plays.
                PlayerLayerView(player: player)
                    .aspectRatio(9 / 16, contentMode: .fit)
                    .frame(maxHeight: 420)
                    .frame(maxWidth: .infinity)
                    .background(Color.black)
                    .contentShape(Rectangle())
                    .onTapGesture { togglePlay() }
                    .overlay {
                        if !playing {
                            Image(systemName: "play.fill")
                                .font(.system(size: 30, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 72, height: 72)
                                .background(.black.opacity(0.45), in: Circle())
                                .allowsHitTesting(false)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if playing {
                            Image(systemName: "pause.fill")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(8)
                                .background(.black.opacity(0.45), in: Circle())
                                .padding(10)
                                .allowsHitTesting(false)
                        }
                    }
            } else {
                TabView {
                    ForEach(files, id: \.self) { file in
                        if let img = UIImage(contentsOfFile: file.path) {
                            Image(uiImage: img).resizable().scaledToFit()
                        } else {
                            placeholder("This file can't be shown.")
                        }
                    }
                }
                .tabViewStyle(.page)
                .frame(height: 380)
                .background(Color.black)
            }
        }
        .task(id: mediaKey) { await load() }
    }

    private func togglePlay() { holder.toggle() }

    private var pageBinding: Binding<Int> { page ?? .constant(0) }

    /// A carousel, one item at a time at 4:5: swipe for the next. Videos play on their page.
    private var carouselPager: some View {
        TabView(selection: pageBinding) {
            ForEach(Array(files.enumerated()), id: \.offset) { i, file in
                ZStack {
                    Color.black
                    if i < post.media.count, post.media[i].isVideo {
                        if pageBinding.wrappedValue == i, let player {
                            PlayerLayerView(player: player)
                                .contentShape(Rectangle())
                                .onTapGesture { togglePlay() }
                                .overlay {
                                    if !playing {
                                        Image(systemName: "play.fill")
                                            .font(.system(size: 30, weight: .semibold))
                                            .foregroundStyle(.white)
                                            .frame(width: 72, height: 72)
                                            .background(.black.opacity(0.45), in: Circle())
                                            .allowsHitTesting(false)
                                    }
                                }
                        } else {
                            ProgressView()
                        }
                    } else if let img = UIImage(contentsOfFile: file.path) {
                        Image(uiImage: img).resizable().scaledToFit()
                    } else {
                        placeholder("This file can't be shown.")
                    }
                }
                .tag(i)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .always))
        .aspectRatio(4 / 5, contentMode: .fit)
        .frame(maxHeight: 460)
        .frame(maxWidth: .infinity)
        .background(Color.black)
        .onChange(of: pageBinding.wrappedValue) { _, p in showPage(p) }
    }

    /// Loads the player for a carousel page's video (or stops it on a photo).
    private func showPage(_ p: Int) {
        guard p < files.count, p < post.media.count else { return }
        if post.media[p].isVideo {
            holder.load(files[p], key: mediaKey)
        } else {
            holder.stop()
            holder.key = mediaKey
        }
    }

    private func load() async {
        guard !post.media.isEmpty else { return }
        // Already loaded (scrolled back into view): keep what's there, still playing.
        if holder.key == mediaKey, !files.isEmpty { return }
        let isVideo = post.media.first?.isVideo == true
        loading = true
        failure = nil
        defer { loading = false }
        let got: [URL]
        do {
            got = try await PostFiles.download(post, posts: posts)
        } catch {
            failure = error.localizedDescription
            return
        }
        files = got
        if post.media.count > 1 {
            showPage(min(pageBinding.wrappedValue, got.count - 1))
        } else if isVideo, let first = got.first {
            holder.load(first, key: mediaKey)
        } else {
            holder.stop()
            holder.key = mediaKey
        }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 80).padding(.horizontal)
    }
}

/// Finds a clip's original video on this phone: in Photos, or its copy in Your footage.
enum ClipSource {
    /// `offset`: where the file starts in the original (the clip's times are moved by it).
    @MainActor
    static func find(_ plan: ClipPlan, postID: String? = nil) async -> (url: URL, assetID: String?, projectID: UUID?, offset: Double)? {
        // 1. The original in Photos.
        if !plan.assetId.isEmpty, let found = try? await SourceVideo.load(assetId: plan.assetId) {
            return (found, plan.assetId, nil, 0)
        }
        // 2. Its copy in Your footage (videos shared from Photos).
        if let id = plan.projectId.flatMap(UUID.init(uuidString:)), let project = ProjectStore.shared.project(id: id) {
            if let copy = ProjectStore.shared.videoFile(for: project) { return (copy, nil, id, 0) }
            if !project.assetID.isEmpty, let found = try? await SourceVideo.load(assetId: project.assetID) {
                return (found, project.assetID, id, 0)
            }
        }
        // 3. The stretch of footage this phone kept for the post.
        if let postID, let kept = KeptFootage.find(postID: postID) {
            return (kept.url, plan.assetId.isEmpty ? nil : plan.assetId,
                    plan.projectId.flatMap(UUID.init(uuidString:)), kept.offset)
        }
        return nil
    }
}

/// Reopens a scheduled video in the editor: from its original video in Photos when the app knows it
/// (trim, text and framing come back as you left them), otherwise from the scheduled video itself.
struct ClipReeditView: View {
    let post: Post
    let plan: ClipPlan?
    /// Changes made earlier on this visit to Edit Post, not saved yet.
    var pending: PendingClip? = nil
    /// When set, Done hands the edits back to Edit Post (its Save makes and uploads them).
    var onEdited: ((ClipSuggestion, VideoAnalysis, Bool) -> Void)? = nil
    /// The clip is item 1 of a carousel: edit it at 4:5 (its own carousel framing and text spot),
    /// like every carousel item. Its full-height framing (YouTube's copy) is left as it is.
    var inCarousel = false
    /// The title at the top: "Video 2" in a carousel, "Video" on its own.
    var editorTitle: String? = nil
    /// On-screen text from Ask Claude, put in once the editor is open (so Done lights up).
    var presetText: String? = nil
    @State private var presetApplied = false
    @EnvironmentObject var posts: PostsStore
    @State private var clip: ClipSuggestion
    @State private var analysis: VideoAnalysis?
    @State private var status: String
    @State private var progress: Double?
    @State private var failure: String?
    /// False when the original couldn't be found and you're editing the scheduled video instead.
    @State private var usingOriginal = true

    init(post: Post, plan: ClipPlan?, pending: PendingClip? = nil, inCarousel: Bool = false, presetText: String? = nil,
         editorTitle: String? = nil, onEdited: ((ClipSuggestion, VideoAnalysis, Bool) -> Void)? = nil) {
        self.editorTitle = editorTitle
        self.presetText = presetText
        self.post = post
        self.plan = plan
        self.pending = pending
        self.inCarousel = inCarousel
        self.onEdited = onEdited
        var c = plan?.suggestion ?? ClipSuggestion(start: 0, end: 1, title: post.title, why: "", onScreenText: "",
                                                   caption: post.caption, hashtags: [])
        if plan == nil { c.framing = Framing(zoom: 1) }
        c.coverSeconds = post.coverMs.map { Double($0) / 1000 }
        if let pending { c = pending.clip }
        _clip = State(initialValue: c)
        _analysis = State(initialValue: pending?.analysis)
        _usingOriginal = State(initialValue: pending?.usingOriginal ?? true)
        _status = State(initialValue: plan != nil ? "Finding the original video…" : "Downloading the video…")
    }

    /// The clip as the editor sees it in a carousel: its 4:5 framing and text spot in the usual places.
    private func carouselClip(_ analysis: VideoAnalysis) -> Binding<ClipSuggestion> {
        Binding(
            get: {
                var c = clip
                c.framing = clip.carouselFramingValue(source: analysis.sourceSize)
                c.textTop = clip.carouselTextTop
                return c
            },
            set: { clip = fromCarousel($0) }
        )
    }

    /// Back from the editor's 4:5 view: the framing and text spot are the carousel's; the full-height ones stay.
    private func fromCarousel(_ edited: ClipSuggestion) -> ClipSuggestion {
        var c = edited
        c.carouselFraming = edited.framing
        c.carouselTextTopSet = edited.textTop
        c.framing = clip.framing
        c.textTop = clip.textTop
        return c
    }

    var body: some View {
        ZStack {  // a real container, so .task below runs once
            if let analysis {
                VStack(spacing: 0) {
                    if plan == nil || !usingOriginal {
                        Text("Editing the scheduled video. Its on-screen text is already part of the picture.")
                            .font(.caption).foregroundStyle(.secondary).padding(.horizontal).padding(.top, 6)
                    }
                    ClipEditorView(clip: inCarousel ? carouselClip(analysis) : $clip, analysis: analysis, postID: post.id,
                                   showsCover: !post.isCarousel && !inCarousel, carouselItem: inCarousel,
                                   title: editorTitle,
                                   onSaveLater: onEdited.map { done -> (ClipSuggestion) -> Void in
                                       { edited in done(inCarousel ? fromCarousel(edited) : edited, analysis, usingOriginal) }
                                   }) { file, edited in
                        let latest = posts.posts.first { $0.id == post.id } ?? post
                        // A carousel also needs the clip at 4:5 (the tall one goes to YouTube).
                        var carousel: URL?
                        if latest.isCarousel {
                            carousel = try await ClipRenderer.renderCarousel(clip: edited, analysis: analysis) { _ in }
                        }
                        try await posts.replaceClip(latest, file: file, carouselFile: carousel, clip: edited,
                                                    sourceAssetID: usingOriginal ? analysis.sourceAssetID : nil,
                                                    sourceProjectID: usingOriginal ? analysis.sourceProjectID : nil)
                    }
                    .onAppear {
                        // After the editor notes how the clip started, so the new text counts as a change.
                        guard let t = presetText, !presetApplied, usingOriginal else { return }
                        presetApplied = true
                        DispatchQueue.main.async { clip.onScreenText = t }
                    }
                }
            } else if let failure {
                ContentUnavailableView {
                    Label("Can't reopen this video", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure)
                }
            } else {
                VStack(spacing: 14) {
                    if let progress { ProgressView(value: progress).frame(maxWidth: 240) } else { ProgressView() }
                    Text(status).font(.headline)
                    Text(plan != nil ? "Your trim, text and framing come back as you left them." : "This post doesn't know its original video, so you'll edit the scheduled one.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .padding()
            }
        }
        .navigationTitle(editorTitle ?? (post.title.isEmpty ? "Edit video" : post.title))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard analysis == nil, failure == nil else { return }
            do {
                var url: URL?
                var assetID: String?
                var projectID: UUID?
                var offset = 0.0
                if let plan, let found = await ClipSource.find(plan, postID: post.id) {
                    url = found.url
                    assetID = found.assetID
                    projectID = found.projectID
                    offset = found.offset
                }
                if url == nil {
                    // 3. Otherwise, the scheduled video itself.
                    usingOriginal = false
                    status = "Downloading the scheduled video…"
                    // A carousel keeps the clip at full height for YouTube: edit that one.
                    guard let m = post.youtubeMedia ?? post.media.first(where: \.isVideo) else {
                        throw APIError(code: "missing", message: "This post has no video.")
                    }
                    url = try await PostFiles.download(m, posts: posts)
                }
                var a = try await VideoAnalyzer.analyze(url: url!, minimumDuration: 1, requireAudio: false) { p, label in
                    Task { @MainActor in progress = p; status = label }
                }
                a.sourceAssetID = assetID
                a.sourceProjectID = projectID
                a.sourceOffset = offset
                if offset > 0, usingOriginal {
                    // Kept footage starts partway into the original: the clip's times move with it.
                    let end = clip.end
                    clip = clip.shifted(by: -offset)
                    clip.start = max(0, clip.start)
                    clip.end = max(clip.start + 1, end - offset)
                }
                if plan == nil || !usingOriginal {
                    // The scheduled video already has its trim, text and framing baked in.
                    clip.start = 0
                    clip.end = a.duration
                    clip.onScreenText = ""
                    clip.framing = Framing(zoom: 1)
                    clip.textTop = nil
                    clip.textStart = nil
                    clip.moreText = nil
                    clip.spokenCaptions = nil
                    clip.captionsOn = nil
                } else {
                    clip.end = min(clip.end, a.duration)
                }
                analysis = a
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

/// One item of Edit Post's preview, exactly as it will post: a file on the server shown as is,
/// or an original here (a carousel item, or the post's clip being re-edited) with its trim,
/// framing and text.
struct PreviewSpec: Hashable {
    enum Source: Hashable { case local(URL), remote(MediaRef) }
    var source: Source
    var isVideo: Bool
    var start: Double = 0
    var end: Double? = nil
    /// How the original sits in the frame (nil: the file is already finished, shown as is).
    var framing: Framing? = nil
    var sourceWidth: Double = 0
    var sourceHeight: Double = 0
    var text = ""
    var textColor: String? = nil
    var textTop: Double = Double(ClipRenderer.textTop)
    var textSeconds: Double = 0
    /// The vertical Reels shape; otherwise the carousel's 4:5.
    var tall = false
    /// When the first text comes up, and any more text and captions (seconds into the clip).
    var textStart: Double = 0.3
    var extras: [TimedText] = []

    var canvas: CGSize { tall ? Framing.canvas : Framing.carousel }
    var sourceSize: CGSize { CGSize(width: sourceWidth, height: sourceHeight) }
    var color: UIColor { (textColor.flatMap(TextColorChoice.init(rawValue:)) ?? TextDefaults.color).uiColor }
    var key: String { "\(source)|\(start)|\(end ?? -1)|\(framing.map { "\($0)" } ?? "")|\(text)|\(textColor ?? "")|\(textTop)|\(tall)" }
}

/// Edit Post's preview: the post as it will go out, following your changes before you save.
/// A carousel swipes item by item. Videos show their length at the top and a bar to drag through them.
struct PostItemsPreview: View {
    let specs: [PreviewSpec]
    @Binding var files: [String: URL]
    @Binding var page: Int
    @ObservedObject var holder: PreviewPlayer
    @EnvironmentObject var posts: PostsStore
    @State private var pictures: [String: UIImage] = [:]

    /// The item showing, when it's a video that's ready to play.
    private var playingSpec: PreviewSpec? {
        guard page < specs.count else { return nil }
        let spec = specs[page]
        return spec.isVideo && holder.player != nil && holder.key == spec.key ? spec : nil
    }

    var body: some View {
        Group {
            if specs.count > 1 {
                TabView(selection: $page) {
                    ForEach(Array(specs.enumerated()), id: \.offset) { i, spec in
                        pageView(spec, active: page == i).tag(i)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
            } else if let spec = specs.first {
                pageView(spec, active: true)
            }
        }
        .aspectRatio(specs.count == 1 && specs[0].tall ? 9 / 16 : 4 / 5, contentMode: .fit)
        // On top of the pager rather than inside it, so dragging the bar moves through the video
        // and swiping anywhere above it moves between items.
        .overlay(alignment: .topTrailing) {
            if playingSpec != nil { PreviewLengthLabel(clock: holder.clock) }
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 6) {
                if specs.count > 1 { pageDots }
                // Always there (just hidden on a photo or while loading), so the dots stay put.
                PreviewScrubBar(clock: holder.clock) { holder.seek(to: $0) }
                    .opacity(playingSpec != nil ? 1 : 0)
                    .allowsHitTesting(playingSpec != nil)
            }
            .transaction { $0.animation = nil }
        }
        .frame(maxHeight: 460)
        .frame(maxWidth: .infinity)
        .background(Color.black)
        .onChange(of: page) { _, p in Task { await show(p) } }
        .task(id: specs.map(\.key)) {
            if page >= specs.count { page = max(0, specs.count - 1) }
            await show(page)
            await loadPictures()
        }
    }

    @ViewBuilder
    private func pageView(_ spec: PreviewSpec, active: Bool) -> some View {
        ZStack {
            Color.black
            if spec.isVideo {
                if active, let player = holder.player, holder.key == spec.key {
                    Group {
                        if let framing = spec.framing {
                            ClockedFramedPreview(player: player, spec: spec, framing: framing, clock: holder.clock,
                                                 onTap: { holder.toggle() })
                        } else {
                            // A posted file in a carousel that isn't 4:5 yet (the clip from when it was a
                            // Reel): shown filling the 4:5 frame, the way it's made when you save.
                            PlayerLayerView(player: player, fill: !spec.tall)
                                .clipped()
                                .contentShape(Rectangle())
                                .onTapGesture { holder.toggle() }
                        }
                    }
                    .overlay {
                        if !holder.playing {
                            Image(systemName: "play.fill")
                                .font(.system(size: 30, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 72, height: 72)
                                .background(.black.opacity(0.45), in: Circle())
                                .allowsHitTesting(false)
                        }
                    }
                } else {
                    ProgressView()
                }
            } else if let image = pictures[spec.key] {
                if spec.tall || spec.framing != nil {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                }
            } else {
                ProgressView()
            }
        }
    }

    /// Which item is showing, above the scrub bar.
    private var pageDots: some View {
        HStack(spacing: 6) {
            ForEach(specs.indices, id: \.self) { i in
                Circle()
                    .fill(i == page ? Color.white : Color.white.opacity(0.4))
                    .frame(width: 7, height: 7)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(.black.opacity(0.35), in: Capsule())
        .allowsHitTesting(false)
    }

    /// The file for an item: the original here, or a downloaded copy of the posted file.
    private func file(for spec: PreviewSpec) async -> URL? {
        switch spec.source {
        case .local(let url): return url
        case .remote(let m):
            if let f = files[m.key], FileManager.default.fileExists(atPath: f.path) { return f }
            guard let f = try? await PostFiles.download(m, posts: posts) else { return nil }
            files[m.key] = f
            return f
        }
    }

    /// Plays the video on this page (or stops the player on a photo).
    private func show(_ p: Int) async {
        guard p < specs.count else { return }
        let spec = specs[p]
        guard spec.isVideo else { holder.stop(); return }
        if holder.key == spec.key, holder.player != nil { return }
        guard let url = await file(for: spec), page == p || specs.count == 1 else { return }
        holder.load(url, key: spec.key, start: spec.start, end: spec.end)
    }

    private func loadPictures() async {
        for spec in specs where !spec.isVideo && pictures[spec.key] == nil {
            guard let url = await file(for: spec), let image = UIImage(contentsOfFile: url.path) else { continue }
            if let framing = spec.framing {
                pictures[spec.key] = ExtraMedia.framed(image, framing: framing, source: image.size, canvas: spec.canvas, width: 900)
            } else {
                pictures[spec.key] = image
            }
        }
    }
}

/// A framed original with its on-screen text, shown while it's on screen in the clip (follows the playhead).
struct ClockedFramedPreview: View {
    let player: AVPlayer
    let spec: PreviewSpec
    let framing: Framing
    @ObservedObject var clock: PreviewClock
    let onTap: () -> Void

    var body: some View {
        FramedPreview(player: player, source: spec.sourceSize, framing: .constant(framing),
                      text: spec.text, textColor: spec.color,
                      showText: clock.time >= spec.textStart && (spec.textSeconds <= 0 || clock.time <= spec.textSeconds),
                      textTop: nil, canvas: spec.canvas, interactive: false,
                      extras: spec.extras.enumerated().map { i, t in
                          PreviewOverlay(id: "\(i)", text: t, visible: t.alpha(at: clock.time) > 0)
                      },
                      onTap: onTap)
    }
}

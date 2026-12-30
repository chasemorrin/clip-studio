import SwiftUI

private let whenFormat: Date.FormatStyle = .dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()

/// What to post right away: one platform (the other keeps its scheduled time), or everything
/// that's switched on for the post (the whole post moves to now).
enum PostNowTarget { case instagram, youtube, all }

/// Schedule one clip: makes it (if needed), uploads it and puts it on the calendar.
struct ScheduleSheet: View {
    @Binding var clip: ClipSuggestion
    let analysis: VideoAnalysis

    @EnvironmentObject var posts: PostsStore
    @EnvironmentObject var session: SessionStore
    @Environment(\.dismiss) private var dismiss
    @State private var when = Date().addingTimeInterval(3600)
    @State private var nextSlot: Date?
    @State private var autoPost = true
    @State private var youtube = false
    @State private var youtubeTitle = ""
    @State private var youtubeTags = ""
    @State private var pushBack = false
    @State private var working: String?
    @State private var progress: Double?
    @State private var error: String?
    @State private var collaborators: [String] = []

    private var instagramConnected: Bool { session.instagramUsername != nil }
    private var toYouTube: Bool { youtube && session.youtubeChannel != nil }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent(clip.title, value: String(format: "%.0f s", clip.length))
                }
                WhenSection(when: $when, nextSlot: nextSlot,
                            postNow: (instagramConnected && autoPost) || toYouTube ? { schedule(now: .all) } : nil,
                            busy: working != nil)
                PushBackSection(day: when, excluding: IdeaLink.shared.idea?.id, isOn: $pushBack)
                InstagramPostSection(autoPost: $autoPost, busy: working != nil,
                                     postNow: { schedule(now: .instagram) }, captionText: clip.fullCaption,
                                     collaborators: $collaborators)
                YouTubeOptionsSection(isOn: $youtube, title: $youtubeTitle, busy: working != nil,
                                      postNow: { schedule(now: .youtube) }, hashtags: $youtubeTags,
                                      compact: true)
                Section {
                    Label("This closes right away and saves in the background. Watch the bar at the top.",
                          systemImage: "arrow.up.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if !clip.carousel.isEmpty {
                    Section {
                        Label("Carousel of \(clip.carousel.count + 1) on Instagram, at 4:5. YouTube gets the clip at full height. Instagram shows the first item as the cover.",
                              systemImage: "square.stack")
                            .font(.footnote)
                    }
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Schedule clip")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(working != nil) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Schedule") { schedule() }.disabled(working != nil)
                }
            }
            .interactiveDismissDisabled(working != nil)
            .workingOverlay(working, progress: progress)
            .task {
                await posts.refresh()
                nextSlot = PostingSchedule.nextSlots(1, taken: posts.takenDays).first
                if let nextSlot { when = nextSlot }
                // Made from an idea planned on the calendar: keep its day.
                if let planned = IdeaLink.shared.idea?.publishAt, planned > Date() { when = planned }
                // Started from the Calendar's + on a day: use that day.
                if let planned = IdeaLink.shared.plannedTime { when = planned }
                autoPost = session.instagramByDefault
                youtube = session.youtubeByDefault
                if youtubeTitle.isEmpty { youtubeTitle = clip.youtubeTitle ?? clip.title }
                if youtubeTags.isEmpty { youtubeTags = DefaultHashtags.format(clip.youtubeHashtags ?? clip.hashtags) }
            }
        }
    }

    /// Hands the work to the background job line and closes right away; the bar at the top shows progress.
    private func schedule(now: PostNowTarget? = nil) {
        error = nil
        let ytTags = DefaultHashtags.parse(youtubeTags)
        clip.youtubeHashtags = ytTags == clip.hashtags ? nil : ytTags
        clip.youtubeTitle = youtubeTitle == clip.title ? nil : youtubeTitle
        let snapshot = clip
        let work = PostJobs.scheduleClip(snapshot, analysis: analysis, posts: posts, at: when,
                                         autoPost: instagramConnected && autoPost, youtube: toYouTube,
                                         youtubeTitle: YouTubeText.title(youtubeTitle, tags: ytTags),
                                         now: now, pushBack: now == nil && pushBack, collaborators: collaborators)
        JobCenter.shared.add(snapshot.title, clipID: snapshot.id, work: work)
        clip.scheduledFor = now == nil ? when : Date()
        dismiss()
        CalendarLink.shared.show(now == nil ? when : Date())
    }
}

/// "When": the date (with dots on busy days) and time, plus a shortcut to the next open posting slot.
struct WhenSection: View {
    @Binding var when: Date
    var nextSlot: Date? = nil
    var earliest: Date = Date()
    var excluding: String? = nil
    /// Posts to everything that's switched on (Instagram and/or YouTube) right away, dated today.
    var postNow: (() -> Void)? = nil
    var busy = false

    var body: some View {
        Section {
            PostDateField(date: $when, earliest: earliest, excluding: excluding)
            if let nextSlot, abs(nextSlot.timeIntervalSince(when)) > 60 {
                Button("Use next open slot: \(nextSlot.formatted(whenFormat))") { when = nextSlot }
            }
            if let postNow {
                Button(action: postNow) {
                    Label("Post now", systemImage: "paperplane.fill")
                }
                .disabled(busy)
            }
        } header: {
            Text("When")
        } footer: {
            Text(postNow != nil ? "Post now sends it to Instagram and YouTube (whichever are on) right away and puts it on today. Change your posting days and time in Settings."
                 : "Change your posting days and time in Settings.")
        }
    }
}

/// Instagram: post automatically at the time above, its status, and post now.
/// Up to 3 people invited as collaborators: the post also shows on their profile (and to their followers)
/// once they accept the invite in Instagram. Suggests your saved @handles as you type.
struct CollaboratorsField: View {
    @Binding var names: [String]
    @AppStorage(FriendHandles.storageKey) private var handlesJSON = "[]"
    @State private var typing = ""
    /// The name being typed is already in `names` (so Save keeps it even without pressing return).
    @State private var draft: String?
    @FocusState private var focused: Bool
    static let max = 3

    /// The names shown as bubbles: everything but the one still being typed.
    private var committed: [String] { names.filter { $0 != draft } }

    private var query: String { typing.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "@", with: "").lowercased() }
    private var suggestions: [FriendHandle] {
        let all = FriendHandles.decode(handlesJSON).filter { !committed.contains($0.handle) }
        guard !query.isEmpty else { return focused ? Array(all.prefix(6)) : [] }
        return Array(all.filter { $0.handle.contains(query) || $0.name.lowercased().contains(query) }.prefix(6))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Collaborators").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Text("\(committed.count) of \(Self.max)").font(.caption2).foregroundStyle(.tertiary)
            }
            if !committed.isEmpty {
                HStack(spacing: 6) {
                    ForEach(committed, id: \.self) { n in
                        HStack(spacing: 4) {
                            Text("@\(n)").font(.footnote.weight(.medium))
                            Button { names.removeAll { $0 == n } } label: {
                                Image(systemName: "xmark.circle.fill").font(.footnote)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Remove @\(n)")
                        }
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Theme.accent.opacity(0.18), in: Capsule())
                    }
                }
            }
            if committed.count < Self.max {
                TextField("Add @username", text: $typing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .onSubmit { add(query) }
                    .onChange(of: typing) { _, v in
                        // A space or comma ends a name, like Instagram's own field.
                        if v.hasSuffix(" ") || v.hasSuffix(",") { add(query) } else { updateDraft() }
                    }
                    .onChange(of: focused) { _, on in if !on { add(query) } }
                if !suggestions.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(suggestions) { h in
                                Button { add(h.handle) } label: {
                                    Text(h.name.isEmpty ? "@\(h.handle)" : "\(h.name) · @\(h.handle)")
                                        .font(.caption)
                                        .padding(.horizontal, 8).padding(.vertical, 4)
                                        .background(Color.secondary.opacity(0.15), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            Text("They get an invite in Instagram; once they accept, the post shows on their profile too.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private static func valid(_ n: String) -> Bool { n.range(of: "^[a-z0-9._]{1,30}$", options: .regularExpression) != nil }

    /// Keeps what's being typed in the list as it's typed, so it's saved even if you tap Save straight away.
    private func updateDraft() {
        if let d = draft { names.removeAll { $0 == d }; draft = nil }
        let n = query
        guard Self.valid(n), !names.contains(n), names.count < Self.max else { return }
        names.append(n)
        draft = n
    }

    private func add(_ raw: String) {
        if let d = draft { names.removeAll { $0 == d }; draft = nil }
        let n = raw.trimmingCharacters(in: CharacterSet(charactersIn: " ,@")).lowercased()
        typing = ""
        guard names.count < Self.max, !n.isEmpty, !names.contains(n), Self.valid(n) else { return }
        names.append(n)
    }
}

struct InstagramPostSection: View {
    @Binding var autoPost: Bool
    /// The post's current state, on the Calendar's edit page.
    var post: Post? = nil
    var busy = false
    var postNow: (() -> Void)? = nil
    /// The caption, shown read-only (scheduling a clip: it's edited in the clip editor)…
    var captionText: String? = nil
    /// …or editable (the Calendar's edit page).
    var caption: Binding<String>? = nil
    /// Instagram usernames to invite as collaborators.
    var collaborators: Binding<[String]>? = nil
    @EnvironmentObject var session: SessionStore

    private var connected: Bool { session.instagramUsername != nil }
    private var posted: Bool { post?.state == .posted }

    @ViewBuilder
    private var captionRow: some View {
        if let caption {
            VStack(alignment: .leading, spacing: 4) {
                Text("Caption").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                CaptionEditor(text: caption, minHeight: 120)
                if caption.wrappedValue.contains("[") {
                    Text("Fill in the [brackets] before it posts.").font(.caption).foregroundStyle(.orange)
                }
            }
        } else if let captionText {
            VStack(alignment: .leading, spacing: 4) {
                Text("Caption").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(captionText).font(.callout)
                if captionText.contains("[") {
                    Text("Fill in the [brackets] before it posts.").font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }

    var body: some View {
        Section {
            Toggle(isOn: $autoPost) {
                Label("Post automatically", systemImage: "camera")
            }
            .disabled(!connected || posted)
            captionRow
            if let collaborators {
                CollaboratorsField(names: collaborators)
                    .disabled(posted)
                if let note = post?.collaboratorsNote {
                    Text(note).font(.caption).foregroundStyle(.orange)
                }
            }
            if let post, post.state != .notAutoPosting {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Status").foregroundStyle(.secondary)
                        Spacer()
                        StatusPill(state: post.state)
                    }
                    if let e = post.postError {
                        Text(e).font(.footnote).foregroundStyle(post.state == .failed ? Color.red : Color.orange)
                    }
                    if let link = post.permalink {
                        Link("Open on Instagram", destination: link).font(.footnote)
                    }
                }
            }
            if let postNow, connected, !posted, post?.state != .posting {
                Button(action: postNow) {
                    Label("Post to Instagram now", systemImage: "paperplane.fill")
                }
                .disabled(busy)
            }
        } header: {
            Text("Instagram")
        } footer: {
            if !connected {
                Text("Connect Instagram in Settings to post automatically. Until then it stays on your calendar as a reminder.")
            } else if !posted {
                Text("Posts within 5 minutes of the time above. Post now skips the wait; usually live in 1–3 minutes.")
            }
        }
    }
}

/// YouTube: the same layout as Instagram, plus the Short's title.
struct YouTubeOptionsSection: View {
    @Binding var isOn: Bool
    @Binding var title: String
    /// The post's YouTube status, on the Calendar's edit page.
    var status: Post.YouTubeStatus? = nil
    var busy = false
    var postNow: (() -> Void)? = nil
    /// The Short's hashtags (copied from Instagram; can be changed here).
    var hashtags: Binding<String>? = nil
    /// Shows just "Title on YouTube" (title with hashtags) instead of separate title and hashtag fields.
    var compact = false
    /// With `compact`: lets you edit "Title on YouTube" directly (the Calendar's edit page).
    var editableTitle = false
    /// The Instagram caption, for "Copy Instagram caption" into the title.
    var instagramCaption: String? = nil
    @EnvironmentObject var session: SessionStore

    private var connected: Bool { session.youtubeChannel != nil }
    private var posted: Bool { status?.state == .posted }

    var body: some View {
        Section {
            Toggle(isOn: $isOn) {
                Label {
                    Text("Post automatically")
                } icon: {
                    Image(systemName: "play.rectangle").foregroundStyle(.red)
                }
            }
            .tint(.red)
            .disabled(!connected || posted)
            // The title always shows, even with posting switched off (it's kept for later).
            do {
                if !compact, let copy = copyCaption {
                    HStack {
                        Text("Title").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Spacer()
                        Button("Copy Instagram caption", action: copy)
                            .font(.footnote)
                            .buttonStyle(.borderless)
                            .tint(.red)
                    }
                }
                if compact, let hashtags {
                    YouTubeTitlePreview(base: title, tags: DefaultHashtags.parse(hashtags.wrappedValue),
                                        edit: editableTitle && !posted ? fullTitle(hashtags) : nil,
                                        copyCaption: copyCaption)
                } else {
                    TextField("YouTube title", text: $title, axis: .vertical)
                        .lineLimit(1...3)
                        .disabled(posted)
                        .onChange(of: title) { _, v in if v.count > 100 { title = String(v.prefix(100)) } }
                    if let hashtags {
                        HashtagField(text: hashtags, label: "YouTube hashtags")
                            .disabled(posted)
                        if !posted {
                            YouTubeTitlePreview(base: title, tags: DefaultHashtags.parse(hashtags.wrappedValue))
                        }
                    }
                }
            }
            if let status, status.isOn {
                YouTubeStatusView(status: status)
            }
            if let postNow, connected, !posted, status?.state != .uploading {
                Button(action: postNow) {
                    Label("Post to YouTube now", systemImage: "paperplane.fill")
                        .foregroundStyle(busy ? Color.secondary : Color.red)
                }
                .disabled(busy)
            }
        } header: {
            Text("YouTube Shorts")
        } footer: {
            if !connected {
                Text("Connect YouTube in Settings to post Shorts too.")
            } else if !posted {
                Text(isOn ? "Same time as Instagram. The hashtags go at the end of the title, the way they go at the end of the Instagram caption."
                          : "Post now works even when this is off.")
            }
        }
    }
}

/// A post's YouTube status: where it is, any error, and a link once it's up.
extension YouTubeOptionsSection {
    /// Copies the Instagram caption into the title, when there's one to copy.
    var copyCaption: (() -> Void)? {
        guard let instagramCaption, status?.state != .posted,
              !instagramCaption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let t = $title, h = hashtags
        return {
            t.wrappedValue = DefaultHashtags.youtubeTitle(fromCaption: instagramCaption)
            // Bring Instagram's hashtags along too (they go at the end of the title).
            let tags = DefaultHashtags.split(instagramCaption).tags
            if !tags.isEmpty { h?.wrappedValue = DefaultHashtags.format(tags) }
        }
    }

    /// The title with its hashtags as one editable string; edits split back into title and hashtags.
    func fullTitle(_ hashtags: Binding<String>) -> Binding<String> {
        Binding(
            get: { YouTubeText.fullTitle(title, tags: DefaultHashtags.parse(hashtags.wrappedValue)) },
            set: { v in
                let parts = YouTubeText.split(v)
                let tags = DefaultHashtags.format(parts.tags)
                // Only write real changes, so the two boxes can't keep updating each other.
                if title != parts.base { title = parts.base }
                if hashtags.wrappedValue != tags { hashtags.wrappedValue = tags }
            })
    }
}

struct YouTubeStatusView: View {
    let status: Post.YouTubeStatus

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Status").foregroundStyle(.secondary)
                Spacer()
                YouTubePill(status: status)
            }
            if let e = status.error {
                Text(e).font(.footnote).foregroundStyle(status.state == .failed ? Color.red : Color.orange)
            }
            if status.state == .posted, status.privacy == "private" {
                Text("YouTube kept it private (Clip Studio isn't approved by Google yet). Make it public in the YouTube app.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let url = status.url {
                Link("Open on YouTube", destination: url).font(.footnote).foregroundStyle(.red)
            }
        }
    }
}

struct YouTubePill: View {
    let status: Post.YouTubeStatus

    var body: some View {
        let (text, color): (String, Color) = {
            switch status.state {
            case .off: return ("Off", .gray)
            case .scheduled: return ("Scheduled", .red)
            case .uploading: return ("Uploading…", .blue)
            case .posted: return status.privacy == "private" ? ("Private", Color.orange) : ("Posted", Color.green)
            case .failed: return ("Failed", .red)
            }
        }()
        HStack(spacing: 3) {
            Image(systemName: "play.rectangle.fill").font(.caption2)
            Text(text)
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .foregroundStyle(color)
        .background(color.opacity(0.14), in: Capsule())
    }
}

/// Shown when the chosen day already has a post: lists it and offers to push it (and any post
/// in the way) back to the next open posting slot.
struct PushBackSection: View {
    let day: Date
    var excluding: String? = nil
    @Binding var isOn: Bool
    /// True outside a Form: draws the same rows in a plain stack.
    var plain = false
    @EnvironmentObject var posts: PostsStore

    var body: some View {
        let others = posts.conflicts(on: day, excluding: excluding)
        if !others.isEmpty {
            if plain {
                VStack(alignment: .leading, spacing: 8) {
                    header(others.count).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    rows(others)
                    footer.font(.caption).foregroundStyle(.secondary)
                }
                .padding(10)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            } else {
                Section {
                    rows(others)
                } header: {
                    header(others.count)
                } footer: {
                    footer
                }
            }
        }
    }

    private func header(_ count: Int) -> Text {
        Text(count == 1 ? "Already scheduled this day" : "\(count) already scheduled this day")
    }

    private var footer: Text {
        Text(isOn
             ? "Each moves to your next open posting slot, and any post in the way moves along too."
             : "Turn on to give this day to this post and move the others later.")
    }

    @ViewBuilder
    private func rows(_ others: [Post]) -> some View {
        ForEach(others) { p in
            LabeledContent(p.title.isEmpty ? "Untitled" : p.title,
                           value: p.publishAt?.formatted(date: .omitted, time: .shortened) ?? "")
        }
        Toggle("Push scheduled posts back", isOn: $isOn)
        if isOn {
            ForEach(posts.pushBackPlan(from: day, excluding: excluding)) { m in
                HStack {
                    Text(m.post.title.isEmpty ? "Untitled" : m.post.title).lineLimit(1)
                    Spacer()
                    Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                    Text(m.to.formatted(whenFormat)).foregroundStyle(.secondary)
                }
                .font(.footnote)
            }
        }
    }
}

/// Schedule every kept clip at once, one per open posting slot.
struct BatchScheduleSheet: View {
    @ObservedObject var model: ProjectModel
    let analysis: VideoAnalysis

    @EnvironmentObject var posts: PostsStore
    @EnvironmentObject var session: SessionStore
    @Environment(\.dismiss) private var dismiss
    @State private var times: [UUID: Date] = [:]
    @State private var autoPost = true
    @State private var youtube = false
    @State private var working: String?
    @State private var progress: Double?
    @State private var error: String?
    @State private var done = 0

    private var pending: [ClipSuggestion] { model.clips.filter { $0.keep && $0.scheduledFor == nil } }
    private var instagramConnected: Bool { session.instagramUsername != nil }

    var body: some View {
        NavigationStack {
            Form {
                if pending.isEmpty {
                    Section {
                        Text(done > 0 ? "All \(done) clips are scheduled." : "Star the clips you want, then come back here.")
                    }
                } else {
                    Section {
                        ForEach(pending) { c in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(c.title).font(.headline)
                                    Spacer()
                                    Text(String(format: "%.0f s", c.length)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                                PostDateField(date: time(for: c.id))
                                    .font(.subheadline)
                                if c.caption.contains("[") {
                                    Text("Caption still has [brackets] to fill in.").font(.caption).foregroundStyle(.orange)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    } header: {
                        Text("\(pending.count) starred clips")
                    } footer: {
                        Text("Each clip gets its own open posting day. Change your posting days and time in Settings.")
                    }
                    Section {
                        Toggle(isOn: $autoPost) { Label("Post to Instagram", systemImage: "camera") }
                            .disabled(!instagramConnected)
                        Toggle(isOn: $youtube) { Label("Post to YouTube Shorts", systemImage: "play.rectangle") }
                            .tint(.red)
                            .disabled(session.youtubeChannel == nil)
                    } footer: {
                        if !instagramConnected { Text("Connect Instagram in Settings to post automatically.") }
                        else if session.youtubeChannel == nil { Text("Connect YouTube in Settings to post Shorts too.") }
                        else if youtube { Text("Each Short uses the clip's YouTube title with its hashtags at the end. You can change it per post in Calendar.") }
                    }
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
            }
            .navigationTitle("Schedule clips")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(pending.isEmpty ? "Done" : "Cancel") { dismiss() }.disabled(working != nil) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Schedule \(pending.count)") { run() }
                        .disabled(working != nil || pending.isEmpty)
                }
            }
            .interactiveDismissDisabled(working != nil)
            .workingOverlay(working, progress: progress)
            .task {
                await posts.refresh()
                let slots = PostingSchedule.nextSlots(pending.count, taken: posts.takenDays)
                for (c, slot) in zip(pending, slots) { times[c.id] = slot }
                autoPost = session.instagramByDefault
                youtube = session.youtubeByDefault
            }
        }
    }

    private func time(for id: UUID) -> Binding<Date> {
        Binding(get: { times[id] ?? Date().addingTimeInterval(3600) }, set: { times[id] = $0 })
    }

    /// Adds one background job per clip and closes; the bar at the top shows progress.
    private func run() {
        error = nil
        for c in pending {
            guard let i = model.clips.firstIndex(where: { $0.id == c.id }) else { continue }
            let clip = model.clips[i]
            let when = times[c.id] ?? Date().addingTimeInterval(3600)
            let ytTitle = YouTubeText.title(clip.youtubeTitle ?? clip.title, tags: clip.youtubeHashtags ?? clip.hashtags)
            JobCenter.shared.add(clip.title, clipID: clip.id,
                                 work: PostJobs.scheduleClip(clip, analysis: analysis, posts: posts, at: when,
                                                             autoPost: autoPost && instagramConnected,
                                                             youtube: youtube && session.youtubeChannel != nil,
                                                             youtubeTitle: ytTitle))
            model.clips[i].scheduledFor = when
        }
        let first = pending.compactMap { times[$0.id] }.min()
        dismiss()
        if let first { CalendarLink.shared.show(first) }
    }
}

// MARK: - Ask Claude about a post

/// What Claude is told about the post being edited (including edits not saved yet).
struct PostCoachContext {
    var title = ""
    var notes = ""
    var pillar = ""
    var caption = ""
    var onScreenText: [String] = []
    var youtubeOn = false
    var youtubeTitle = ""
    var when = Date()
    var videos = 0
    var photos = 0
    var clipSeconds: Double?
    var collaborators: [String] = []

    var description: String {
        let fmt = DateFormatter()
        fmt.dateFormat = "EEEE MMM d, h:mm a"
        var lines: [String] = []
        if !title.isEmpty { lines.append("Working title: \(title)") }
        if !pillar.isEmpty { lines.append("Content type: \(pillar)") }
        if !notes.isEmpty { lines.append("His notes about it: \(notes)") }
        let kind: String
        if videos + photos > 1 {
            kind = "Carousel of \(videos + photos) items: \(videos) video(s), \(photos) photo(s)"
        } else {
            kind = videos == 1 ? "A single video (Reel)" : "A single photo"
        }
        lines.append("Format: \(kind)")
        if let s = clipSeconds { lines.append("Clip length: \(Int(s.rounded())) seconds") }
        let texts = onScreenText.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let quoted = texts.map { "\u{201C}" + $0 + "\u{201D}" }
        lines.append("On-screen text: " + (texts.isEmpty ? "(none)" : quoted.joined(separator: " / ")))
        lines.append("Instagram caption: " + (caption.isEmpty ? "(empty)" : "\n\(caption)"))
        lines.append("Also posting as a YouTube Short: " + (youtubeOn ? "yes, titled: " + youtubeTitle : "no"))
        if !collaborators.isEmpty { lines.append("Collaborators invited: \(collaborators.map { "@\($0)" }.joined(separator: ", "))") }
        lines.append("Scheduled for: \(fmt.string(from: when))")
        return lines.joined(separator: "\n")
    }
}

/// Claude's last answer for a post, kept on this phone so you can look at it again without asking again.
struct PostCoachResult: Codable {
    var answer: [String: [String]]
    var date: Date
}

enum PostCoachHistory {
    private static func key(_ postID: String) -> String { "postCoach.\(postID)" }
    static func load(_ postID: String) -> PostCoachResult? {
        guard let d = UserDefaults.standard.data(forKey: key(postID)) else { return nil }
        return try? JSONDecoder().decode(PostCoachResult.self, from: d)
    }
    static func save(_ r: PostCoachResult, for postID: String) {
        if let d = try? JSONEncoder().encode(r) { UserDefaults.standard.set(d, forKey: key(postID)) }
    }
}

/// Ask Claude, at the bottom of Edit Post: one answer that rates the post and suggests text and a caption.
struct PostCoachSheet: View {
    let postID: String
    let context: PostCoachContext
    let editable: Bool
    /// The post's clip can take new on-screen text in the clip editor (it's made from the original video).
    let canSetText: Bool
    /// Show this earlier answer instead of asking again.
    var previous: PostCoachResult? = nil
    var onAnswer: (PostCoachResult) -> Void = { _ in }
    var useCaption: (String) -> Void
    var useYouTubeTitle: (String) -> Void
    var useText: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var loading = false
    @State private var error: String?
    @State private var result: PostCoachResult?
    @State private var used: Set<String> = []

    private var answer: [String: [String]] { result?.answer ?? [:] }
    private func first(_ k: String) -> String { answer[k]?.first ?? "" }

    var body: some View {
        NavigationStack {
            List {
                if loading {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Claude is checking this post and writing ideas…").foregroundStyle(.secondary)
                    }
                } else if let error {
                    Section {
                        Text(error).foregroundStyle(.orange)
                        Button("Try again") { Task { await run() } }
                    }
                } else if result != nil {
                    rating
                    suggestions
                    if let r = result {
                        Section {
                            Button("Ask again", systemImage: "arrow.clockwise") { Task { await run() } }
                        } footer: {
                            Text("From \(r.date.formatted(date: .abbreviated, time: .shortened)). Asking again reads the post as it is now.")
                        }
                    }
                }
            }
            .navigationTitle("Ask Claude")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .task {
            if let previous { result = previous } else if result == nil { await run() }
        }
    }

    @ViewBuilder private var rating: some View {
        let score = min(10, Int(first("score").filter(\.isNumber)) ?? 0)
        Section {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(score)").font(.system(size: 54, weight: .bold, design: .rounded))
                    .foregroundStyle(score >= 8 ? .green : score >= 5 ? .yellow : .orange)
                Text("/ 10").font(.title3).foregroundStyle(.secondary)
                Spacer()
            }
            if !first("verdict").isEmpty { Text(first("verdict")) }
        } header: {
            Text("Post strength")
        } footer: {
            Text(ResultsStore.shared.insights == nil ? "Rated on general know-how. It gets sharper once What's working has read your results."
                 : "Compared with what's worked in your own results.")
        }
        if let s = answer["strength"], !s.isEmpty {
            Section("What's working") { ForEach(s, id: \.self) { Label($0, systemImage: "checkmark.circle") } }
        }
        if let s = answer["improve"], !s.isEmpty {
            Section("To make it stronger") { ForEach(s, id: \.self) { Label($0, systemImage: "arrow.up.circle") } }
        }
    }

    @ViewBuilder private var suggestions: some View {
        if let texts = answer["text"], !texts.isEmpty {
            Section {
                ForEach(texts, id: \.self) { t in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(t).font(.headline)
                        if editable {
                            Button {
                                if !canSetText { UIPasteboard.general.string = t }
                                dismiss()
                                useText(t)
                            } label: {
                                Label(canSetText ? "Use this text" : "Copy and open the editor",
                                      systemImage: canSetText ? "textformat" : "doc.on.doc")
                            }
                            .font(.footnote)
                            .buttonStyle(.borderless)
                        }
                    }
                    .padding(.vertical, 2)
                }
            } header: { Text("On-screen text") } footer: {
                if editable {
                    Text(canSetText ? "Opens the clip editor with this text in place. Tap Done there, then Save."
                         : "This video's text is already part of the picture, so paste it into the editor's text.")
                }
            }
        }
        if !first("caption").isEmpty {
            Section("Caption") {
                Text(first("caption")).textSelection(.enabled)
                if editable {
                    Button(used.contains("caption") ? "Using this caption" : "Use this caption",
                           systemImage: used.contains("caption") ? "checkmark" : "text.quote") {
                        useCaption(first("caption")); used.insert("caption")
                    }
                    .disabled(used.contains("caption"))
                }
            }
        }
        if context.youtubeOn, !first("youtube_title").isEmpty {
            Section("YouTube title") {
                Text(first("youtube_title"))
                if editable {
                    Button(used.contains("yt") ? "Using this title" : "Use this title",
                           systemImage: used.contains("yt") ? "checkmark" : "play.rectangle") {
                        useYouTubeTitle(first("youtube_title")); used.insert("yt")
                    }
                    .disabled(used.contains("yt"))
                }
            }
        }
    }

    private func run() async {
        loading = true
        error = nil
        used = []
        defer { loading = false }
        let results = ResultsStore.shared
        if results.insights == nil { await results.load() }
        var learned: String
        if let i = results.insights {
            learned = """
            What has worked for his audience, from his own post results (\(i.postCount) posts):
            Summary: \(i.summary)
            \(i.findings.map { "- \($0.title) (\($0.strength)): \($0.detail)" }.joined(separator: "\n"))
            On-screen text: \(i.onScreenText)
            Captions: \(i.captions)
            Length: \(i.length)
            Timing: \(i.timing)
            Retention: \(i.retention)
            Engagement: \(i.engagement)
            Standout posts: \(i.bestPosts.joined(separator: "; "))
            """
        } else if !PerformanceNotes.text.isEmpty {
            learned = "What has worked for his audience so far: \(PerformanceNotes.text)"
        } else {
            learned = "There are no results from his own posts yet, so go on general know-how for music Reels and Shorts, and say so."
        }
        let ytLine = context.youtubeOn ? "<youtube_title>a YouTube Shorts title, under 60 characters, without hashtags</youtube_title>\n" : ""
        let system = """
        You are the social media coach for a jazz pianist's Instagram and YouTube Shorts.
        About him, in his words: "\(Config.profile)"

        \(learned)

        Do two things for the post below.
        1. Rate how strong it is likely to be, judged against what has worked for him: mostly how well it will hold attention (% watched) and get shared and saved, which is what brings followers. Be honest: a 10 is rare. Say plainly what would hold it back.
        2. Suggest a stronger version. Use its current on-screen text, caption and notes to understand what the clip is (the tune, the moment, who's playing). Keep the real facts in them and never invent names, venues or dates (use [brackets] for anything you'd need to know). On-screen text: minimal and lowercase, a few words. Caption: short and human, in the style of Danilo Pérez or Sullivan Fortner, with hashtags at the end if the current caption has them.

        Write everything to him directly, in the second person ("you", "your clip"), never "he" or "the creator".

        Answer with only these tags:
        <score>a whole number from 1 to 10</score>
        <verdict>one or two plain sentences</verdict>
        <strength>something it does well</strength> (1 to 3 of these)
        <improve>a specific change that would make it stronger: length, cover frame, timing, carousel order, collaborators…</improve> (2 to 4 of these)
        <text>an on-screen text option</text> (2 or 3 of these, best first)
        <caption>one full caption</caption>
        \(ytLine)
        """
        do {
            let text = try await APIClient.shared.askClaude(system: system, content: [["type": "text", "text": "The post:\n\(context.description)"]], maxTokens: 2000)
            let parsed = Self.parse(text)
            if parsed.isEmpty { error = "Claude's answer couldn't be read. Try again."; return }
            let r = PostCoachResult(answer: parsed, date: Date())
            result = r
            PostCoachHistory.save(r, for: postID)
            onAnswer(r)
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Reads <tag>…</tag> pairs into lists by tag name.
    static func parse(_ text: String) -> [String: [String]] {
        var out: [String: [String]] = [:]
        guard let re = try? NSRegularExpression(pattern: "<([a-z_]+)>([\\s\\S]*?)</\\1>") else { return out }
        let ns = text as NSString
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let tag = ns.substring(with: m.range(at: 1))
            let body = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty { out[tag, default: []].append(body) }
        }
        return out
    }
}

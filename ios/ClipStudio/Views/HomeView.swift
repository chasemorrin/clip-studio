import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// A video chosen from Photos, copied into the app's temporary folder.
struct Movie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent("footage-\(UUID().uuidString).\(ext)")
            try FileManager.default.copyItem(at: received.file, to: dest)
            return Movie(url: dest)
        }
    }
}

struct Footage: Hashable, Identifiable {
    let url: URL
    let useClaude: Bool
    var assetID: String? = nil
    var id: URL { url }
}

enum PickMode: String, CaseIterable, Identifiable {
    case claude, device, manual
    var id: String { rawValue }
    var label: String {
        switch self {
        case .claude: return "Claude"
        case .device: return "On-device"
        case .manual: return "Manual"
        }
    }
    var explanation: String {
        switch self {
        case .claude: return "Claude looks at frames and the audio map and suggests the best moments. Uses one Claude request."
        case .device: return "Picks the busiest stretches from the audio alone. Free, works offline, less musical."
        case .manual: return "Use a whole video or your own photos as is. Trim, frame, caption and schedule them yourself."
        }
    }
}

/// A saved project to open, with the video file if it's already been loaded.
struct OpenSaved: Hashable {
    let project: SavedProject
    var url: URL? = nil
    /// Open straight into this clip's editor (a starred clip tapped in Your footage).
    var clipID: UUID? = nil
}

/// A starred clip in Your footage, with the video it's from.
struct StarredClip: Identifiable, Hashable {
    let clip: ClipSuggestion
    let project: SavedProject
    var id: UUID { clip.id }
}

/// Your footage's calendar filter: everything, only scheduled, or only not scheduled.
enum ScheduleFilter: Int {
    case all, scheduled, unscheduled
    var next: ScheduleFilter { ScheduleFilter(rawValue: (rawValue + 1) % 3) ?? .all }
}

struct HomeView: View {
    /// Shown as a pop-up (from the calendar or an idea): just the way to make a post, no Your footage.
    var asSheet = false
    @EnvironmentObject var session: SessionStore
    @Environment(\.dismiss) private var dismissSheet
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var store = ProjectStore.shared
    @ObservedObject private var ideaLink = IdeaLink.shared
    @State private var openSaved: OpenSaved?
    @State private var confirmDelete: SavedProject?
    @State private var confirmDeleteClip: StarredClip?
    // Your footage filters (remembered between visits).
    @AppStorage("footageStarredOnly") private var starredOnly = false
    @AppStorage("footageScheduleFilter") private var scheduleFilterRaw = ScheduleFilter.all.rawValue
    @State private var starred: [StarredClip] = []
    private var scheduleFilter: ScheduleFilter { ScheduleFilter(rawValue: scheduleFilterRaw) ?? .all }
    @AppStorage("pickMode") private var modeRaw = PickMode.claude.rawValue
    /// The video picked and shown in the preview, waiting for "Find clips" / "Edit this video".
    @State private var selected: Footage?
    @State private var pick: PhotosPickerItem?
    @State private var manualPicks: [PhotosPickerItem] = []
    @State private var footage: Footage?
    @State private var manualVideo: Footage?
    @State private var photos: PhotoImport?
    @State private var mixed: ManualImport?
    @State private var loading = false
    @State private var error: String?

    private var mode: PickMode { PickMode(rawValue: modeRaw) ?? .claude }
    private var savedForSelected: SavedProject? { selected?.assetID.flatMap { store.project(forAsset: $0) } }

    var body: some View {
        NavigationStack {
          Group {
            if asSheet {
                ScrollView {
                    VStack(spacing: 18) { topSection }
                        .padding(.horizontal, 20)
                        .padding(.bottom, 40)
                }
                .scrollBounceBehavior(.basedOnSize)
            } else if selected == nil {
                // Everything down to "Your footage" stays put; only the footage list scrolls.
                VStack(spacing: 0) {
                    VStack(spacing: 18) { topSection }
                        .padding(.horizontal, 20)
                        .padding(.bottom, 10)
                    ScrollView {
                        if !store.projects.isEmpty {
                            savedList
                                .padding(.horizontal, 20)
                                .padding(.top, 4)
                                .padding(.bottom, 40)
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
            } else {
                // A video in the preview makes the top too tall to hold still, so the whole page scrolls.
                ScrollView {
                    VStack(spacing: 18) {
                        topSection
                        if !store.projects.isEmpty { savedList }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 40)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
          }
            .navigationTitle("Clips")
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(item: $footage) { f in ProjectView(url: f.url, useClaude: f.useClaude, assetID: f.assetID) }
            .navigationDestination(item: $openSaved) { o in ProjectView(saved: o.project, url: o.url, openClip: o.clipID) }
            .confirmationDialog("Remove this video's clips?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                                titleVisibility: .visible, presenting: confirmDelete) { p in
                Button("Remove", role: .destructive) { store.delete(p.id) }
            } message: { _ in
                Text("The video stays in Photos and anything already scheduled stays on your calendar.")
            }
            .confirmationDialog("Delete this clip?", isPresented: Binding(get: { confirmDeleteClip != nil }, set: { if !$0 { confirmDeleteClip = nil } }),
                                titleVisibility: .visible, presenting: confirmDeleteClip) { item in
                Button("Delete", role: .destructive) {
                    store.deleteClip(item.clip.id, from: item.project.id)
                    starred.removeAll { $0.id == item.id }
                }
            } message: { _ in
                Text("The video stays in Photos and anything already scheduled stays on your calendar.")
            }
            .navigationDestination(item: $manualVideo) { f in ManualVideoView(url: f.url, assetID: f.assetID) }
            .navigationDestination(item: $photos) { p in PhotoPostView(images: p.images) }
            .navigationDestination(item: $mixed) { m in ManualPostView(items: m.items) }
            .onChange(of: pick) { _, item in
                guard let item else { return }
                Task { await loadFootage(item) }
            }
            .onChange(of: manualPicks) { _, picks in
                guard !picks.isEmpty else { return }
                Task { await loadManual(picks) }
            }
            .task { await session.refreshProfile() }
            // Shared from Photos (Share → Clip Studio): the Clips tab handles it, not the pop-up.
            .task { if !asSheet { await importShared() } }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active, !asSheet { Task { await importShared() } }
            }
            .onOpenURL { url in
                if url.host() == "import", !asSheet { Task { await importShared() } }
            }
        }
    }

    /// The header ("Make a post" with the Clip Studio name), any idea/day banner, the intro,
    /// the mode picker, the Choose button (or the preview) and the "Your footage" row.
    @ViewBuilder private var topSection: some View {
        HStack(alignment: .center, spacing: 12) {
            Text("Make a post")
                .font(.largeTitle.bold())
                .lineLimit(1)
                .layoutPriority(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if asSheet {
                Button("Cancel") { dismissSheet() }
                    .font(.body)
            } else {
            // The name with the icon if it fits, otherwise just the icon.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    Image(systemName: "film.stack")
                    Text("Clip Studio").lineLimit(1).fixedSize()
                }
                Image(systemName: "film.stack")
            }
            .font(.title3.bold())
            .foregroundStyle(Theme.accent)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Clip Studio")
            }
        }
        .padding(.top, asSheet ? 16 : 6)
        if asSheet, let idea = ideaLink.idea {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "lightbulb.fill").foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Making a post for your idea").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(idea.title.isEmpty ? "Untitled idea" : idea.title).font(.subheadline.weight(.semibold))
                }
                Spacer()
            }
            .padding(12)
            .background(Theme.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
        }
        if asSheet, let day = ideaLink.plannedDay {
            HStack(spacing: 10) {
                Image(systemName: "calendar").foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Making a post for").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(day.formatted(.dateTime.weekday(.wide).month(.wide).day())).font(.subheadline.weight(.semibold))
                }
                Spacer()
            }
            .padding(12)
            .background(Theme.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
        }
        Text("Pick a concert or practice video and let Claude find the moments, or bring your own finished video or photos.")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        VStack(alignment: .leading, spacing: 6) {
            Text("Pick clips with").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            Picker("Pick clips with", selection: $modeRaw) {
                ForEach(PickMode.allCases) { m in Text(m.label).tag(m.rawValue) }
            }
            .pickerStyle(.segmented)
            Text(mode.explanation)
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let selected {
            Button {
                if mode == .manual {
                    manualVideo = Footage(url: selected.url, useClaude: false, assetID: selected.assetID)
                } else {
                    footage = Footage(url: selected.url, useClaude: mode == .claude, assetID: selected.assetID)
                }
            } label: {
                buttonLabel(mode == .manual ? "Edit this video" : "Find clips",
                            icon: mode == .manual ? "scissors" : mode == .claude ? "sparkles" : "waveform")
            }
            .buttonStyle(.borderedProminent)
            VStack(alignment: .leading, spacing: 10) {
                FootagePreview(url: selected.url)
                if let saved = savedForSelected {
                    Button {
                        openSaved = OpenSaved(project: saved, url: selected.url)
                    } label: {
                        Label("Already scanned: open its \(saved.clipCount) saved clip\(saved.clipCount == 1 ? "" : "s")",
                              systemImage: "film.stack")
                            .font(.subheadline)
                    }
                }
                Button(role: .destructive) {
                    self.selected = nil
                } label: {
                    Label("Choose a different video", systemImage: "xmark.circle").font(.subheadline)
                }
            }
        } else {
            Group {
                if mode == .manual {
                    PhotosPicker(selection: $manualPicks, maxSelectionCount: 10, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current, photoLibrary: .shared()) {
                        buttonLabel(loading ? "Opening…" : "Choose video or photos", icon: "photo.on.rectangle.angled")
                    }
                } else {
                    PhotosPicker(selection: $pick, matching: .videos, preferredItemEncoding: .current, photoLibrary: .shared()) {
                        buttonLabel(loading ? "Opening video…" : "Choose footage", icon: "video.badge.plus")
                    }
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(loading)
        }
        if loading { ProgressView() }
        if let error {
            Text(error).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
        }
        if !store.projects.isEmpty && !asSheet { savedHeader }
    }

    /// Picks up videos/photos shared from Photos. One video goes in the preview so you can choose
    /// Claude, On-device or Manual; photos or several items open the manual post screen.
    private func importShared() async {
        guard ShareInbox.hasItems else { return }
        let urls = ShareInbox.take()
        guard !urls.isEmpty else { return }
        ideaLink.openClips = true  // switch to the Clips tab
        // Back to the start of the Clips tab.
        footage = nil; openSaved = nil; manualVideo = nil; photos = nil; mixed = nil
        error = nil
        let videos = urls.filter(ShareFiles.isVideo)
        if urls.count == 1, let video = videos.first {
            selected = Footage(url: video, useClaude: false)
            return
        }
        loading = true
        defer { loading = false }
        let imported = await ManualImport.load(urls: urls)
        if imported.items.isEmpty {
            error = "Couldn't open what was shared. Try choosing it here instead."
        } else if videos.isEmpty {
            photos = PhotoImport(images: imported.items.compactMap(\.image))
        } else {
            mixed = imported
        }
    }

    /// Videos you've already found clips in, with filters: starred clips, and scheduled / not scheduled.
    private var savedList: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let line = countLine {
                Text(line).font(.caption).foregroundStyle(.secondary)
            }
            if starredOnly {
                if starred.isEmpty {
                    emptyNote(scheduleFilter == .all ? "No starred clips yet. Star a clip with ☆ at the top of its editor."
                              : "No starred clips match.")
                }
                ForEach(monthGroups(starred, date: { videoDate($0.project) })) { group in
                    monthHeader(group.month)
                    ForEach(group.items) { item in
                        Button { openSaved = OpenSaved(project: item.project, clipID: item.clip.id) } label: { starredRow(item) }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(role: .destructive) { confirmDeleteClip = item } label: {
                                    MenuLabel(title: "Delete clip", icon: "trash", color: .systemRed)
                                }
                            }
                    }
                }
            } else {
                let shown = filteredProjects
                if shown.isEmpty {
                    emptyNote(scheduleFilter == .scheduled ? "No videos with scheduled clips." : "Every video has a scheduled clip.")
                }
                ForEach(monthGroups(shown, date: videoDate)) { group in
                    monthHeader(group.month)
                    ForEach(group.items) { p in
                        Button { openSaved = OpenSaved(project: p) } label: { savedRow(p) }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(role: .destructive) { confirmDelete = p } label: {
                                    MenuLabel(title: "Remove", icon: "trash", color: .systemRed)
                                }
                            }
                    }
                }
                Text("Touch and hold a video to remove it.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .task(id: StarredKey(on: starredOnly, filter: scheduleFilterRaw, projects: store.projects)) { loadStarred() }
    }

    /// "Your footage" with the star and calendar filters (pinned with the part above it).
    private var savedHeader: some View {
        HStack(spacing: 8) {
            Text("Your footage").font(.headline)
            Spacer()
            filterButtons
        }
        .padding(.top, 8)
    }

    private struct StarredKey: Equatable {
        let on: Bool
        let filter: Int
        let projects: [SavedProject]
    }

    /// The star and calendar buttons. Star: gray (all videos) / gold (starred clips).
    /// Calendar: gray (everything) / gold (scheduled) / red with a slash (not scheduled).
    private var filterButtons: some View {
        HStack(spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { starredOnly.toggle() }
            } label: {
                Image(systemName: starredOnly ? "star.fill" : "star")
                    .foregroundStyle(starredOnly ? Theme.accent : .secondary)
                    .frame(width: 34, height: 30)
                    .background((starredOnly ? Theme.accent : Color.secondary).opacity(0.15), in: Capsule())
            }
            .accessibilityLabel(starredOnly ? "Showing starred clips" : "Show starred clips")
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { scheduleFilterRaw = scheduleFilter.next.rawValue }
            } label: {
                let tint: Color = scheduleFilter == .all ? .secondary : scheduleFilter == .scheduled ? Theme.accent : .red
                Image(systemName: "calendar")
                    .overlay {
                        if scheduleFilter == .unscheduled {
                            // A slash through it.
                            Capsule().fill(Color.red).frame(width: 2, height: 22).rotationEffect(.degrees(-45))
                        }
                    }
                    .foregroundStyle(tint)
                    .frame(width: 34, height: 30)
                    .background(tint.opacity(0.15), in: Capsule())
            }
            .accessibilityLabel(scheduleFilter == .all ? "Showing scheduled and not scheduled"
                                : scheduleFilter == .scheduled ? "Showing only scheduled" : "Showing only not scheduled")
        }
        .font(.subheadline.weight(.semibold))
    }

    /// "Showing 4 of 12 videos" when a filter is on.
    private var countLine: String? {
        if starredOnly {
            let what = scheduleFilter == .scheduled ? " scheduled" : scheduleFilter == .unscheduled ? " not scheduled" : ""
            return "\(starred.count) starred\(what) clip\(starred.count == 1 ? "" : "s")"
        }
        guard scheduleFilter != .all else { return nil }
        return "Showing \(filteredProjects.count) of \(store.projects.count) videos"
    }

    private var filteredProjects: [SavedProject] {
        store.projects.filter { p in
            switch scheduleFilter {
            case .all: return true
            case .scheduled: return p.scheduledCount > 0
            case .unscheduled: return p.scheduledCount == 0
            }
        }
    }

    /// Every starred clip from every video (read from the phone when the filter changes).
    private func loadStarred() {
        guard starredOnly else { starred = []; return }
        var list: [StarredClip] = []
        for p in store.projects {
            for c in store.clips(for: p.id) ?? [] where c.keep {
                switch scheduleFilter {
                case .all: break
                case .scheduled: if c.scheduledFor == nil { continue }
                case .unscheduled: if c.scheduledFor != nil { continue }
                }
                list.append(StarredClip(clip: c, project: p))
            }
        }
        starred = list
    }

    private func videoDate(_ p: SavedProject) -> Date { p.videoDate ?? p.createdAt }

    /// Groups by the month the video was filmed, newest first.
    private struct MonthGroup<T>: Identifiable {
        let month: Date
        let items: [T]
        var id: Date { month }
    }

    private func monthGroups<T>(_ items: [T], date: (T) -> Date) -> [MonthGroup<T>] {
        let cal = Calendar.current
        var groups: [Date: [T]] = [:]
        for item in items {
            let m = cal.dateInterval(of: .month, for: date(item))?.start ?? date(item)
            groups[m, default: []].append(item)
        }
        return groups.keys.sorted(by: >).map { m in
            MonthGroup(month: m, items: groups[m]!.sorted { date($0) > date($1) })
        }
    }

    private func monthHeader(_ month: Date) -> some View {
        Text(month.formatted(.dateTime.month(.wide).year()))
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.top, 6)
    }

    private func emptyNote(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
    }

    private func starredRow(_ item: StarredClip) -> some View {
        HStack(spacing: 12) {
            Group {
                if let img = store.thumbnail(for: item.project.id) {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    Image(systemName: "film").foregroundStyle(.secondary)
                }
            }
            .frame(width: 54, height: 72)
            .background(Color.secondary.opacity(0.15))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Image(systemName: "star.fill").font(.caption2).foregroundStyle(Theme.accent)
                    Text(item.clip.title.isEmpty ? "Untitled clip" : item.clip.title)
                        .font(.subheadline.weight(.semibold)).lineLimit(1)
                }
                Text("\(Int(item.clip.length.rounded())) s · from the \(item.project.name) video")
                    .font(.caption).foregroundStyle(.secondary)
                if let when = item.clip.scheduledFor {
                    Label(when.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()), systemImage: "calendar.badge.checkmark")
                        .font(.caption).foregroundStyle(Theme.accent)
                }
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(10)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
    }

    private func savedRow(_ p: SavedProject) -> some View {
        HStack(spacing: 12) {
            Group {
                if let img = store.thumbnail(for: p.id) {
                    Image(uiImage: img).resizable().scaledToFill()
                } else {
                    Image(systemName: "film").foregroundStyle(.secondary)
                }
            }
            .frame(width: 54, height: 72)
            .background(Color.secondary.opacity(0.15))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("\(p.name) · \(timecode(p.duration))").font(.subheadline.weight(.semibold))
                    if p.isManual {
                        Text("Manual")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .foregroundStyle(Theme.accent)
                            .background(Theme.accent.opacity(0.15), in: Capsule())
                    }
                }
                Text(summary(p)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(10)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
    }

    private func summary(_ p: SavedProject) -> String {
        var parts = ["\(p.clipCount) clip\(p.clipCount == 1 ? "" : "s")"]
        if p.keptCount > 0 { parts.append("\(p.keptCount) starred") }
        if p.scheduledCount > 0 { parts.append("\(p.scheduledCount) scheduled") }
        return parts.joined(separator: " · ")
    }

    private func buttonLabel(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
    }

    private func loadFootage(_ item: PhotosPickerItem) async {
        loading = true
        error = nil
        defer { loading = false; pick = nil }
        do {
            guard let movie = try await item.loadTransferable(type: Movie.self) else {
                error = "Couldn't open that video. If it's in iCloud, open it in Photos once so it downloads, then try again."
                return
            }
            // Show it in the preview first; scanning starts when you tap Find clips.
            selected = Footage(url: movie.url, useClaude: false, assetID: item.itemIdentifier)
        } catch {
            self.error = "Couldn't open that video: \(error.localizedDescription)"
        }
    }

    /// Manual: one video goes in the preview (then "Edit this video"); photos open the photo screen;
    /// a mix of several videos/photos is posted as is.
    private func loadManual(_ picks: [PhotosPickerItem]) async {
        loading = true
        error = nil
        defer { loading = false; manualPicks = [] }
        do {
            let imported = try await ManualImport.load(picks)
            let videos = imported.items.filter(\.isVideo)
            if imported.items.count == 1, let v = videos.first, let url = v.videoURL {
                selected = Footage(url: url, useClaude: false, assetID: v.assetID)
            } else if videos.isEmpty {
                photos = PhotoImport(images: imported.items.compactMap(\.image))
            } else {
                mixed = imported
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

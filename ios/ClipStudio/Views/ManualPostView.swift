import AVFoundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// A finished photo or video picked from Photos, posted as is.
struct ManualItem: Identifiable {
    let id = UUID()
    let image: UIImage?
    let videoURL: URL?
    let thumbnail: UIImage
    var assetID: String? = nil
    var isVideo: Bool { videoURL != nil }
}

struct ManualImport: Identifiable, Hashable {
    let id = UUID()
    let items: [ManualItem]
    static func == (a: ManualImport, b: ManualImport) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    /// Loads the picked photos and videos (up to 10).
    static func load(_ picks: [PhotosPickerItem]) async throws -> ManualImport {
        var items: [ManualItem] = []
        for pick in picks.prefix(10) {
            if pick.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                guard let movie = try await pick.loadTransferable(type: Movie.self) else { continue }
                let gen = AVAssetImageGenerator(asset: AVURLAsset(url: movie.url))
                gen.appliesPreferredTrackTransform = true
                gen.maximumSize = CGSize(width: 400, height: 400)
                let thumb = (try? await gen.image(at: CMTime(seconds: 0.5, preferredTimescale: 600))).map { UIImage(cgImage: $0.image) }
                items.append(ManualItem(image: nil, videoURL: movie.url, thumbnail: thumb ?? UIImage(systemName: "video")!, assetID: pick.itemIdentifier))
            } else if let data = try await pick.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                items.append(ManualItem(image: image, videoURL: nil, thumbnail: image))
            }
        }
        if items.isEmpty {
            throw APIError(code: "nothing", message: "Couldn't open those files. If they're in iCloud, open them in Photos once so they download, then try again.")
        }
        return ManualImport(items: items)
    }

    /// Files shared from Photos (Share → Clip Studio).
    static func load(urls: [URL]) async -> ManualImport {
        var items: [ManualItem] = []
        for url in urls.prefix(10) {
            if ShareFiles.isVideo(url) {
                let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                gen.appliesPreferredTrackTransform = true
                gen.maximumSize = CGSize(width: 400, height: 400)
                let thumb = (try? await gen.image(at: CMTime(seconds: 0.5, preferredTimescale: 600))).map { UIImage(cgImage: $0.image) }
                items.append(ManualItem(image: nil, videoURL: url, thumbnail: thumb ?? UIImage(systemName: "video")!))
            } else if let image = UIImage(contentsOfFile: url.path) {
                items.append(ManualItem(image: image, videoURL: nil, thumbnail: image))
            }
        }
        return ManualImport(items: items)
    }
}

enum ShareFiles {
    static func isVideo(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie) ?? false
    }
}

/// Schedule or post finished media as is: add a title and caption, pick a time.
struct ManualPostView: View {
    let items: [ManualItem]

    @EnvironmentObject var posts: PostsStore
    @EnvironmentObject var session: SessionStore
    @State private var title = IdeaLink.title ?? ""
    @State private var caption = IdeaLink.caption ?? ""
    @State private var hashtags = DefaultHashtags.format(DefaultHashtags.list)
    @State private var youtubeTags = DefaultHashtags.format(DefaultHashtags.list)
    @State private var when = Date().addingTimeInterval(3600)
    @State private var autoPost = true
    @State private var youtube = false
    @State private var youtubeTitle = ""
    @State private var pushBack = false
    @State private var working: String?
    @State private var progress: Double?
    @State private var error: String?
    @State private var finished: String?
    /// More than one item: a carousel, each item framed at 4:5 (and videos trimmed) on its own.
    @State private var carousel: [ExtraMedia] = []
    @State private var preparing = false
    @State private var editing: UUID?
    @State private var addPicks: [PhotosPickerItem] = []
    /// A single video's cover frame (seconds; nil = Instagram picks).
    @State private var coverSeconds: Double?

    private var instagramConnected: Bool { session.instagramUsername != nil }
    private var isCarousel: Bool { items.count > 1 }
    private var hasVideo: Bool { isCarousel ? carousel.contains(where: \.isVideo) : items.contains(where: \.isVideo) }
    /// YouTube takes a single video (a Short): a carousel sends its first video, at full height.
    private var toYouTube: Bool { youtube && hasVideo && session.youtubeChannel != nil }

    private var format: String {
        isCarousel ? "carousel" : (items.first?.isVideo == true ? "reel" : "photo")
    }

    private var formatLabel: String {
        switch format {
        case "carousel": return "Carousel · \(carousel.count) items"
        case "reel": return "Reel · posted as is"
        default: return "Photo · posted as is"
        }
    }

    var body: some View {
        Form {
            if isCarousel {
                carouselSection
            } else {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(items) { item in
                            Image(uiImage: item.thumbnail)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 96, height: 128)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay(alignment: .bottomLeading) {
                                    if item.isVideo {
                                        Image(systemName: "video.fill").font(.caption).foregroundStyle(.white)
                                            .padding(5).shadow(radius: 2)
                                    }
                                }
                        }
                    }
                    .padding(.vertical, 4)
                }
                Text(formatLabel).font(.subheadline.weight(.semibold))
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if items.contains(where: { $0.image.map(ClipRenderer.needsBars) ?? false }) {
                        Text("Instagram only accepts photos from 4:5 tall to 1.91:1 wide. Photos outside that get black bars so nothing is cropped.")
                    }
                    if format == "carousel" {
                        Text("Instagram shows every carousel item at the shape of the first one.")
                    }
                    if items.contains(where: \.isVideo) {
                        Text("Videos are converted to Instagram's format with no visual changes.")
                    }
                }
            }
            }

            if let finished {
                Section {
                    Label(finished, systemImage: "checkmark.circle.fill").foregroundStyle(Theme.accent)
                    Text("When it's done, it shows on the Calendar tab.").font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Section("Title") {
                    TextField("Title for your calendar", text: $title)
                }
                Section {
                    CaptionEditor(text: $caption, minHeight: 120)
                } header: {
                    Label { Text("Instagram caption") } icon: {
                        Image(systemName: "camera.fill").foregroundStyle(Theme.accent)
                    }
                }
                Section {
                    HashtagField(text: $hashtags)
                        .onChange(of: hashtags) { old, new in
                            // YouTube's hashtags follow Instagram's until they're changed separately.
                            if DefaultHashtags.parse(youtubeTags) == DefaultHashtags.parse(old) { youtubeTags = new }
                        }
                } footer: {
                    Text("Added at the end of the caption.")
                }
                WhenSection(when: $when,
                            postNow: (instagramConnected && autoPost) || toYouTube ? { Task { await run(now: .all) } } : nil)
                PushBackSection(day: when, excluding: IdeaLink.shared.idea?.id, isOn: $pushBack)
                InstagramPostSection(autoPost: $autoPost, busy: working != nil,
                                     postNow: { Task { await run(now: .instagram) } })
                if !isCarousel, let url = items.first?.videoURL {
                    CoverPicker(load: { url }, seconds: $coverSeconds)
                }
                if hasVideo {
                    YouTubeOptionsSection(isOn: $youtube, title: $youtubeTitle, busy: working != nil,
                                          postNow: { Task { await run(now: .youtube) } }, hashtags: $youtubeTags,
                                          instagramCaption: caption)
                    if format == "carousel" && youtube {
                        Text("YouTube Shorts gets the first video in the carousel, at full height.")
                            .font(.footnote).foregroundStyle(.secondary)
                            .listRowBackground(Color.clear)
                    }
                }
                Section {
                    Button {
                        Task { await run(now: nil) }
                    } label: {
                        Label("Schedule", systemImage: "calendar.badge.plus")
                    }
                }
                .disabled(working != nil || preparing || (isCarousel && carousel.count < 2))
            }

            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Finished post")
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(working != nil)
        .workingOverlay(working, progress: progress)
        .sheet(item: Binding(get: { editing.map(EditingID.init) }, set: { editing = $0?.id })) { e in
            if let i = carousel.firstIndex(where: { $0.id == e.id }) {
                ExtraItemEditor(item: $carousel[i], number: i + 1)
            }
        }
        .onChange(of: addPicks) { _, new in
            guard !new.isEmpty else { return }
            Task {
                preparing = true
                defer { preparing = false; addPicks = [] }
                do { carousel += try await ExtraMedia.load(new, limit: 10 - carousel.count) }
                catch { self.error = error.localizedDescription }
            }
        }
        .task {
            // A carousel: copy each item in at full quality so it can be framed and trimmed.
            if isCarousel && carousel.isEmpty && !preparing {
                preparing = true
                var made: [ExtraMedia] = []
                for item in items {
                    if let url = item.videoURL, let m = try? await ExtraMedia.video(at: url) {
                        made.append(m)
                    } else if let image = item.image, let m = ExtraMedia.photo(image: image) {
                        made.append(m)
                    }
                }
                carousel = made
                preparing = false
            }
            await posts.refresh()
            if let slot = PostingSchedule.nextSlots(1, taken: posts.takenDays).first { when = slot }
            // Made from an idea planned on the calendar: keep its day.
            if let planned = IdeaLink.shared.idea?.publishAt, planned > Date() { when = planned }
            // Started from the Calendar's + on a day: use that day.
            if let planned = IdeaLink.shared.plannedTime { when = planned }
            autoPost = session.instagramByDefault
            youtube = session.youtubeByDefault
        }
    }

    private var carouselSection: some View {
        Section {
            if preparing && carousel.isEmpty {
                HStack(spacing: 10) { ProgressView(); Text("Getting the photos and videos ready…").font(.subheadline) }
            } else {
                CarouselStrip(items: $carousel, tile: { ExtraThumb(item: $0) }, isVideo: { $0.isVideo },
                              onTap: { editing = $0.id },
                              onRemove: { item in item.delete(); carousel.removeAll { $0.id == item.id } })
                HStack {
                    Text(formatLabel).font(.subheadline.weight(.semibold))
                    Spacer()
                    PhotosPicker(selection: $addPicks, maxSelectionCount: max(1, 10 - carousel.count),
                                 matching: .any(of: [.images, .videos]), preferredItemEncoding: .current) {
                        Label("Add", systemImage: "plus")
                    }
                    .font(.footnote)
                    .disabled(carousel.count >= 10 || preparing)
                }
            }
        } footer: {
            Text("Posts at 4:5, the tallest Instagram allows for a carousel. Tap an item to frame it (and trim videos or add text), drag one onto another to reorder.")
        }
    }

    /// Hands the uploads and scheduling to the background job line; the bar at the top shows progress.
    private func run(now: PostNowTarget?) async {
        error = nil
        let items = self.items, posts = self.posts
        let name = title.isEmpty ? "Untitled post" : title
        let fullCaption = DefaultHashtags.caption(caption, tags: hashtags)
        let format = self.format, when = self.when
        let ig = instagramConnected && autoPost, yt = toYouTube
        let ytTitle = YouTubeText.title(youtubeTitle.isEmpty ? name : youtubeTitle, tags: DefaultHashtags.parse(youtubeTags))
        let ytDescription = DefaultHashtags.caption(caption, tags: youtubeTags)
        let pushBack = now == nil && self.pushBack
        let memo = JobMemo()
        let carousel = self.carousel
        let cover = coverSeconds.map { Int(($0 * 1000).rounded()) }
        if isCarousel {
            JobCenter.shared.add(name) { report in
                if memo.extras == nil {
                    memo.extras = try await ExtraMedia.upload(carousel, first: 1) { step, p in report(step, p) }
                }
                // YouTube: the first video at full height.
                if yt, memo.media.isEmpty, let v = carousel.first(where: { $0.isVideo }) {
                    report("Making the video for YouTube…", 0)
                    let tall = try await ClipRenderer.render(
                        source: v.url, start: v.startValue, end: v.endValue, text: v.textValue, framing: nil,
                        textSeconds: v.textDuration, textColor: v.textColorChoice.uiColor,
                        textTop: v.textTopValue * Double(Framing.canvas.height / Framing.carousel.height),
                        fades: v.isTrimmed) { p in report("Making the video for YouTube…", p) }
                    report("Uploading the YouTube video…", nil)
                    let up = try await APIClient.shared.upload(file: tall, contentType: "video/mp4")
                    memo.media = [(key: up.key, type: "youtube")]
                    try? FileManager.default.removeItem(at: tall)
                }
                if memo.postID == nil {
                    report("Scheduling…", nil)
                    memo.postID = try await posts.create(title: name, caption: fullCaption, format: "carousel",
                                                         media: (memo.extras ?? []) + memo.media, at: when, autoPost: ig,
                                                         youtube: yt, youtubeTitle: ytTitle, youtubeDescription: ytDescription)
                    for item in carousel { item.delete() }
                }
                return try await PostJobs.finish(memo.postID!, posts: posts, when: when, now: now, pushBack: pushBack, report: report)
            }
            finished = "Saving in the background. Watch the bar at the top; you can keep using the app."
            CalendarLink.shared.show(now == nil ? when : Date())
            return
        }
        JobCenter.shared.add(name) { report in
            // Upload each item once (a retry skips the ones already uploaded).
            for (i, item) in items.enumerated() where i >= memo.media.count {
                let label = items.count > 1 ? " \(i + 1) of \(items.count)" : ""
                if let url = item.videoURL {
                    report("Preparing video\(label)…", 0)
                    let file = try await ClipRenderer.renderAsIs(source: url) { p in report("Preparing video\(label)…", p) }
                    report("Uploading\(label)…", nil)
                    memo.media.append(try await APIClient.shared.upload(file: file, contentType: "video/mp4"))
                    try? FileManager.default.removeItem(at: file)
                } else if let image = item.image {
                    report("Uploading\(label)…", nil)
                    guard let data = ClipRenderer.instagramJPEG(from: image) else { continue }
                    let file = FileManager.default.temporaryDirectory.appendingPathComponent("photo-\(UUID().uuidString.prefix(8)).jpg")
                    try data.write(to: file)
                    memo.media.append(try await APIClient.shared.upload(file: file, contentType: "image/jpeg"))
                    try? FileManager.default.removeItem(at: file)
                }
            }
            if memo.postID == nil {
                report("Scheduling…", nil)
                memo.postID = try await posts.create(title: name, caption: fullCaption, format: format,
                                                     media: memo.media, at: when, autoPost: ig,
                                                     youtube: yt, youtubeTitle: ytTitle, youtubeDescription: ytDescription,
                                                     coverMs: format == "reel" ? cover : nil)
            }
            return try await PostJobs.finish(memo.postID!, posts: posts, when: when, now: now, pushBack: pushBack, report: report)
        }
        finished = "Saving in the background. Watch the bar at the top; you can keep using the app."
        CalendarLink.shared.show(now == nil ? when : Date())
    }
}

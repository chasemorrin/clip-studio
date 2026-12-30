import AVFoundation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A photo or video in a carousel. The file is copied into the app's own folder (at full quality)
/// so it's still there when you come back to it later. Each item has its own framing in the
/// carousel's 4:5 frame; videos also have their own trim and on-screen text.
struct ExtraMedia: Codable, Hashable, Identifiable {
    var id = UUID()
    var fileName: String
    var isVideo: Bool
    /// The picture's upright size and (videos) length, read when it's added.
    var width: Double? = nil
    var height: Double? = nil
    var duration: Double? = nil
    /// How it sits in the 4:5 frame (nil = filling it, centered).
    var framing: Framing? = nil
    /// Videos: the part to use (nil = all of it).
    var start: Double? = nil
    var end: Double? = nil
    /// Videos: on-screen text, like a clip's.
    var text: String? = nil
    var textSeconds: Double? = nil
    var textColor: String? = nil
    var textTop: Double? = nil
    /// When it posts on its own (one video, or YouTube's copy): how it sits in the vertical frame,
    /// and where its text is there (nil = the usual starting framing, and the 4:5 spot scaled).
    var tallFraming: Framing? = nil
    var tallTextTop: Double? = nil

    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("CarouselMedia", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    var url: URL { Self.folder.appendingPathComponent(fileName) }
    private var thumbURL: URL { Self.folder.appendingPathComponent("\(id.uuidString).thumb.jpg") }

    var thumbnail: UIImage? { UIImage(contentsOfFile: thumbURL.path) }

    var sourceSize: CGSize { CGSize(width: width ?? 1080, height: height ?? 1350) }
    var startValue: Double { start ?? 0 }
    var endValue: Double { end ?? duration ?? 0 }
    var length: Double { max(0, endValue - startValue) }
    var isTrimmed: Bool { startValue > 0.05 || (duration.map { endValue < $0 - 0.05 } ?? false) }
    var textValue: String { text ?? "" }
    var textColorChoice: TextColorChoice { textColor.flatMap(TextColorChoice.init(rawValue:)) ?? TextDefaults.color }
    /// The text's spot in the 4:5 frame (the same place as a Reel's, scaled).
    var textTopValue: Double { textTop ?? Double(ClipRenderer.textTop) * Double(Framing.carousel.height / Framing.canvas.height) }
    var textDuration: Double {
        let s = textSeconds ?? TextDefaults.seconds
        return s <= 0 ? length : min(s, length)
    }
    var framingValue: Framing { framing ?? Framing.automatic(for: sourceSize, in: Framing.carousel) }
    var tallFramingValue: Framing { tallFraming ?? Framing.automatic(for: sourceSize) }
    var tallTextTopValue: Double { tallTextTop ?? textTopValue * Double(Framing.canvas.height / Framing.carousel.height) }

    func delete() {
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: thumbURL)
    }

    // MARK: Adding

    /// Copies picked photos and videos into the app (up to `limit`), as the originals.
    static func load(_ picks: [PhotosPickerItem], limit: Int) async throws -> [ExtraMedia] {
        var out: [ExtraMedia] = []
        for pick in picks.prefix(limit) {
            if pick.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                guard let movie = try await pick.loadTransferable(type: Movie.self) else { continue }
                if let item = try await video(at: movie.url, moving: true) { out.append(item) }
            } else if let data = try await pick.loadTransferable(type: Data.self) {
                if let item = photo(data: data) { out.append(item) }
            }
        }
        return out
    }

    /// A video file as a carousel item (copied, or moved if it's a temporary file).
    static func video(at source: URL, moving: Bool = false) async throws -> ExtraMedia? {
        let id = UUID()
        let name = "\(id.uuidString).\(source.pathExtension.isEmpty ? "mov" : source.pathExtension)"
        let dest = folder.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: dest)
        if moving, (try? FileManager.default.moveItem(at: source, to: dest)) != nil {
        } else {
            try FileManager.default.copyItem(at: source, to: dest)
        }
        var item = ExtraMedia(id: id, fileName: name, isVideo: true)
        await item.readInfo()
        item.writeThumbnail()
        return item
    }

    /// A photo's original data as a carousel item (HEIC and JPEG kept as they are).
    static func photo(data: Data) -> ExtraMedia? {
        guard let image = UIImage(data: data) else { return nil }
        let id = UUID()
        let name = "\(id.uuidString).img"
        guard (try? data.write(to: folder.appendingPathComponent(name))) != nil else { return nil }
        let up = image.size
        var item = ExtraMedia(id: id, fileName: name, isVideo: false, width: Double(up.width), height: Double(up.height))
        item.framing = nil
        item.writeThumbnail(image: image)
        return item
    }

    /// A photo already in memory (shared from Photos) as a carousel item.
    static func photo(image: UIImage) -> ExtraMedia? {
        guard let data = image.jpegData(compressionQuality: 0.95) else { return nil }
        return photo(data: data)
    }

    /// Fills in the size and length (items saved before these were kept, or just added).
    mutating func readInfo() async {
        if isVideo {
            let asset = AVURLAsset(url: url)
            if let track = try? await asset.loadTracks(withMediaType: .video).first,
               let natural = try? await track.load(.naturalSize),
               let t = try? await track.load(.preferredTransform) {
                let r = CGRect(origin: .zero, size: natural).applying(t)
                width = Double(abs(r.width)); height = Double(abs(r.height))
            }
            if let d = try? await asset.load(.duration).seconds, d.isFinite { duration = d }
        } else if let image = UIImage(contentsOfFile: url.path) {
            width = Double(image.size.width); height = Double(image.size.height)
        }
    }

    /// A small picture of the item as it will look in the carousel (framed), for the strip.
    func writeThumbnail(image: UIImage? = nil) {
        var picture = image
        if picture == nil {
            if isVideo {
                let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                gen.appliesPreferredTrackTransform = true
                gen.maximumSize = CGSize(width: 900, height: 900)
                gen.requestedTimeToleranceBefore = .zero
                gen.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
                picture = (try? gen.copyCGImage(at: CMTime(seconds: startValue + 0.3, preferredTimescale: 600), actualTime: nil))
                    .map { UIImage(cgImage: $0) }
            } else {
                picture = UIImage(contentsOfFile: url.path)
            }
        }
        guard let picture else { return }
        Self.writeFramedThumb(picture, framing: framingValue, source: sourceSize, to: thumbURL)
    }

    /// Draws a picture through a framing into a small 4:5 thumbnail.
    static func writeFramedThumb(_ picture: UIImage, framing: Framing, source: CGSize, to url: URL) {
        let thumb = framed(picture, framing: framing, source: source, canvas: Framing.carousel, width: 240)
        try? thumb.jpegData(compressionQuality: 0.8)?.write(to: url, options: .atomic)
    }

    /// A picture drawn through a framing, small (`width` pixels wide), at the frame's shape.
    static func framed(_ picture: UIImage, framing: Framing, source: CGSize, canvas: CGSize, width: CGFloat) -> UIImage {
        let small = CGSize(width: width, height: (width * canvas.height / canvas.width).rounded())
        let k = small.width / canvas.width
        let placed = framing.clamped(for: source, in: canvas).placedRect(for: source, in: canvas)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: small, format: format).image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(origin: .zero, size: small))
            picture.draw(in: CGRect(x: placed.minX * k, y: placed.minY * k, width: placed.width * k, height: placed.height * k))
        }
    }

    // MARK: Posting

    /// The finished file for Instagram: a 4:5 JPEG or a 4:5 video (trimmed, framed, with its text).
    func render(progress: @escaping @Sendable (Double) -> Void) async throws -> (file: URL, contentType: String) {
        var me = self
        if me.width == nil || (me.isVideo && me.duration == nil) { await me.readInfo() }
        if me.isVideo {
            let file = try await ClipRenderer.render(source: me.url, start: me.startValue, end: me.endValue, text: me.textValue,
                                                     framing: me.framingValue, textSeconds: me.textDuration,
                                                     textColor: me.textColorChoice.uiColor, textTop: me.textTopValue,
                                                     canvas: ClipRenderer.carouselSize, fades: me.isTrimmed,
                                                     progress: progress)
            return (file, "video/mp4")
        }
        guard let image = UIImage(contentsOfFile: me.url.path),
              let data = ClipRenderer.framedPhoto(image, framing: me.framingValue) else {
            throw ClipRenderer.RenderError.cantRead
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("photo-\(UUID().uuidString.prefix(8)).jpg")
        try data.write(to: file)
        progress(1)
        return (file, "image/jpeg")
    }

    /// Makes and uploads each item. Reports progress as (label, fraction or nil).
    /// `first` is the number shown for the first of these (the clip is item 1 when there is one).
    @MainActor
    static func upload(_ items: [ExtraMedia], first: Int = 2, total: Int? = nil,
                       status: @escaping (String, Double?) -> Void) async throws -> [(key: String, type: String)] {
        var media: [(key: String, type: String)] = []
        let total = total ?? (items.count + first - 1)
        for (i, item) in items.enumerated() {
            let label = "item \(i + first) of \(total)"
            status("Preparing \(label)…", 0)
            let made = try await item.render { p in Task { @MainActor in status("Preparing \(label)…", p) } }
            status("Uploading \(label)…", nil)
            let up = try await APIClient.shared.upload(file: made.file, contentType: made.contentType)
            media.append(up)
            try? FileManager.default.removeItem(at: made.file)
            // Keep the original and its edits, so editing it again starts from the original (no quality lost).
            CarouselOriginals.remember(up.key, item: item)
        }
        return media
    }
}

/// The original photo or video behind each carousel file that was posted from this phone, with its
/// framing, trim and text. Editing that item again starts from here instead of the finished file,
/// so going back and forth never costs quality.
enum CarouselOriginals {
    private struct Entry: Codable { var item: ExtraMedia; var savedAt: Date }
    private static var file: URL { ExtraMedia.folder.appendingPathComponent("originals.json") }

    private static func load() -> [String: Entry] {
        guard let data = try? Data(contentsOf: file) else { return [:] }
        return (try? JSONDecoder().decode([String: Entry].self, from: data)) ?? [:]
    }
    private static func save(_ all: [String: Entry]) {
        if let data = try? JSONEncoder().encode(all) { try? data.write(to: file, options: .atomic) }
    }

    static func remember(_ key: String, item: ExtraMedia) {
        var all = load()
        all[key] = Entry(item: item, savedAt: Date())
        save(all)
    }

    /// The original for a posted file, if it's still on this phone (with a new id, so it can be edited on its own).
    static func item(for key: String) -> ExtraMedia? {
        guard var item = load()[key]?.item, FileManager.default.fileExists(atPath: item.url.path) else { return nil }
        item.id = UUID()
        return item
    }

    /// True when a file is the original behind a posted item (so it mustn't be deleted).
    static func keeps(_ item: ExtraMedia) -> Bool {
        load().values.contains { $0.item.fileName == item.fileName }
    }

    /// Forgets originals for files no post uses anymore (posted and removed, or deleted), after a few days.
    static func prune(keeping keys: Set<String>) {
        var all = load()
        let old = Date().addingTimeInterval(-3 * 86400)
        let gone = all.filter { !keys.contains($0.key) && $0.value.savedAt < old }
        guard !gone.isEmpty else { return }
        for key in gone.keys { all.removeValue(forKey: key) }
        let stillUsed = Set(all.values.map(\.item.fileName))
        for e in gone.values where !stillUsed.contains(e.item.fileName) { e.item.delete() }
        save(all)
    }
}

/// YouTube Shorts show the title with its hashtags, so they go at the end of the title.
enum YouTubeText {
    static let limit = 100

    /// Title plus hashtags, as YouTube will show it (may be over the limit).
    static func fullTitle(_ base: String, tags: [String]) -> String {
        let t = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let h = DefaultHashtags.format(tags)
        if h.isEmpty { return t }
        return t.isEmpty ? h : "\(t) \(h)"
    }

    /// What's actually sent: the title plus as many hashtags as fit in 100 characters.
    static func title(_ base: String, tags: [String]) -> String {
        var kept = tags
        while !kept.isEmpty && fullTitle(base, tags: kept).count > limit { kept.removeLast() }
        return String(fullTitle(base, tags: kept).prefix(limit))
    }

    /// Hashtags that won't fit in the title.
    static func leftOff(_ base: String, tags: [String]) -> [String] {
        var kept = tags
        while !kept.isEmpty && fullTitle(base, tags: kept).count > limit { kept.removeLast() }
        return Array(tags.dropFirst(kept.count))
    }

    /// Splits a saved title back into its words and its trailing hashtags.
    static func split(_ title: String) -> (base: String, tags: [String]) {
        var words = title.split(separator: " ").map(String.init)
        var tags: [String] = []
        while let last = words.last, last.hasPrefix("#"), last.count > 1 {
            tags.insert(String(last.dropFirst()), at: 0)
            words.removeLast()
        }
        return (words.joined(separator: " "), tags)
    }
}

/// While something long runs (making and uploading a post): a card in the middle of the screen,
/// above everything, so it can't be missed.
struct WorkingOverlay: ViewModifier {
    let working: String?
    let progress: Double?

    func body(content: Content) -> some View {
        content.overlay {
            if let working {
                ZStack {
                    Color.black.opacity(0.35).ignoresSafeArea()
                    VStack(spacing: 14) {
                        if let progress {
                            ProgressView(value: progress)
                                .frame(width: 220)
                            Text("\(Int(progress * 100))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        } else {
                            ProgressView().controlSize(.large)
                        }
                        Text(working).font(.headline).multilineTextAlignment(.center)
                        Text("Keep Clip Studio open until this finishes.").font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(24)
                    .frame(maxWidth: 300)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                    .shadow(radius: 20)
                }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: working == nil)
    }
}

extension View {
    func workingOverlay(_ working: String?, progress: Double?) -> some View {
        modifier(WorkingOverlay(working: working, progress: progress))
    }
}

/// Asks iOS for extra time if you leave the app while a post is uploading.
enum BackgroundWork {
    @MainActor
    static func run<T>(_ name: String, _ work: () async throws -> T) async rethrows -> T {
        var id = UIBackgroundTaskIdentifier.invalid
        id = UIApplication.shared.beginBackgroundTask(withName: name) {
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
        defer { if id != .invalid { UIApplication.shared.endBackgroundTask(id) } }
        return try await work()
    }
}

/// How the Short's title will look on YouTube (title + hashtags), with a warning when it's too long.
struct YouTubeTitlePreview: View {
    let base: String
    let tags: [String]
    /// When set, the title (with hashtags) can be typed in directly.
    var edit: Binding<String>? = nil
    /// When set, a red "Copy Instagram caption" button sits on the header line.
    var copyCaption: (() -> Void)? = nil
    /// What's typed, kept as-is so spaces at the end aren't lost while typing.
    @State private var draft = ""

    private func normalized(_ s: String) -> String {
        let p = YouTubeText.split(s)
        return YouTubeText.fullTitle(p.base, tags: p.tags)
    }

    var body: some View {
        let full = YouTubeText.fullTitle(base, tags: tags)
        let leftOff = YouTubeText.leftOff(base, tags: tags)
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("Title on YouTube").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                if let copyCaption {
                    Spacer()
                    Button("Copy Instagram caption", action: copyCaption)
                        .font(.footnote)
                        .buttonStyle(.borderless)
                        .tint(.red)
                }
            }
            if let edit {
                TextField("YouTube title", text: $draft, axis: .vertical)
                    .font(.callout)
                    .lineLimit(1...4)
                    .onAppear { draft = edit.wrappedValue }
                    .onChange(of: draft) { _, v in edit.wrappedValue = v }
                    .onChange(of: edit.wrappedValue) { _, v in
                        // Changed from outside (Copy Instagram caption): show it.
                        if normalized(draft) != v { draft = v }
                    }
            } else {
                Text(full.isEmpty ? "—" : full).font(.callout)
            }
            if full.count > YouTubeText.limit {
                Text(leftOff.isEmpty
                     ? "\(full.count)/\(YouTubeText.limit) characters: too long for YouTube. The title will be cut short."
                     : "\(full.count)/\(YouTubeText.limit) characters: too long for YouTube, so these hashtags will be left off: \(DefaultHashtags.format(leftOff))")
                    .font(.caption).foregroundStyle(.orange)
            } else {
                Text("\(full.count)/\(YouTubeText.limit) characters").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - The carousel strip

/// A row of carousel tiles. Tap one to pick it: it's outlined, and the actions for just that item
/// (Edit, Move earlier, Move later, Remove) show under the row. Touch and hold one, then drag it
/// left or right to change the order. The first tile can be fixed (a clip that always comes first).
struct CarouselStrip<Item: Identifiable, Tile: View>: View where Item.ID == UUID {
    @Binding var items: [Item]
    /// Item numbers start here (2 when a fixed clip comes first).
    var firstNumber = 1
    var fixedFirst: AnyView? = nil
    /// After the last tile (the + for adding more).
    var trailing: AnyView? = nil
    let tile: (Item) -> Tile
    let isVideo: (Item) -> Bool
    let onTap: (Item) -> Void
    let onRemove: (Item) -> Void
    /// The picked item, when someone else keeps it (Edit Post: always the item in its preview).
    var selection: Binding<UUID?>? = nil

    @State private var ownSelection: UUID?
    private var selected: UUID? {
        get { selection?.wrappedValue ?? ownSelection }
        nonmutating set { if let selection { selection.wrappedValue = newValue } else { ownSelection = newValue } }
    }
    /// The tile being dragged, where it started, where it is now, and how far the finger has moved.
    @State private var dragging: UUID?
    @State private var dragFrom = 0
    @State private var dragAt = 0
    @State private var dragX: CGFloat = 0

    /// One tile's width plus the gap after it.
    private let step: CGFloat = 80

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if let fixedFirst { fixedFirst }
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                        tileView(item, index: i)
                    }
                    if let trailing { trailing }
                }
                .padding(.vertical, 4)
            }
            .scrollDisabled(dragging != nil)
            if let id = selected, let i = items.firstIndex(where: { $0.id == id }) {
                actions(for: items[i], index: i)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: selected)
        .onChange(of: items.map(\.id)) { _, ids in
            if selection == nil, let s = selected, !ids.contains(s) { selected = nil }
        }
    }

    private func tileView(_ item: Item, index i: Int) -> some View {
        let number = i + firstNumber
        let isDragging = dragging == item.id
        return CarouselTileFrame(label: "\(number)", isVideo: isVideo(item), highlighted: selected == item.id || isDragging) {
            tile(item)
        }
        .overlay(alignment: .topTrailing) {
            Button { onRemove(item) } label: {
                Image(systemName: "xmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.6))
                    .font(.title3)
            }
            .buttonStyle(.plain)
            .padding(2)
            .accessibilityLabel("Remove item \(number)")
        }
        .scaleEffect(isDragging ? 1.1 : 1)
        .shadow(color: .black.opacity(isDragging ? 0.5 : 0), radius: 6)
        .offset(x: isDragging ? dragX - CGFloat(dragAt - dragFrom) * step : 0)
        .zIndex(isDragging ? 1 : 0)
        .contentShape(Rectangle())
        .onTapGesture {
            // Kept by Edit Post: there's always one picked. On its own: tap again to unpick.
            selected = selection == nil && selected == item.id ? nil : item.id
        }
        .gesture(
            LongPressGesture(minimumDuration: 0.3)
                // Measured on the whole screen: the tile moves under your finger as the others make
                // room, and measuring on the tile itself made it jump around.
                .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
                .onChanged { value in
                    guard case .second(true, let drag) = value else { return }
                    if dragging != item.id {
                        dragging = item.id
                        dragFrom = items.firstIndex(where: { $0.id == item.id }) ?? i
                        dragAt = dragFrom
                        if selection == nil { selected = nil }
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    }
                    let dx = drag?.translation.width ?? 0
                    dragX = dx
                    let target = min(max(0, dragFrom + Int((dx / step).rounded())), items.count - 1)
                    if target != dragAt, let now = items.firstIndex(where: { $0.id == item.id }) {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            items.move(fromOffsets: IndexSet(integer: now), toOffset: target > now ? target + 1 : target)
                        }
                        dragAt = target
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }
                }
                .onEnded { _ in
                    withAnimation(.easeOut(duration: 0.15)) {
                        dragging = nil
                        dragX = 0
                    }
                }
        )
        .accessibilityAction(named: "Edit") { onTap(item) }
    }

    /// Edit, move and remove for the picked item; moves are only offered where there's room.
    private func actions(for item: Item, index i: Int) -> some View {
        HStack(spacing: 8) {
            Button { onTap(item) } label: { Label("Edit", systemImage: "slider.horizontal.3") }
            if i > 0 {
                Button { withAnimation { items.swapAt(i, i - 1) }; selected = item.id } label: {
                    Label("Earlier", systemImage: "arrow.left")
                }
            }
            if i < items.count - 1 {
                Button { withAnimation { items.swapAt(i, i + 1) }; selected = item.id } label: {
                    Label("Later", systemImage: "arrow.right")
                }
            }
            Spacer(minLength: 0)
            Button(role: .destructive) { selected = nil; onRemove(item) } label: {
                Label("Remove", systemImage: "trash").labelStyle(.iconOnly)
            }
            .tint(.red)
            .accessibilityLabel("Remove item \(i + firstNumber)")
        }
        .labelStyle(.titleAndIcon)
        .font(.footnote)
        .buttonStyle(.bordered)
        .controlSize(.small)
    }
}

/// A yellow + at the end of a carousel strip: pick photos or videos to add.
struct CarouselAddTile: View {
    @Binding var picks: [PhotosPickerItem]
    let room: Int
    var busy = false

    var body: some View {
        PhotosPicker(selection: $picks, maxSelectionCount: max(1, room),
                     matching: .any(of: [.images, .videos]), preferredItemEncoding: .current) {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Theme.accent.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                if busy {
                    ProgressView()
                } else {
                    Image(systemName: "plus").font(.title2.weight(.semibold)).foregroundStyle(Theme.accent)
                }
            }
            .frame(width: 72, height: 90)
        }
        .disabled(room <= 0 || busy)
        .opacity(room <= 0 ? 0.35 : 1)
        .accessibilityLabel("Add photos or videos")
    }
}

/// One tile: the picture at the carousel's 4:5 shape, with its number.
struct CarouselTileFrame<Content: View>: View {
    let label: String
    var isVideo = false
    var highlighted = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .frame(width: 72, height: 90)
            .background(Color.secondary.opacity(0.15))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8).stroke(Theme.accent, lineWidth: highlighted ? 2 : 0)
            }
            .overlay(alignment: .bottomTrailing) {
                Text(label).font(.caption2.weight(.bold)).foregroundStyle(.white)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(.black.opacity(0.55), in: Capsule())
                    .padding(3)
            }
            .overlay(alignment: .bottomLeading) {
                if isVideo {
                    Image(systemName: "video.fill").font(.caption2).foregroundStyle(.white)
                        .padding(4).shadow(radius: 2)
                }
            }
    }
}

/// The picture for a carousel item's tile.
struct ExtraThumb: View {
    let item: ExtraMedia
    var body: some View {
        if let thumb = item.thumbnail {
            Image(uiImage: thumb).resizable().scaledToFill()
        } else {
            Image(systemName: item.isVideo ? "video" : "photo").foregroundStyle(.secondary)
        }
    }
}

// MARK: - Carousel for a clip (the clip comes first)

/// The carousel part of the clip editor: the clip, then any photos and videos after it.
struct CarouselEditor: View {
    @Binding var items: [ExtraMedia]
    /// The clip, for its tile and its 4:5 framing.
    var clip: Binding<ClipSuggestion>? = nil
    var analysis: VideoAnalysis? = nil

    @State private var picks: [PhotosPickerItem] = []
    @State private var loading = false
    @State private var error: String?
    @State private var editing: UUID?
    @State private var editingClip = false
    @State private var clipThumb: UIImage?

    private let maxExtras = 9  // Instagram allows 10 items, and the clip is the first

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Image(systemName: "square.stack.fill").foregroundStyle(Theme.accent)
                Text("Carousel").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if items.isEmpty {
                    PhotosPicker(selection: $picks, maxSelectionCount: maxExtras,
                                 matching: .any(of: [.images, .videos]), preferredItemEncoding: .current) {
                        Label("Add photos or videos", systemImage: "plus")
                    }
                    .font(.footnote)
                    .disabled(loading)
                }
            }
            if loading && items.isEmpty { ProgressView().frame(maxWidth: .infinity) }
            if !items.isEmpty {
                CarouselStrip(items: $items, firstNumber: 2, fixedFirst: AnyView(clipTile),
                              trailing: AnyView(CarouselAddTile(picks: $picks, room: maxExtras - items.count, busy: loading)),
                              tile: { ExtraThumb(item: $0) }, isVideo: \.isVideo,
                              onTap: { editing = $0.id },
                              onRemove: { item in item.delete(); items.removeAll { $0.id == item.id } })
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            Text(items.isEmpty
                 ? "Add photos or videos after the clip to post a carousel on Instagram."
                 : "Posts on Instagram as a carousel of \(items.count + 1) at 4:5. Tap an item for its options; touch and hold one, then drag it, to reorder. YouTube gets the clip at full height.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onChange(of: picks) { _, new in
            guard !new.isEmpty else { return }
            Task {
                loading = true
                error = nil
                defer { loading = false; picks = [] }
                do {
                    items += try await ExtraMedia.load(new, limit: maxExtras - items.count)
                } catch {
                    self.error = error.localizedDescription
                }
            }
        }
        .sheet(item: Binding(get: { editing.map(EditingID.init) }, set: { editing = $0?.id })) { e in
            if let i = items.firstIndex(where: { $0.id == e.id }) {
                NavigationStack { ExtraItemEditor(item: $items[i], number: i + 2) }
            }
        }
        .sheet(isPresented: $editingClip, onDismiss: { Task { await makeClipThumb() } }) {
            if let clip, let analysis {
                NavigationStack { ClipCarouselFramer(clip: clip, analysis: analysis) }
            }
        }
        .task(id: items.isEmpty) { if !items.isEmpty { await makeClipThumb() } }
    }

    private var clipTile: some View {
        Button { editingClip = clip != nil && analysis != nil } label: {
            CarouselTileFrame(label: "1", isVideo: true) {
                if let clipThumb {
                    Image(uiImage: clipThumb).resizable().scaledToFill()
                } else {
                    Image(systemName: "film").font(.title2).foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Item 1, the clip. Frame it for the carousel.")
    }

    /// The clip's first frame, framed for the carousel.
    private func makeClipThumb() async {
        guard let clip = clip?.wrappedValue, let analysis else { return }
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: analysis.url))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 900, height: 900)
        guard let cg = try? await gen.image(at: CMTime(seconds: clip.start + 0.5, preferredTimescale: 600)).image else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("clipthumb-\(clip.id.uuidString).jpg")
        ExtraMedia.writeFramedThumb(UIImage(cgImage: cg), framing: clip.carouselFramingValue(source: analysis.sourceSize),
                                    source: analysis.sourceSize, to: url)
        clipThumb = UIImage(contentsOfFile: url.path)
    }
}

/// Wraps an id for `.sheet(item:)`.
struct EditingID: Identifiable, Hashable { let id: UUID }

// MARK: - Editing one item

/// Edit one carousel photo or video: framing (pinch and drag), and for videos the part to use
/// and on-screen text. What you see is what posts.
struct ExtraItemEditor: View {
    @Binding var item: ExtraMedia
    let number: Int
    /// It's the only item: a video posts as a vertical Reel, so it's edited in that shape.
    var alone = false
    @State private var image: UIImage?
    @State private var ready = false

    var body: some View {
        Group {
            if ready && item.isVideo {
                // A video gets the full clip editor (trim with the waveform, text, framing), at 4:5.
                CarouselVideoEditor(item: $item, number: number, tall: alone)
            } else if ready {
                CarouselItemEditor(
                    title: alone ? "Photo" : "Photo \(number)",
                    videoURL: item.isVideo ? item.url : nil,
                    image: image,
                    sourceSize: item.sourceSize,
                    duration: item.duration ?? 0,
                    framing: Binding(get: { item.framingValue }, set: { item.framing = $0 }),
                    start: Binding(get: { item.startValue }, set: { item.start = $0 }),
                    end: Binding(get: { item.endValue }, set: { item.end = $0 }),
                    text: Binding(get: { item.textValue }, set: { item.text = $0.isEmpty ? nil : $0 }),
                    textColor: Binding(get: { item.textColorChoice }, set: { item.textColor = $0.rawValue }),
                    textSeconds: Binding(get: { item.textSeconds }, set: { item.textSeconds = $0 }),
                    textTop: Binding(get: { item.textTopValue }, set: { item.textTop = $0 }),
                    canTrim: item.isVideo, canEditText: item.isVideo,
                    onDone: { item.writeThumbnail(image: image) })
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            if item.width == nil || (item.isVideo && item.duration == nil) {
                var copy = item
                await copy.readInfo()
                item = copy
            }
            if !item.isVideo { image = UIImage(contentsOfFile: item.url.path) }
            ready = true
        }
    }
}

/// A carousel video in the full clip editor: trim (with the waveform and phrase breaths), on-screen
/// text and framing, at the carousel's 4:5. Changes go straight into the item.
struct CarouselVideoEditor: View {
    @Binding var item: ExtraMedia
    let number: Int
    /// On its own: the vertical frame (its own framing and text spot), like the post's preview.
    var tall = false
    @Environment(\.dismiss) private var dismiss
    @State private var analysis: VideoAnalysis?
    @State private var clip = ClipSuggestion(start: 0, end: 1, title: "", why: "", onScreenText: "", caption: "", hashtags: [])
    @State private var progress = 0.0
    @State private var status = "Getting the video ready…"
    @State private var failure: String?

    var body: some View {
        ZStack {
            if let analysis {
                ClipEditorView(clip: $clip, analysis: analysis, showsCover: false, carouselItem: true, tallItem: tall,
                               title: tall ? "Video" : "Video \(number)")
            } else if let failure {
                ContentUnavailableView {
                    Label("Can't open this video", systemImage: "exclamationmark.triangle")
                } description: { Text(failure) }
            } else {
                VStack(spacing: 14) {
                    ProgressView(value: progress).frame(maxWidth: 240)
                    Text(status).font(.headline)
                }
                .padding()
            }
        }
        .navigationTitle(tall ? "Video" : "Video \(number)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
        .onChange(of: clip) { _, c in
            guard analysis != nil else { return }
            item.start = c.start
            item.end = c.end
            item.text = c.onScreenText.isEmpty ? nil : c.onScreenText
            item.textSeconds = c.textSeconds
            item.textColor = c.textColor
            if tall {
                item.tallTextTop = c.textTop
                if let f = c.framing { item.tallFraming = f }
            } else {
                item.textTop = c.textTop
                if let f = c.framing { item.framing = f }
            }
        }
        .onDisappear { item.writeThumbnail() }
        .task {
            guard analysis == nil, failure == nil else { return }
            do {
                let a = try await VideoAnalyzer.analyze(url: item.url, minimumDuration: 1, requireAudio: false) { p, label in
                    Task { @MainActor in progress = p; status = label }
                }
                var c = ClipSuggestion(start: item.startValue, end: item.end ?? a.duration, title: "Clip \(number)", why: "",
                                       onScreenText: item.textValue, caption: "", hashtags: [])
                if item.width == nil {
                    item.width = Double(a.sourceSize.width); item.height = Double(a.sourceSize.height)
                }
                c.framing = tall ? item.tallFramingValue : (item.framing ?? Framing.automatic(for: a.sourceSize, in: Framing.carousel))
                c.textSeconds = item.textSeconds
                c.textColor = item.textColor
                c.textTop = tall ? item.tallTextTopValue : item.textTopValue
                c.title = tall ? "Video" : "Video \(number)"
                c.fromClaude = false
                clip = c
                if item.duration == nil { item.duration = a.duration }
                analysis = a
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

/// The clip as the carousel's first item: only its framing in the 4:5 frame (trim and text are the clip's).
struct ClipCarouselFramer: View {
    @Binding var clip: ClipSuggestion
    let analysis: VideoAnalysis

    var body: some View {
        CarouselItemEditor(
            title: "Video 1",
            videoURL: analysis.url, image: nil, sourceSize: analysis.sourceSize, duration: analysis.duration,
            framing: Binding(get: { clip.carouselFramingValue(source: analysis.sourceSize) }, set: { clip.carouselFraming = $0 }),
            start: .constant(clip.start), end: .constant(clip.end),
            text: .constant(clip.onScreenText), textColor: .constant(clip.textColorChoice),
            textSeconds: .constant(clip.textSeconds),
            textTop: Binding(get: { clip.carouselTextTop }, set: { clip.carouselTextTopSet = $0 }),
            canTrim: false, canEditText: false,
            note: "This is how the clip looks in the carousel. Its trim and text are set in the clip editor; YouTube gets it at full height.")
    }
}

/// The editor itself, shared by carousel photos, videos and the clip.
struct CarouselItemEditor: View {
    let title: String
    let videoURL: URL?
    let image: UIImage?
    let sourceSize: CGSize
    let duration: Double
    @Binding var framing: Framing
    @Binding var start: Double
    @Binding var end: Double
    @Binding var text: String
    @Binding var textColor: TextColorChoice
    @Binding var textSeconds: Double?
    @Binding var textTop: Double
    var canTrim = true
    var canEditText = true
    var note: String? = nil
    var onDone: () -> Void = {}

    @StateObject private var looper = LoopingPlayer()
    @Environment(\.dismiss) private var dismiss
    private let canvas = Framing.carousel

    private var isVideo: Bool { videoURL != nil }
    private var textLength: Double {
        let s = textSeconds ?? TextDefaults.seconds
        return s <= 0 ? end - start : min(s, end - start)
    }
    private var showsTextNow: Bool {
        guard isVideo else { return true }
        let t = looper.currentTime - start
        return t >= 0.3 && t <= textLength
    }

    var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    FramedPreview(player: looper.player, source: sourceSize, framing: $framing,
                                  text: isVideo ? text : "", textColor: textColor.uiColor, showText: showsTextNow,
                                  textTop: isVideo ? $textTop : nil, canvas: canvas, image: image,
                                  onTap: { if isVideo { looper.togglePlay() } })
                        .frame(maxHeight: 440)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 12))

                    framingButtons

                    if isVideo && canTrim && duration > 1 {
                        trimControls
                    }
                    if isVideo && canEditText {
                        textControls
                    }
                    if let note {
                        Text(note).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { looper.pause(); onDone(); dismiss() }
                }
            }
        .onAppear { if let videoURL { looper.load(url: videoURL, start: start, end: end) } }
        .onDisappear { looper.pause(); onDone() }
        .onChange(of: start) { _, _ in looper.setRange(start: start, end: end) }
        .onChange(of: end) { _, _ in looper.setRange(start: start, end: end) }
    }

    private var framingButtons: some View {
        let fill = Framing.fillZoom(sourceSize, in: canvas)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button("Fill frame") { framing = Framing(zoom: fill) }
                    .buttonStyle(.bordered)
                    .tint(abs(framing.zoom - fill) < 0.01 && framing.offsetX == 0 && framing.offsetY == 0 ? Theme.accent : .secondary)
                Button("Whole picture") { framing = Framing(zoom: 1) }
                    .buttonStyle(.bordered)
                    .tint(framing.zoom <= 1.001 ? Theme.accent : .secondary)
                Spacer()
            }
            .controlSize(.small)
            Text(framing.hasBars(sourceSize, in: canvas)
                 ? "Black shows around the picture. Pinch to zoom in, or tap Fill frame."
                 : "Pinch to zoom, drag to move\(isVideo ? ", tap to pause" : ""). It posts exactly like this, at 4:5.")
                .font(.caption)
                .foregroundStyle(framing.hasBars(sourceSize, in: canvas) ? .orange : .secondary)
        }
    }

    private var trimControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Part to use").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Text("\(timecode(start, tenths: true)) – \(timecode(end, tenths: true)) · \(String(format: "%.1f s", end - start))")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            HStack {
                Text("Start").font(.caption).frame(width: 36, alignment: .leading)
                Slider(value: Binding(get: { start }, set: { start = min($0, end - 1) }), in: 0...max(1, duration))
            }
            HStack {
                Text("End").font(.caption).frame(width: 36, alignment: .leading)
                Slider(value: Binding(get: { end }, set: { end = max($0, start + 1) }), in: 0...max(1, duration))
            }
            if end - start > 60 {
                Text("Instagram carousel videos can be up to 60 seconds. Trim it to fit.")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private var textControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("On-screen text").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                TextColorMenu(color: textColor) { textColor = $0 }.equatable()
            }
            TextField("Leave empty for no text", text: $text)
                .textFieldStyle(.roundedBorder)
            HStack(spacing: 4) {
                Text((textSeconds ?? TextDefaults.seconds) == 0 ? "Shows for" : "Shows for the first")
                TextSecondsMenu(seconds: textSeconds) { textSeconds = $0 }.equatable()
                Text(".")
            }
            .font(.caption).foregroundStyle(.secondary)
            if !text.trimmingCharacters(in: .whitespaces).isEmpty {
                Text("To move it, hold the text in the preview and drag it up or down.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}


// MARK: - A post's carousel (Edit Post)

/// The post's clip after re-editing it from Edit Post, waiting for Save: nothing is made or
/// uploaded until then.
struct PendingClip {
    var clip: ClipSuggestion
    var analysis: VideoAnalysis
    /// Edited from the original video (in Photos or Your footage), not the posted file.
    var usingOriginal: Bool
}

/// One item of a scheduled post while you edit it: already on the server, or newly added here
/// (or downloaded to edit it), with its own framing at 4:5.
struct PostEntry: Identifiable, Hashable {
    var id = UUID()
    var remote: MediaRef?
    var local: ExtraMedia?
    /// It was the post's first item (the clip), so the post still knows how to re-edit it.
    var wasFirst = false
    var isVideo: Bool { local?.isVideo ?? remote?.isVideo ?? false }
    /// What's in this slot, to tell whether anything changed.
    var signature: String { local.map { "new:\($0.id)" } ?? remote?.key ?? "" }
}

/// Edit Post's photos and videos: add, remove, reorder, and tap one to frame it (and trim videos).
/// Nothing changes on the post until you tap Save.
struct PostCarouselSection: View {
    @Binding var entries: [PostEntry]
    let post: Post
    var disabled = false
    /// Opens an item in its editor (Edit Post shows it: a sheet opened from inside a form row
    /// closed Edit Post along with it).
    let onOpen: (PostEntry) -> Void
    /// The picked item, kept in step with Edit Post's preview.
    var selection: Binding<UUID?>? = nil
    @EnvironmentObject var posts: PostsStore

    @State private var thumbs: [UUID: UIImage] = [:]
    @State private var picks: [PhotosPickerItem] = []
    @State private var loading: String?
    @State private var error: String?

    var body: some View {
        Group {
            if entries.count > 1 {
                Section {
                    CarouselStrip(items: $entries,
                                  trailing: AnyView(CarouselAddTile(picks: $picks, room: 10 - entries.count, busy: loading != nil)),
                                  tile: { entry in thumb(entry) }, isVideo: { $0.isVideo },
                                  onTap: { onOpen($0) },
                                  onRemove: { e in
                                      if let local = e.local, !CarouselOriginals.keeps(local) { local.delete() }
                                      entries.removeAll { $0.id == e.id }
                                  },
                                  selection: selection)
                    .disabled(disabled || loading != nil)
                    if let loading {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(loading).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    if let error { Text(error).font(.caption).foregroundStyle(.red) }
                } header: {
                    Text("Carousel · \(entries.count) items")
                } footer: {
                    Text("Posts at 4:5. Tap an item for its options; touch and hold one, then drag it, to reorder. YouTube gets the first video at full height.")
                }
            } else {
                // One item: just a way to start a carousel.
                Section {
                    HStack(spacing: 8) {
                        PhotosPicker(selection: $picks, maxSelectionCount: 9,
                                     matching: .any(of: [.images, .videos]), preferredItemEncoding: .current) {
                            Label("Add to make a carousel", systemImage: "plus")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Theme.accent)
                        }
                        .disabled(disabled || loading != nil)
                        if loading != nil { ProgressView().controlSize(.small) }
                    }
                    if let error { Text(error).font(.caption).foregroundStyle(.red) }
                }
            }
        }
        .onChange(of: picks) { _, new in
            guard !new.isEmpty else { return }
            Task {
                loading = "Adding…"
                error = nil
                defer { loading = nil; picks = [] }
                do {
                    let added = try await ExtraMedia.load(new, limit: 10 - entries.count)
                    entries += added.map { PostEntry(local: $0) }
                } catch {
                    self.error = error.localizedDescription
                }
            }
        }
        .task(id: entries.map(\.id)) { await loadThumbs() }
    }

    @ViewBuilder
    private func thumb(_ e: PostEntry) -> some View {
        if let local = e.local {
            ExtraThumb(item: local)
        } else if let image = thumbs[e.id] {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            Image(systemName: e.isVideo ? "video" : "photo").foregroundStyle(.secondary)
        }
    }

    private func loadThumbs() async {
        for e in entries where e.local == nil && thumbs[e.id] == nil {
            guard let m = e.remote, let url = try? await posts.previewURL(for: m) else { continue }
            if m.isVideo {
                let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                gen.appliesPreferredTrackTransform = true
                gen.maximumSize = CGSize(width: 300, height: 300)
                if let cg = try? await gen.image(at: CMTime(seconds: 0.5, preferredTimescale: 600)).image {
                    thumbs[e.id] = UIImage(cgImage: cg)
                }
            } else if let r = try? await URLSession.shared.data(from: url), let image = UIImage(data: r.0) {
                thumbs[e.id] = image.preparingThumbnail(of: CGSize(width: 240, height: 240 * image.size.height / max(1, image.size.width))) ?? image
            }
        }
    }
}

enum PostCarouselSave {
    /// Saves Edit Post's photos and videos: makes and uploads new or re-framed items, makes anything
    /// that isn't 4:5 yet into 4:5 when it's a carousel, keeps a tall copy of the first video for YouTube,
    /// and puts it all on the post in the new order.
    @MainActor
    static func run(_ entries: [PostEntry], post: Post, posts: PostsStore, clipEdit: PendingClip? = nil,
                    report: @escaping JobCenter.Report) async throws {
        let carousel = entries.count > 1
        var media: [(key: String, type: String)] = []
        // The tall clip for YouTube stays only while the clip is still in the post, unchanged.
        var youtube: (key: String, type: String)? = clipEdit == nil && entries.contains(where: { $0.wasFirst && $0.local == nil })
            ? post.youtubeMedia.map { (key: $0.key, type: "youtube") } : nil
        for (i, e) in entries.enumerated() {
            let label = "item \(i + 1) of \(entries.count)"
            // The post's clip, re-edited: made from its source now, at full height (and 4:5 in a carousel).
            if e.wasFirst, e.local == nil, let edit = clipEdit {
                report("Making the clip…", 0)
                let tall = try await ClipRenderer.render(clip: edit.clip, analysis: edit.analysis) { p in report("Making the clip…", p) }
                report("Uploading the clip…", nil)
                let tallUp = try await APIClient.shared.upload(file: tall)
                try? FileManager.default.removeItem(at: tall)
                if carousel {
                    report("Making the clip at 4:5…", 0)
                    let sq = try await ClipRenderer.renderCarousel(clip: edit.clip, analysis: edit.analysis) { p in
                        report("Making the clip at 4:5…", p)
                    }
                    let up = try await APIClient.shared.upload(file: sq)
                    try? FileManager.default.removeItem(at: sq)
                    media.append(up)
                    youtube = (key: tallUp.key, type: "youtube")
                } else {
                    media.append(tallUp)
                }
                continue
            }
            var item = e.local
            if item == nil, let m = e.remote {
                var keepAsIs = true
                if carousel { keepAsIs = await isCarouselShape(m, posts: posts) }
                if keepAsIs {
                    media.append((key: m.key, type: m.type))
                    continue
                }
                // The post's clip, with its original video on this phone: made at 4:5 straight from it.
                if e.wasFirst, m.isVideo, let plan = post.plan, let made = try await clipAt45(plan: plan, postID: post.id, report: report) {
                    report("Uploading \(label)…", nil)
                    media.append(try await APIClient.shared.upload(file: made, contentType: "video/mp4"))
                    try? FileManager.default.removeItem(at: made)
                    if youtube == nil { youtube = (key: m.key, type: "youtube") }
                    continue
                }
                // Not 4:5 yet: download it and make it 4:5 (filling the frame, centered).
                report("Getting \(label)…", nil)
                let file = try await PostFiles.download(m, posts: posts)
                if m.isVideo {
                    item = try await ExtraMedia.video(at: file, moving: true)
                    // A tall first video stays as is for YouTube.
                    if youtube == nil { youtube = (key: m.key, type: "youtube") }
                } else {
                    item = (try? Data(contentsOf: file)).flatMap(ExtraMedia.photo(data:))
                }
            }
            guard let item else { continue }
            if carousel {
                // Made at 4:5.
                let up = try await ExtraMedia.upload([item], first: i + 1, total: entries.count) { step, p in report(step, p) }
                media += up
                // A new first video: its tall version goes to YouTube.
                if youtube == nil, item.isVideo, !media.contains(where: { $0.type == "video" && $0.key != up.first?.key }) {
                    report("Making the YouTube version…", 0)
                    let tall = try await ClipRenderer.render(
                        source: item.url, start: item.startValue, end: item.endValue, text: item.textValue, framing: item.tallFramingValue,
                        textSeconds: item.textDuration, textColor: item.textColorChoice.uiColor,
                        textTop: item.tallTextTopValue,
                        fades: item.isTrimmed) { p in report("Making the YouTube version…", p) }
                    let t = try await APIClient.shared.upload(file: tall, contentType: "video/mp4")
                    youtube = (key: t.key, type: "youtube")
                    try? FileManager.default.removeItem(at: tall)
                }
            } else {
                // A single item: a vertical Reel (or a photo) instead.
                report("Preparing \(label)…", 0)
                let file: URL, type: String
                if item.isVideo {
                    file = try await ClipRenderer.render(
                        source: item.url, start: item.startValue, end: item.endValue, text: item.textValue, framing: item.tallFramingValue,
                        textSeconds: item.textDuration, textColor: item.textColorChoice.uiColor,
                        textTop: item.tallTextTopValue,
                        fades: item.isTrimmed) { p in report("Preparing \(label)…", p) }
                    type = "video/mp4"
                } else {
                    let made = try await item.render { _ in }
                    file = made.file; type = made.contentType
                }
                report("Uploading \(label)…", nil)
                let up = try await APIClient.shared.upload(file: file, contentType: type)
                media.append(up)
                try? FileManager.default.removeItem(at: file)
                CarouselOriginals.remember(up.key, item: item)
            }
        }
        // Back to one video that used to be a carousel's clip: post its tall version as the Reel.
        if !carousel, clipEdit == nil, let only = entries.first, only.wasFirst, only.local == nil, let tall = post.youtubeMedia {
            media = [(key: tall.key, type: "video")]
        }
        // The first item moved or changed: the post no longer knows how to re-edit it as a clip.
        let keepsPlan = entries.first?.wasFirst == true && entries.first?.local == nil
        // A re-edited clip: its new trim, text and framing, and a Reel's cover.
        let newPlan = clipEdit.flatMap { c in
            c.usingOriginal ? ClipPlan.json(clip: c.clip, assetId: c.analysis.sourceAssetID,
                                            projectId: c.analysis.sourceProjectID, offset: c.analysis.sourceOffset) : nil
        }
        let cover = !carousel ? clipEdit.map { CoverDefaults.ms($0.clip.coverSeconds, length: $0.clip.length) } : nil
        report("Saving…", nil)
        try await posts.setMedia(post, media: media, youtube: carousel ? youtube : nil, keepsPlan: keepsPlan,
                                 plan: keepsPlan ? newPlan : nil, coverMs: cover)
        // Keep the re-edited clip's footage on this phone, around its new trim.
        if let c = clipEdit, c.usingOriginal {
            await KeptFootage.keep(postID: post.id, source: c.analysis.url, sourceOffset: c.analysis.sourceOffset,
                                   start: c.clip.start, end: c.clip.end)
        }
    }

    /// The post's clip at 4:5, made from its original video (in Photos or Your footage), or nil if it isn't on this phone.
    @MainActor
    private static func clipAt45(plan: ClipPlan, postID: String, report: @escaping JobCenter.Report) async throws -> URL? {
        guard let found = await ClipSource.find(plan, postID: postID) else { return nil }
        let asset = AVURLAsset(url: found.url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let n = try? await track.load(.naturalSize), let t = try? await track.load(.preferredTransform) else { return nil }
        let r = CGRect(origin: .zero, size: n).applying(t)
        let source = CGSize(width: abs(r.width), height: abs(r.height))
        let clip = plan.suggestion.shifted(by: -found.offset)
        report("Making the clip at 4:5…", 0)
        return try await ClipRenderer.render(source: found.url, start: clip.start, end: clip.end, text: clip.onScreenText,
                                             framing: clip.carouselFramingValue(source: source),
                                             textSeconds: clip.textDuration, textColor: clip.textColorChoice.uiColor,
                                             textTop: clip.carouselTextTop, canvas: ClipRenderer.carouselSize,
                                             textStart: clip.textStartValue,
                                             extras: clip.timedExtras(canvas: ClipRenderer.carouselSize)) { p in
            report("Making the clip at 4:5…", p)
        }
    }

    /// True when a file on the server is already about 4:5 (or between 4:5 and 1.91:1 for a photo).
    private static func isCarouselShape(_ m: MediaRef, posts: PostsStore) async -> Bool {
        guard let url = try? await posts.previewURL(for: m) else { return false }
        var size: CGSize?
        if m.isVideo {
            let asset = AVURLAsset(url: url)
            if let track = try? await asset.loadTracks(withMediaType: .video).first,
               let n = try? await track.load(.naturalSize), let t = try? await track.load(.preferredTransform) {
                let r = CGRect(origin: .zero, size: n).applying(t)
                size = CGSize(width: abs(r.width), height: abs(r.height))
            }
        } else if let r = try? await URLSession.shared.data(from: url), let image = UIImage(data: r.0) {
            size = image.size
        }
        guard let size, size.height > 0 else { return false }
        return abs(size.width / size.height - 0.8) < 0.02
    }
}


// MARK: - Cover frame

/// Where a Reel's cover is taken from when you haven't picked one: one second in, once the
/// on-screen text has faded in.
enum CoverDefaults {
    static let seconds = 1.0
    static func ms(_ seconds: Double?, length: Double) -> Int {
        Int((min(seconds ?? Self.seconds, max(0, length - 0.1)) * 1000).rounded())
    }
}

/// Pick the frame Instagram shows as a Reel's cover (on your profile grid and in Reels).
/// Shows the frame as it will look: framed, with the on-screen text.
struct CoverPickerRow: View {
    /// Where to get the video: a file here, or a link to the scheduled one.
    let load: () async throws -> URL
    /// The part of the video that's posted (a clip's trim), in seconds.
    var start: Double = 0
    var end: Double? = nil
    /// How the video sits in the vertical frame.
    var framing: Framing? = nil
    /// The on-screen text, drawn on the cover like the video has it.
    var text: String = ""
    var textColor: UIColor = .white
    var textTop: Double = Double(ClipRenderer.textTop)
    var textSeconds: Double = 0
    /// Seconds into the posted video (nil = the default, one second in).
    @Binding var seconds: Double?

    @State private var url: URL?
    @State private var duration: Double = 0
    @State private var source: CGSize = .zero
    @State private var image: UIImage?
    @State private var failed = false

    private var length: Double { max(0.1, (end ?? duration) - start) }
    private var at: Double { min(seconds ?? CoverDefaults.seconds, length) }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                Color.black
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else if !failed {
                    ProgressView()
                }
            }
            .frame(width: 72, height: 128)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 8) {
                Text("Cover at \(timecode(at, tenths: true))")
                    .font(.subheadline.weight(.semibold))
                Slider(value: Binding(get: { at }, set: { seconds = $0 }), in: 0...length)
                    .disabled(url == nil)
                Text("The frame Instagram shows on your profile grid and in Reels.")
                    .font(.caption).foregroundStyle(.secondary)
                if seconds != nil {
                    Button("Back to 1 second in") { seconds = nil }.font(.caption)
                }
            }
        }
        .padding(.vertical, 4)
        .task {
            guard url == nil else { return }
            do {
                let u = try await load()
                let asset = AVURLAsset(url: u)
                duration = (try? await asset.load(.duration).seconds) ?? 0
                if let track = try? await asset.loadTracks(withMediaType: .video).first,
                   let n = try? await track.load(.naturalSize), let t = try? await track.load(.preferredTransform) {
                    let r = CGRect(origin: .zero, size: n).applying(t)
                    source = CGSize(width: abs(r.width), height: abs(r.height))
                }
                url = u
            } catch {
                failed = true
            }
        }
        .task(id: "\(url?.absoluteString ?? "")|\(Int((at * 10).rounded()))|\(text)|\(framing.map { "\($0)" } ?? "")") {
            guard let url else { return }
            try? await Task.sleep(for: .milliseconds(120))  // wait for the slider to settle
            guard !Task.isCancelled else { return }
            let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 640, height: 640)
            gen.requestedTimeToleranceBefore = .zero
            gen.requestedTimeToleranceAfter = .zero
            guard let cg = try? await gen.image(at: CMTime(seconds: start + at, preferredTimescale: 600)).image else { return }
            let picture = UIImage(cgImage: cg)
            let showsText = !text.trimmingCharacters(in: .whitespaces).isEmpty && at >= 0.3 && (textSeconds <= 0 || at <= textSeconds)
            image = Self.cover(picture, framing: framing, source: source, text: showsText ? text : "", color: textColor, top: textTop)
        }
    }

    /// The frame in the vertical shape, framed, with the text and its band on top.
    static func cover(_ picture: UIImage, framing: Framing?, source: CGSize, text: String, color: UIColor, top: Double) -> UIImage {
        let canvas = Framing.canvas
        let base: UIImage = framing.flatMap { f in source.width > 0 ? ExtraMedia.framed(picture, framing: f, source: source, canvas: canvas, width: 270) : nil }
            ?? picture
        guard let textImage = ClipRenderer.textImage(text, color: color), framing != nil else { return base }
        let k = base.size.width / canvas.width
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: base.size, format: format).image { ctx in
            base.draw(at: .zero)
            let h = ClipRenderer.bandHeight(for: textImage.size.height)
            let midY = (CGFloat(top) - ClipRenderer.textPad + textImage.size.height / 2) * k
            let band = ClipRenderer.bandColor(for: color)
            let colors = ClipRenderer.bandStops.map { band.withAlphaComponent($0.alpha).cgColor } as CFArray
            let locations = ClipRenderer.bandStops.map { $0.location }
            if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locations) {
                ctx.cgContext.drawLinearGradient(g, start: CGPoint(x: 0, y: midY - h * k / 2), end: CGPoint(x: 0, y: midY + h * k / 2), options: [])
            }
            let w = textImage.size.width * k, th = textImage.size.height * k
            textImage.draw(in: CGRect(x: (base.size.width - w) / 2, y: midY - th / 2, width: w, height: th))
        }
    }
}

/// The cover picker as its own form section (posts made from a finished video).
struct CoverPicker: View {
    let load: () async throws -> URL
    @Binding var seconds: Double?

    var body: some View {
        Section("Cover") { CoverPickerRow(load: load, seconds: $seconds) }
    }
}

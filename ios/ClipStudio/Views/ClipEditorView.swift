import AVKit
import SwiftUI

/// Plays one stretch of a video on a loop.
@MainActor
final class LoopingPlayer: ObservableObject {
    let player = AVPlayer()
    @Published var currentTime: Double = 0
    @Published private(set) var isPlaying = false
    private var start: Double = 0
    private var statusObserver: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var timeObserver: Any?

    func load(url: URL, start: Double, end: Double) {
        if player.currentItem == nil {
            player.replaceCurrentItem(with: AVPlayerItem(url: url))
        }
        if statusObserver == nil {
            statusObserver = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] p, _ in
                let playing = p.timeControlStatus != .paused
                Task { @MainActor in self?.isPlaying = playing }
            }
        }
        if timeObserver == nil {
            timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1.0 / 30, preferredTimescale: 600), queue: .main) { [weak self] t in
                Task { @MainActor in self?.currentTime = t.seconds }
            }
        }
        if endObserver == nil {
            endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
                Task { @MainActor in
                    guard let self, (note.object as? AVPlayerItem) === self.player.currentItem else { return }
                    self.restart()
                }
            }
        }
        setRange(start: start, end: end)
    }

    func setRange(start: Double, end: Double) {
        self.start = start
        player.currentItem?.forwardPlaybackEndTime = CMTime(seconds: end, preferredTimescale: 600)
        restart()
    }

    /// Jump close to the end, to hear how the clip lands.
    func previewEnding(end: Double) {
        player.seek(to: CMTime(seconds: max(start, end - 4), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        player.play()
    }

    /// Move the playhead to any point (from touching the waveform) and keep playing.
    func seek(to t: Double) {
        currentTime = t
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        player.play()
    }

    func restart() {
        player.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        player.play()
    }

    func pause() { player.pause() }

    func togglePlay() {
        if player.timeControlStatus == .playing { player.pause() } else { player.play() }
    }

    deinit {
        statusObserver?.invalidate()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let timeObserver { player.removeTimeObserver(timeObserver) }
    }
}

struct ClipEditorView: View {
    @Binding var clip: ClipSuggestion
    let analysis: VideoAnalysis
    /// When set, the editor saves back to an existing scheduled post instead of offering Schedule.
    /// The scheduled post this re-edit replaces the video of (its page shows "Saving…" meanwhile).
    var postID: String? = nil
    /// A Reel can have a cover frame (a carousel's cover is its first item).
    var showsCover = true
    /// Editing a carousel item (not the post's clip): the 4:5 frame, and only the video itself.
    var carouselItem = false
    /// A carousel item that's now on its own: edited in the vertical frame instead of 4:5.
    var tallItem = false
    /// The title at the top (e.g. "Video 2"); otherwise the clip's own title.
    var title: String? = nil
    /// Re-editing from Edit Post: Done hands the edited clip back, and Edit Post's Save makes it.
    var onSaveLater: ((ClipSuggestion) -> Void)? = nil
    var onSaveToPost: ((URL, ClipSuggestion) async throws -> Void)? = nil

    @StateObject private var looper = LoopingPlayer()
    @ObservedObject private var jobs = JobCenter.shared
    @State private var originalLook: Look?
    @Environment(\.dismiss) private var dismiss
    @State private var savedToPost = false
    @State private var rendering = false
    @State private var renderProgress = 0.0
    @State private var message: String?
    @State private var saved = false

    @State private var showSchedule = false
    @State private var captioning = false
    @State private var captionError: String?
    @State private var showCaptionLines = false
    @State private var hashtagText = ""
    @State private var youtubeTagText = ""

    /// The finished file, kept on the clip so scheduling can reuse it.
    private var output: URL? {
        get { clip.renderedURL }
        nonmutating set {
            clip.renderedURL = newValue
            if newValue == nil { savedToPost = false }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(timecode(clip.start, tenths: true)) – \(timecode(clip.end, tenths: true))")
                        .font(.headline.monospacedDigit())
                    Spacer()
                    Text(String(format: "%.1f s", clip.length))
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(clip.length > 90 ? .orange : .secondary)
                }

                FramedPreview(player: looper.player, source: analysis.sourceSize, framing: framingBinding,
                              text: clip.onScreenText, textColor: clip.textColorChoice.uiColor, showText: showsTextNow,
                              textTop: Binding(get: { clip.textTopValue },
                                               set: { clip.textTop = $0; output = nil; saved = false }),
                              canvas: canvas, extras: previewExtras, onTap: { looper.togglePlay() })
                    .frame(maxHeight: 460)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay {
                        // A big play button whenever it's paused.
                        if !looper.isPlaying {
                            Button { looper.togglePlay() } label: {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 30, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 72, height: 72)
                                    .background(.black.opacity(0.45), in: Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Play")
                        }
                    }

                framingControls

                if !clip.why.isEmpty {
                    Text(clip.why).font(.subheadline).foregroundStyle(.secondary)
                }

                WaveformStrip(analysis: analysis, start: clip.start, end: clip.end, playhead: looper.currentTime) { t in
                    looper.seek(to: min(t, clip.end - 0.1))
                }
                .frame(height: 90)

                HStack(spacing: 10) {
                    Button { looper.togglePlay() } label: {
                        Label(looper.isPlaying ? "Pause" : "Play", systemImage: looper.isPlaying ? "pause.fill" : "play.fill")
                            .labelStyle(.iconOnly)
                            .frame(width: 22)
                    }
                    .accessibilityLabel(looper.isPlaying ? "Pause" : "Play")
                    Button { looper.restart() } label: { Label("Hear the start", systemImage: "backward.end.fill") }
                    Button { looper.previewEnding(end: clip.end) } label: { Label("Hear the ending", systemImage: "forward.end.fill") }
                }
                .buttonStyle(.bordered)
                .font(.subheadline)

                trimRow(label: "Start", value: $clip.start, isStart: true)
                trimRow(label: "End", value: $clip.end, isStart: false)

                if !reEditing && !carouselItem {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Title").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        TextField("Title for your calendar", text: $clip.title)
                            .textFieldStyle(.roundedBorder)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("On-screen text").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        Spacer()
                        TextColorMenu(color: clip.textColorChoice) { c in
                            clip.textColor = c.rawValue; output = nil; saved = false
                        }
                        .equatable()
                    }
                    TextField("Leave empty for no text", text: $clip.onScreenText)
                        .textFieldStyle(.roundedBorder)
                    if carouselItem {
                        HStack(spacing: 4) {
                            Text((clip.textSeconds ?? TextDefaults.seconds) == 0 ? "Shows for" : "Shows for the first")
                            TextSecondsMenu(seconds: clip.textSeconds) { s in
                                clip.textSeconds = s; output = nil; saved = false
                            }
                            .equatable()
                            Text(".")
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    } else if !clip.onScreenText.trimmingCharacters(in: .whitespaces).isEmpty {
                        TextTimingBar(length: clip.length, start: mainTextStart, end: mainTextEnd,
                                      playhead: looper.currentTime - clip.start) { t in looper.seek(to: clip.start + t) }
                    }
                    if !clip.onScreenText.trimmingCharacters(in: .whitespaces).isEmpty || !(clip.moreText ?? []).isEmpty {
                        Text("To move text, hold it in the preview and drag it up or down.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                if !carouselItem {
                    moreTextSection
                    captionsSection
                }

                if showsCover && !carouselItem && clip.carousel.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Cover").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        let url = analysis.url
                        CoverPickerRow(load: { url }, start: clip.start, end: clip.end,
                                       framing: framingBinding.wrappedValue, text: clip.onScreenText,
                                       textColor: clip.textColorChoice.uiColor, textTop: clip.textTopValue,
                                       textSeconds: clip.textDuration, seconds: $clip.coverSeconds)
                    }
                }

                if !reEditing && !carouselItem {
                    postDetails
                }

                if carouselItem {
                    Text(tallItem ? "It posts as a vertical video, exactly like this preview."
                         : "Part of a carousel: it posts at 4:5, exactly like this preview.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if onSaveToPost == nil {
                    CarouselEditor(items: Binding(get: { clip.carousel },
                                                  set: { clip.extras = $0.isEmpty ? nil : $0 }),
                                   clip: $clip, analysis: analysis)
                } else {
                    Text("The caption, hashtags and titles are on the post's page.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                if !carouselItem { exportSection }

                if let message {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding()
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(title ?? clip.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let onSaveLater {
                // Back to Edit Post with the changes; they're made and uploaded when you tap Save there.
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        looper.pause()
                        var snapshot = clip
                        snapshot.framing = framingBinding.wrappedValue
                        onSaveLater(snapshot)
                        dismiss()
                    }
                    .disabled(!lookChanged)
                }
            } else if reEditing, let onSaveToPost {
                // Re-editing a scheduled post's clip: Save, like the Edit Post screen.
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { saveToPost(onSaveToPost) }
                        .disabled(!lookChanged || jobs.isBusy(clip.id))
                }
            }
            if !reEditing && !carouselItem {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        clip.keep.toggle()
                    } label: {
                        Label(clip.keep ? "Starred" : "Star", systemImage: clip.keep ? "star.fill" : "star")
                            .labelStyle(.titleAndIcon)
                    }
                    .tint(Theme.accent)
                    .accessibilityHint("Starred clips go to the top of the list and can be scheduled together.")
                }
            }
        }
        .onAppear {
            looper.load(url: analysis.url, start: clip.start, end: clip.end)
            if originalLook == nil { originalLook = look }
        }
        .onDisappear { looper.pause() }
        .onChange(of: clip.start) { _, _ in rangeChanged() }
        .onChange(of: clip.end) { _, _ in rangeChanged() }
        .onChange(of: clip.onScreenText) { _, _ in output = nil; saved = false }
        .sheet(isPresented: $showSchedule) { ScheduleSheet(clip: $clip, analysis: analysis).withJobBanner() }
    }

    // MARK: More text and captions

    /// The first text's times, as a bar: start (nil = 0.3 s) and end (textSeconds; 0 = to the end of the clip).
    private var mainTextStart: Binding<Double> {
        Binding(get: { clip.textStartValue }, set: { clip.textStart = $0; output = nil; saved = false })
    }
    private var mainTextEnd: Binding<Double> {
        Binding(get: { clip.textDuration },
                set: { e in clip.textSeconds = e >= clip.length - 0.05 ? 0 : e; output = nil; saved = false })
    }

    /// The playhead, in seconds into the clip.
    private var now: Double { looper.currentTime - clip.start }

    /// More text and captions in the preview, each shown while it's on; hold and drag to move.
    private var previewExtras: [PreviewOverlay] {
        guard !carouselItem else { return [] }
        var out: [PreviewOverlay] = []
        for t in clip.moreText ?? [] {
            let s = t.start - clip.start, e = t.end - clip.start
            guard !t.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let timed = TimedText(text: t.text, color: t.colorChoice.uiColor, top: t.topValue, start: s, end: e, caption: false)
            let id = t.id
            out.append(PreviewOverlay(id: id.uuidString, text: timed, visible: timed.alpha(at: now) > 0) { top in
                updateMore(id) { $0.top = top }
            })
        }
        if clip.showsCaptions, let line = (clip.spokenCaptions ?? []).first(where: { $0.start - clip.start <= now && now <= $0.end - clip.start }) {
            let timed = TimedText(text: line.text, color: .white, top: clip.captionsTopValue,
                                  start: line.start - clip.start, end: line.end - clip.start, caption: true)
            out.append(PreviewOverlay(id: "caption", text: timed, visible: true) { top in
                clip.captionsTop = top; output = nil; saved = false
            })
        }
        return out
    }

    private func updateMore(_ id: UUID, _ change: (inout TextOverlay) -> Void) {
        guard var list = clip.moreText, let i = list.firstIndex(where: { $0.id == id }) else { return }
        change(&list[i])
        clip.moreText = list
        output = nil
        saved = false
    }

    /// More on-screen text: each with its own words, color and times. The yellow + adds another.
    @ViewBuilder
    private var moreTextSection: some View {
        ForEach(Array((clip.moreText ?? []).enumerated()), id: \.element.id) { i, t in
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("More text \(i + 1)").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    TextColorMenu(color: t.colorChoice) { c in updateMore(t.id) { $0.color = c.rawValue } }
                        .equatable()
                    Button(role: .destructive) {
                        clip.moreText?.removeAll { $0.id == t.id }
                        if clip.moreText?.isEmpty == true { clip.moreText = nil }
                        output = nil; saved = false
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove this text")
                }
                TextField("Text", text: Binding(get: { t.text }, set: { v in updateMore(t.id) { $0.text = v } }))
                    .textFieldStyle(.roundedBorder)
                TextTimingBar(length: clip.length,
                              start: Binding(get: { t.start - clip.start }, set: { v in updateMore(t.id) { $0.start = clip.start + v } }),
                              end: Binding(get: { t.end - clip.start }, set: { v in updateMore(t.id) { $0.end = clip.start + v } }),
                              playhead: now) { s in looper.seek(to: clip.start + s) }
            }
        }
        Button {
            addMoreText()
        } label: {
            Label("Add more text", systemImage: "plus.circle.fill")
                .font(.subheadline.weight(.semibold))
        }
        .tint(Theme.accent)
        .buttonStyle(.borderless)
    }

    /// A new text at the playhead (or after the first text), on for 3 seconds.
    private func addMoreText() {
        var at = now
        if at < 0.2 || at > clip.length - 0.5 {
            at = clip.onScreenText.trimmingCharacters(in: .whitespaces).isEmpty ? 0.3 : min(clip.textDuration, clip.length - 1)
        }
        let s = max(0, min(at, clip.length - 0.5))
        let e = min(clip.length, s + 3)
        var list = clip.moreText ?? []
        // Stack new ones a little lower so they don't land on top of each other.
        let top = Double(ClipRenderer.textTop + 230) + Double(list.count % 3) * 180
        list.append(TextOverlay(start: clip.start + s, end: clip.start + e, color: clip.textColor, top: top))
        clip.moreText = list
        output = nil
        saved = false
    }

    /// Captions for what's said, written on the phone from the clip's audio.
    @ViewBuilder
    private var captionsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Captions for speaking").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if !(clip.spokenCaptions ?? []).isEmpty {
                    Toggle("Show", isOn: Binding(get: { clip.captionsOn == true },
                                                 set: { clip.captionsOn = $0; output = nil; saved = false }))
                        .labelsHidden()
                        .tint(Theme.accent)
                }
            }
            if captioning {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Listening to the clip…").font(.caption).foregroundStyle(.secondary)
                }
            } else if let lines = clip.spokenCaptions, !lines.isEmpty {
                let inClip = lines.filter { $0.end > clip.start && $0.start < clip.end }
                Text(clip.captionsOn == true
                     ? "\(inClip.count) line\(inClip.count == 1 ? "" : "s") show as the words are said. Hold a caption in the preview to move it."
                     : "Captions are off.")
                    .font(.caption).foregroundStyle(.secondary)
                DisclosureGroup("Edit the words", isExpanded: $showCaptionLines) {
                    ForEach(inClip) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Button(timecode(max(0, line.start - clip.start), tenths: true)) {
                                looper.seek(to: max(clip.start, line.start))
                            }
                            .font(.caption.monospacedDigit())
                            .buttonStyle(.borderless)
                            TextField("Caption", text: Binding(get: { line.text }, set: { v in updateLine(line.id) { $0.text = v } }),
                                      axis: .vertical)
                                .font(.subheadline)
                            Button(role: .destructive) {
                                clip.spokenCaptions?.removeAll { $0.id == line.id }
                                output = nil; saved = false
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
                .font(.subheadline)
                Button("Listen again") { Task { await makeCaptions() } }
                    .font(.caption)
            } else {
                Button {
                    Task { await makeCaptions() }
                } label: {
                    Label("Write captions from the audio", systemImage: "captions.bubble")
                }
                .buttonStyle(.bordered)
                Text("Your phone listens to the clip and writes what's said, timed to the words. Nothing is sent anywhere.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let captionError {
                Text(captionError).font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func updateLine(_ id: UUID, _ change: (inout CaptionLine) -> Void) {
        guard var list = clip.spokenCaptions, let i = list.firstIndex(where: { $0.id == id }) else { return }
        change(&list[i])
        clip.spokenCaptions = list
        output = nil
        saved = false
    }

    private func makeCaptions() async {
        captioning = true
        captionError = nil
        defer { captioning = false }
        do {
            let lines = try await SpeechCaptions.make(url: analysis.url, start: clip.start, end: clip.end)
            // Keep any lines outside this trim from before (they were written for the rest of the video).
            let others = (clip.spokenCaptions ?? []).filter { $0.end <= clip.start || $0.start >= clip.end }
            clip.spokenCaptions = (others + lines).sorted { $0.start < $1.start }
            clip.captionsOn = true
            showCaptionLines = false
            output = nil
            saved = false
        } catch {
            captionError = error.localizedDescription
        }
    }

    /// Editing a clip that's already a post: only the video itself (length, text, framing) changes here.
    private var reEditing: Bool { onSaveToPost != nil || onSaveLater != nil }
    /// The output frame: vertical, or 4:5 for a carousel item.
    private var canvas: CGSize { carouselItem && !tallItem ? Framing.carousel : Framing.canvas }

    /// Caption, hashtags and YouTube title, for a new clip.
    @ViewBuilder
    private var postDetails: some View {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 4) {
                        Image(systemName: "camera.fill").foregroundStyle(Theme.accent)
                        Text("Instagram caption").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        Spacer()
                        Button("Copy caption") { UIPasteboard.general.string = clip.fullCaption; message = "Caption copied." }
                            .font(.footnote)
                    }
                    CaptionEditor(text: $clip.caption, minHeight: 90)
                        .padding(6)
                        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                    if clip.caption.contains("[") {
                        Text("Fill in the [brackets] before posting.").font(.caption).foregroundStyle(.orange)
                    }
                }

                HashtagField(text: $hashtagText)
                    .onAppear { hashtagText = DefaultHashtags.format(clip.hashtags) }
                    .onChange(of: hashtagText) { _, t in clip.hashtags = DefaultHashtags.parse(t) }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 4) {
                        Image(systemName: "play.rectangle.fill").foregroundStyle(.red)
                        Text("YouTube title").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        Spacer()
                        Button("Copy Instagram caption") {
                            let t = DefaultHashtags.youtubeTitle(fromCaption: clip.caption)
                            clip.youtubeTitle = t.isEmpty ? nil : t
                            youtubeTagText = DefaultHashtags.format(clip.hashtags)
                        }
                        .font(.footnote)
                        .tint(.red)
                        .disabled(clip.caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    TextField(clip.title.isEmpty ? "Title for the Short" : clip.title,
                              text: Binding(get: { clip.youtubeTitle ?? "" },
                                            set: { clip.youtubeTitle = $0.isEmpty ? nil : String($0.prefix(100)) }),
                              axis: .vertical)
                        .lineLimit(1...3)
                        .textFieldStyle(.roundedBorder)
                    Text("Leave empty to use the title above. The hashtags below go at the end of it.")
                        .font(.caption).foregroundStyle(.secondary)
                    HashtagField(text: $youtubeTagText, label: "YouTube hashtags")
                        .onAppear { youtubeTagText = DefaultHashtags.format(clip.youtubeHashtags ?? clip.hashtags) }
                        .onChange(of: youtubeTagText) { _, t in
                            let tags = DefaultHashtags.parse(t)
                            clip.youtubeHashtags = tags == clip.hashtags ? nil : tags
                        }
                        .onChange(of: clip.hashtags) { _, tags in
                            // Follow Instagram's hashtags until they're changed here.
                            if clip.youtubeHashtags == nil { youtubeTagText = DefaultHashtags.format(tags) }
                        }
                    Text("Copied from Instagram's hashtags. Change them here to use different ones on YouTube.")
                        .font(.caption).foregroundStyle(.secondary)
                }

    }

    /// The clip's framing, set up automatically the first time.
    private var framingBinding: Binding<Framing> {
        Binding(
            get: { clip.framing ?? Framing.automatic(for: analysis.sourceSize, in: canvas) },
            set: { clip.framing = $0; output = nil; saved = false }
        )
    }

    /// What re-editing can change (length, text, framing), to grey out Save until something changes.
    private struct Look: Equatable {
        var start, end: Double
        var text: String
        var seconds: Double?
        var color: String?
        var top: Double?
        var framing: Framing
        var cover: Double?
        var textStart: Double?
        var more: [TextOverlay]?
        var captions: [CaptionLine]?
        var captionsOn: Bool?
        var captionsTop: Double?
    }
    private var look: Look {
        Look(start: clip.start, end: clip.end, text: clip.onScreenText, seconds: clip.textSeconds,
             color: clip.textColor, top: clip.textTop, framing: framingBinding.wrappedValue, cover: clip.coverSeconds,
             textStart: clip.textStart, more: clip.moreText, captions: clip.spokenCaptions,
             captionsOn: clip.captionsOn, captionsTop: clip.captionsTop)
    }
    private var lookChanged: Bool { originalLook.map { $0 != look } ?? false }

    private var showsTextNow: Bool {
        let t = looper.currentTime - clip.start
        return t >= (carouselItem ? 0.3 : clip.textStartValue) && t <= clip.textDuration
    }

    /// A colored dot as an image, so menus show the real color instead of the app's tint.
    static func swatch(_ color: UIColor) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 18, height: 18)).image { ctx in
            color.setFill()
            UIColor.gray.setStroke()
            let path = UIBezierPath(ovalIn: CGRect(x: 1, y: 1, width: 16, height: 16))
            path.fill()
            path.lineWidth = 1
            path.stroke()
        }.withRenderingMode(.alwaysOriginal)
    }

    private var framingControls: some View {
        let f = framingBinding.wrappedValue
        let source = analysis.sourceSize
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button("Whole picture") { framingBinding.wrappedValue = Framing(zoom: 1) }
                    .buttonStyle(.bordered)
                    .tint(f.zoom <= 1.001 ? Theme.accent : .secondary)
                Button("Fill frame") { framingBinding.wrappedValue = Framing(zoom: Framing.fillZoom(source, in: canvas)).clamped(for: source, in: canvas) }
                    .buttonStyle(.bordered)
                    .tint(abs(f.zoom - Framing.fillZoom(source, in: canvas)) < 0.01 && f.offsetX == 0 && f.offsetY == 0 ? Theme.accent : .secondary)
                Spacer()
                Text(f.zoom <= 1.001 ? "No crop" : String(format: "Zoom %.1f×", f.zoom))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .controlSize(.small)
            Text(f.crops(source, in: canvas)
                 ? "Edges are cut off. Pinch to zoom out or drag to move. The export matches this preview."
                 : "Pinch to zoom, drag to move, tap to pause. The export matches this preview.")
                .font(.caption)
                .foregroundStyle(f.crops(source, in: canvas) ? .orange : .secondary)
        }
    }

    private func rangeChanged() {
        output = nil
        saved = false
        looper.setRange(start: clip.start, end: clip.end)
    }

    @ViewBuilder
    private var exportSection: some View {
        if let when = clip.scheduledFor {
            Label("Scheduled for \(when.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()))",
                  systemImage: "calendar.badge.checkmark")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.accent)
        }
        if onSaveToPost != nil {
            // Saved with the Save button at the top.
            EmptyView()
        } else if !rendering {
            Button {
                looper.pause()
                showSchedule = true
            } label: {
                Label(jobs.isBusy(clip.id) ? "Saving in the background…"
                      : clip.scheduledFor == nil ? "Schedule your post…" : "Schedule again…", systemImage: "calendar.badge.plus")
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .disabled(jobs.isBusy(clip.id))
        }
        if rendering {
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: renderProgress)
                Text("Making the clip…").font(.footnote).foregroundStyle(.secondary)
            }
        } else if let output {
            VStack(spacing: 10) {
                Button {
                    Task {
                        do {
                            try await ClipRenderer.saveToPhotos(output)
                            saved = true
                            message = "Saved to Photos. The caption is ready to paste."
                            UIPasteboard.general.string = clip.fullCaption
                        } catch {
                            message = error.localizedDescription
                        }
                    }
                } label: {
                    Label(saved ? "Saved to Photos" : "Save to Photos", systemImage: saved ? "checkmark" : "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(saved)
                ShareLink(item: output) {
                    Label("Share…", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        } else {
            Button {
                Task { await render() }
            } label: {
                Label("Make clip to save or share", systemImage: "scissors").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
    }

    /// Hands making and uploading the new version to the background job line; the bar at the top shows progress.
    private func saveToPost(_ save: @escaping (URL, ClipSuggestion) async throws -> Void) {
        looper.pause()
        var snapshot = clip
        snapshot.framing = framingBinding.wrappedValue
        let analysis = self.analysis
        let ready = output.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        let memo = JobMemo()
        memo.file = ready
        JobCenter.shared.add(snapshot.title, clipID: snapshot.id, postID: postID, replacesMedia: true) { report in
            if memo.file == nil || !FileManager.default.fileExists(atPath: memo.file!.path) {
                report("Making the new version…", 0)
                memo.file = try await ClipRenderer.render(clip: snapshot, analysis: analysis) { p in
                    report("Making the new version…", p)
                }
            }
            report("Saving to the post…", nil)
            try await save(memo.file!, snapshot)
            return "Saved. The new version replaces the scheduled one."
        }
        savedToPost = true
        message = "Saving in the background. Watch the bar at the top; you can keep using the app."
        dismiss()  // back to the post's page
    }

    private func render() async {
        rendering = true
        renderProgress = 0
        message = nil
        looper.pause()
        defer { rendering = false }
        do {
            output = try await ClipRenderer.render(source: analysis.url, start: clip.start, end: clip.end, text: clip.onScreenText,
                                                   framing: framingBinding.wrappedValue,
                                                   textSeconds: clip.textDuration,
                                                   textColor: clip.textColorChoice.uiColor,
                                                   textTop: clip.textTopValue,
                                                   textStart: clip.textStartValue,
                                                   extras: clip.timedExtras(canvas: canvas)) { p in
                Task { @MainActor in renderProgress = p }
            }
        } catch {
            message = error.localizedDescription
        }
    }

    private func trimRow(label: String, value: Binding<Double>, isStart: Bool) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Text(timecode(value.wrappedValue, tenths: true)).font(.body.monospacedDigit().weight(.semibold))
            }
            .frame(width: 70, alignment: .leading)
            Spacer()
            Button { step(value, to: previousBreath(before: value.wrappedValue), isStart: isStart) } label: {
                Image(systemName: "backward.end")
            }
            .accessibilityLabel("Previous breath")
            Button("−0.5") { step(value, to: value.wrappedValue - 0.5, isStart: isStart) }
            Button("+0.5") { step(value, to: value.wrappedValue + 0.5, isStart: isStart) }
            Button { step(value, to: nextBreath(after: value.wrappedValue), isStart: isStart) } label: {
                Image(systemName: "forward.end")
            }
            .accessibilityLabel("Next breath")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private func step(_ value: Binding<Double>, to t: Double?, isStart: Bool) {
        guard let t else { return }
        if isStart {
            value.wrappedValue = min(max(0, t), clip.end - 5)
        } else {
            value.wrappedValue = max(min(analysis.duration, t), clip.start + 5)
        }
    }

    private func previousBreath(before t: Double) -> Double? { analysis.breaths.last { $0 < t - 0.2 } }
    private func nextBreath(after t: Double) -> Double? { analysis.breaths.first { $0 > t + 0.2 } }
}

/// The loudness around the clip, with the clip highlighted, phrase breaths marked and a moving playhead.
/// Touch or drag on it to move the playhead.
struct WaveformStrip: View {
    let analysis: VideoAnalysis
    let start: Double
    let end: Double
    var playhead: Double? = nil
    var onSeek: ((Double) -> Void)? = nil

    /// The stretch of time the strip shows: the clip plus some context on each side.
    private var window: (lo: Double, hi: Double) {
        let pad = max(8, (end - start) * 0.35)
        return (max(0, start - pad), min(analysis.duration, end + pad))
    }

    var body: some View {
        VStack(spacing: 2) {
            labels
            strip.accessibilityLabel(accessibilityText)
        }
    }

    /// Start and end times over their markers, and the clip's length in the middle.
    private var labels: some View {
        GeometryReader { geo in
            let (lo, hi) = window
            let w = geo.size.width
            let x = { (t: Double) -> CGFloat in hi > lo ? CGFloat((t - lo) / (hi - lo)) * w : 0 }
            ZStack {
                Text(String(format: "%.1f s", end - start))
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.primary)
                    .position(x: w / 2, y: 8)
                Text(timecode(start, tenths: true))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(Theme.accent)
                    .fixedSize()
                    .position(x: min(max(x(start), 24), w - 24), y: 8)
                Text(timecode(end, tenths: true))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(Theme.accent)
                    .fixedSize()
                    .position(x: min(max(x(end), 24), w - 24), y: 8)
            }
        }
        .frame(height: 16)
    }

    private var strip: some View {
        GeometryReader { geo in
            Canvas { ctx, size in
                let (lo, hi) = window
                guard hi > lo, !analysis.waveform.isEmpty else { return }
                let wave = analysis.waveform
                let x = { (t: Double) -> CGFloat in CGFloat((t - lo) / (hi - lo)) * size.width }

                ctx.fill(Path(CGRect(x: x(start), y: 0, width: x(end) - x(start), height: size.height)),
                         with: .color(Theme.accent.opacity(0.18)))

                let bars = Int(size.width / 3)
                for b in 0..<bars {
                    let t = lo + (hi - lo) * Double(b) / Double(bars)
                    let i = min(wave.count - 1, max(0, Int(t / analysis.hop)))
                    let h = CGFloat(wave[i]) * size.height * 0.9 + 2
                    let inside = t >= start && t <= end
                    ctx.fill(Path(CGRect(x: CGFloat(b) * 3, y: (size.height - h) / 2, width: 2, height: h)),
                             with: .color(inside ? Theme.accent : .secondary.opacity(0.5)))
                }
                for br in analysis.breaths where br >= lo && br <= hi {
                    ctx.fill(Path(CGRect(x: x(br) - 0.5, y: size.height - 6, width: 1, height: 6)), with: .color(.primary.opacity(0.6)))
                }
                for edge in [start, end] {
                    ctx.fill(Path(CGRect(x: x(edge) - 1, y: 0, width: 2, height: size.height)), with: .color(Theme.accent))
                }
                if let p = playhead, p >= lo, p <= hi {
                    let px = x(p)
                    ctx.fill(Path(CGRect(x: px - 1, y: 0, width: 2, height: size.height)), with: .color(.primary))
                    ctx.fill(Path(ellipseIn: CGRect(x: px - 5, y: -1, width: 10, height: 10)), with: .color(.primary))
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        guard let onSeek, geo.size.width > 0 else { return }
                        let (lo, hi) = window
                        let f = min(1, max(0, g.location.x / geo.size.width))
                        onSeek(lo + (hi - lo) * Double(f))
                    }
            )
        }
    }

    private var accessibilityText: String {
        "Waveform from \(timecode(start)) to \(timecode(end)). Small ticks mark phrase breaths. Touch to move the playhead."
    }
}

/// The yellow "6 seconds": tap to change how long the text shows. Kept apart from the editor
/// (and only redrawn when the value changes) so its menu stays open while the clip plays.
struct TextSecondsMenu: View, Equatable {
    let seconds: Double?
    let set: (Double?) -> Void

    static func == (a: Self, b: Self) -> Bool { a.seconds == b.seconds }

    var body: some View {
        Menu {
            Picker("How long", selection: Binding(
                get: { seconds ?? TextDefaults.seconds },
                set: { set($0) }
            )) {
                ForEach(TextDefaults.secondsChoices, id: \.self) { s in
                    Text("\(Int(s)) seconds").tag(s)
                }
                Text("The whole clip").tag(0.0)
            }
        } label: {
            Text((seconds ?? TextDefaults.seconds) == 0 ? "the whole clip" : "\(Int(seconds ?? TextDefaults.seconds)) seconds")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.accent)
        }
        .accessibilityLabel("How long the text shows")
    }
}

/// The little color button next to "On-screen text". Like the seconds menu, it stays open while the clip plays.
struct TextColorMenu: View, Equatable {
    let color: TextColorChoice
    let set: (TextColorChoice) -> Void

    static func == (a: Self, b: Self) -> Bool { a.color == b.color }

    var body: some View {
        Menu {
            Picker("Text color", selection: Binding(get: { color }, set: { set($0) })) {
                ForEach(TextColorChoice.allCases) { c in
                    Label {
                        Text(c.name)
                    } icon: {
                        Image(uiImage: ClipEditorView.swatch(c.uiColor))
                    }
                    .tag(c)
                }
            }
        } label: {
            // The word and a brush, in the text's current color (on a faint pill so black still shows).
            HStack(spacing: 4) {
                Image(systemName: "paintbrush.pointed.fill")
                Text("Color")
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Color(color.uiColor))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.gray.opacity(color == .black ? 0.45 : 0.15), in: Capsule())
        }
        .accessibilityLabel("Text color, \(color.name)")
    }
}

/// When a piece of text shows: a bar the length of the clip with its stretch in yellow. Drag either end,
/// or play the clip and tap "Start here" / "End here" to line it up with the music.
struct TextTimingBar: View {
    let length: Double
    @Binding var start: Double
    @Binding var end: Double
    /// Seconds into the clip.
    let playhead: Double
    var onSeek: (Double) -> Void = { _ in }
    @State private var dragging: Int?

    private let minimum = 0.5

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                let w = max(1, geo.size.width - 24)
                let x = { (t: Double) in 12 + CGFloat(min(max(t / max(length, 0.1), 0), 1)) * w }
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.25)).frame(height: 6)
                        .padding(.horizontal, 12)
                    Capsule().fill(Theme.accent)
                        .frame(width: max(4, x(end) - x(start)), height: 6)
                        .offset(x: x(start))
                    // Where the clip is playing.
                    Rectangle().fill(Color.primary.opacity(0.7))
                        .frame(width: 2, height: 18)
                        .offset(x: x(playhead) - 1)
                        .opacity(playhead >= 0 && playhead <= length ? 1 : 0)
                    handle(at: x(start), active: dragging == 0)
                    handle(at: x(end), active: dragging == 1)
                }
                .frame(height: 30)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { g in
                            let t = Double((g.location.x - 12) / w) * length
                            if dragging == nil {
                                dragging = abs(g.startLocation.x - x(start)) <= abs(g.startLocation.x - x(end)) ? 0 : 1
                            }
                            if dragging == 0 {
                                start = min(max(0, t), end - minimum)
                            } else {
                                end = max(min(length, t), start + minimum)
                            }
                        }
                        .onEnded { _ in
                            if let d = dragging { onSeek(d == 0 ? start : max(start, end - 1.5)) }
                            dragging = nil
                        }
                )
            }
            .frame(height: 30)
            HStack(spacing: 8) {
                Text("\(timecode(start, tenths: true)) – \(timecode(end, tenths: true))")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Button("Start here") { start = min(max(0, playhead), end - minimum) }
                Button("End here") { end = max(min(length, playhead), start + minimum) }
            }
            .font(.caption)
            .buttonStyle(.bordered)
            .controlSize(.mini)
        }
    }

    private func handle(at x: CGFloat, active: Bool) -> some View {
        Circle()
            .fill(Color.white)
            .overlay(Circle().stroke(Theme.accent, lineWidth: 3))
            .frame(width: active ? 24 : 20, height: active ? 24 : 20)
            .shadow(radius: 1)
            .offset(x: x - (active ? 12 : 10))
    }
}

import SwiftUI
import UIKit

/// Long work (making a clip, uploading it, putting it on the calendar) that keeps going while you
/// move around the app. One job runs at a time; the rest wait in line. A bar at the top of every
/// tab shows how it's going.
@MainActor
final class JobCenter: ObservableObject {
    static let shared = JobCenter()

    /// Reports a step ("Making the clip…") and its progress (0…1, or nil if unknown). Safe to call from any thread.
    typealias Report = @Sendable (String, Double?) -> Void
    /// The work itself. Returns what to show when it's done ("Scheduled for Tue, Dec 2").
    /// It may run again after a failure, so it should skip steps that already finished.
    typealias Work = @MainActor (_ report: @escaping Report) async throws -> String

    enum State: Equatable { case waiting, running, paused, failed(String), done(String) }

    struct Job: Identifiable, Equatable {
        let id = UUID()
        let title: String
        /// The clip this job is for, so its editor can show it's saving.
        let clipID: UUID?
        /// The scheduled post this job changes. Jobs for the same post count as one in "+N waiting".
        var postID: String? = nil
        /// True if it replaces the post's video (its page shows "Saving the new version…").
        var replacesMedia = false
        /// Steps of one change (new video, then the post's details) share a group.
        var group: String { postID ?? clipID?.uuidString ?? id.uuidString }
        var state: State = .waiting
        var step = "Waiting…"
        var progress: Double?
    }

    @Published private(set) var jobs: [Job] = []
    /// The running job's step and percentage. Kept apart from `jobs` so only the bar redraws as the
    /// percentage ticks; screens that just check "is this saving?" don't redraw (which made scrolling stutter).
    let live = LiveProgress()

    @MainActor
    final class LiveProgress: ObservableObject {
        @Published var step = ""
        @Published var progress: Double?
    }
    private var works: [UUID: Work] = [:]
    private var running = false
    private var inBackground = false
    private var leftDuringRun = false

    private init() {
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                JobCenter.shared.inBackground = true
                if JobCenter.shared.running { JobCenter.shared.leftDuringRun = true }
            }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let center = JobCenter.shared
                center.inBackground = false
                for i in center.jobs.indices where center.jobs[i].state == .paused {
                    center.jobs[i].state = .waiting
                    center.jobs[i].step = "Starting again…"
                }
                center.runNext()
            }
        }
    }

    /// Adds a job to the line and starts it as soon as it's its turn.
    func add(_ title: String, clipID: UUID? = nil, postID: String? = nil, replacesMedia: Bool = false,
             work: @escaping Work) {
        let job = Job(title: title.isEmpty ? "Untitled" : title, clipID: clipID, postID: postID, replacesMedia: replacesMedia)
        jobs.append(job)
        works[job.id] = work
        runNext()
    }

    /// True while a clip has a job waiting or running (so it isn't edited or scheduled twice).
    func isBusy(_ clipID: UUID) -> Bool {
        jobs.contains { $0.clipID == clipID && ($0.state == .waiting || $0.state == .running || $0.state == .paused) }
    }

    /// True while a new video for this post is still being made or uploaded.
    func isReplacingMedia(_ postID: String) -> Bool {
        jobs.contains { $0.postID == postID && $0.replacesMedia && ($0.state == .waiting || $0.state == .running || $0.state == .paused) }
    }

    func retry(_ id: UUID) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[i].state = .waiting
        jobs[i].step = "Trying again…"
        jobs[i].progress = nil
        runNext()
    }

    func dismiss(_ id: UUID) {
        jobs.removeAll { $0.id == id }
        works[id] = nil
    }

    /// The job the bar shows: the running one, else a failure to deal with, else the next in line, else the last finished.
    var current: Job? {
        jobs.first { $0.state == .running }
            ?? jobs.first { if case .failed = $0.state { return true } else { return false } }
            ?? jobs.first { $0.state == .paused || $0.state == .waiting }
            ?? jobs.last
    }

    /// Other changes waiting their turn. Steps of the change on the bar (same post) aren't counted.
    var waitingCount: Int {
        let showing = current?.group
        let groups = Set(jobs.filter { ($0.state == .waiting || $0.state == .paused) && $0.group != showing }.map(\.group))
        return groups.count
    }

    private func runNext() {
        guard !running, !inBackground,
              let i = jobs.firstIndex(where: { $0.state == .waiting }),
              let work = works[jobs[i].id] else { return }
        let id = jobs[i].id
        let title = jobs[i].title
        running = true
        leftDuringRun = false
        jobs[i].state = .running
        jobs[i].step = "Starting…"
        live.step = "Starting…"
        live.progress = nil
        let report: Report = { step, progress in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { JobCenter.shared.update(id, step: step, progress: progress) }
            }
        }
        Task {
            var outcome: Result<String, Error>
            do {
                let message = try await BackgroundWork.run("Clip Studio: \(title)") { try await work(report) }
                outcome = .success(message)
            } catch {
                outcome = .failure(error)
            }
            finish(id, outcome)
        }
    }

    private func update(_ id: UUID, step: String, progress: Double?) {
        guard let i = jobs.firstIndex(where: { $0.id == id }), jobs[i].state == .running else { return }
        // Only redraw the bar for a new step or a whole-percent change.
        let newPercent = progress.map { Int(($0 * 100).rounded()) }
        let oldPercent = live.progress.map { Int(($0 * 100).rounded()) }
        if live.step != step { live.step = step }
        if newPercent != oldPercent || (progress == nil) != (live.progress == nil) { live.progress = progress }
    }

    private func finish(_ id: UUID, _ outcome: Result<String, Error>) {
        running = false
        if let i = jobs.firstIndex(where: { $0.id == id }) {
            jobs[i].progress = nil
            switch outcome {
            case .success(let message):
                jobs[i].state = .done(message)
                works[id] = nil
                // Show "done" for a few seconds, then clear it.
                Task {
                    try? await Task.sleep(for: .seconds(4))
                    if let j = self.jobs.firstIndex(where: { $0.id == id }), case .done = self.jobs[j].state {
                        self.jobs.remove(at: j)
                    }
                }
            case .failure(let error):
                if leftDuringRun || inBackground {
                    // iOS stopped the work when the app went to the background: pick it up again on return.
                    jobs[i].state = inBackground ? .paused : .waiting
                    jobs[i].step = "Paused while Clip Studio was in the background"
                } else {
                    jobs[i].state = .failed(error.localizedDescription)
                    jobs[i].step = error.localizedDescription
                }
            }
        }
        leftDuringRun = false
        runNext()
    }
}

/// After scheduling: show the Calendar tab, in Month view, with this day selected.
@MainActor
final class CalendarLink: ObservableObject {
    static let shared = CalendarLink()
    @Published var showDay: Date?
    func show(_ day: Date) {
        showDay = day
        // Scheduled from the "Make a post" pop-up: close it, back to the calendar.
        IdeaLink.shared.makerScheduled()
    }
}

extension View {
    /// Puts the saving bar above this screen (pushing it down, never covering it).
    /// Used on the tabs and on every sheet, so the bar is never hidden behind a screen.
    func withJobBanner() -> some View { modifier(JobBannerHost()) }
}

/// Slides the bar in and out and moves the screen with it. It waits half a second before
/// appearing, so it doesn't fight a screen that's closing at the same moment.
/// What's going out to Instagram or YouTube right now (from the posts' statuses), for the bar at the top.
@MainActor
final class PostingStatus: ObservableObject {
    static let shared = PostingStatus()
    @Published var lines: [String] = []
}

private struct JobBannerHost: ViewModifier {
    @ObservedObject private var center = JobCenter.shared
    @ObservedObject private var posting = PostingStatus.shared
    @State private var shown = false
    /// The job on the bar; kept after the work finishes so the bar can slide away showing it.
    @State private var lastJob: JobCenter.Job?

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            if shown, let job = center.current ?? lastJob {
                JobBanner(job: job)
                    .transition(.move(edge: .top).combined(with: .opacity))
            } else if !posting.lines.isEmpty {
                // Nothing saving here, but something is going out: say so, on every screen.
                PostingBanner(lines: posting.lines)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            content
        }
        .animation(.easeInOut(duration: 0.35), value: posting.lines.isEmpty)
        .onChange(of: center.current, initial: true) { _, job in
            if let job { lastJob = job }
        }
        .onChange(of: center.current != nil, initial: true) { _, has in
            Task { @MainActor in
                if has {
                    try? await Task.sleep(for: .milliseconds(500))
                    guard center.current != nil else { return }
                }
                guard shown != has else { return }
                withAnimation(.easeInOut(duration: 0.35)) { shown = has }
            }
        }
    }
}

/// The bar at the top while a post is going out to Instagram or YouTube.
struct PostingBanner: View {
    let lines: [String]

    var body: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small).frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text("Posting…").font(.caption.weight(.semibold))
                Text(lines.joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .combine)
    }
}

/// The thin bar pinned to the top of every tab while something is saving.
struct JobBanner: View {
    let job: JobCenter.Job
    @ObservedObject private var center = JobCenter.shared
    @ObservedObject private var live = JobCenter.shared.live

    var body: some View {
        bar(job)
            .animation(.easeInOut(duration: 0.2), value: job.state)
    }

    private func bar(_ job: JobCenter.Job) -> some View {
        let failed: Bool = { if case .failed = job.state { return true } else { return false } }()
        let doneMessage: String? = { if case .done(let m) = job.state { return m } else { return nil } }()
        return VStack(spacing: 6) {
            HStack(spacing: 10) {
                Group {
                    if failed {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    } else if doneMessage != nil {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    } else if job.state == .running {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "pause.circle").foregroundStyle(.secondary)
                    }
                }
                .frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(job.title).font(.caption.weight(.semibold)).lineLimit(1)
                    Text(doneMessage ?? (failed ? "Couldn't finish: \(job.step)" : stepText(job)))
                        .contentTransition(.numericText())
                        .font(.caption2)
                        .foregroundStyle(failed ? .red : .secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 4)
                if center.waitingCount > 0, !failed {
                    Text("+\(center.waitingCount) waiting").font(.caption2).foregroundStyle(.secondary)
                }
                if failed {
                    Button("Try again") { center.retry(job.id) }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.borderless)
                    Button { center.dismiss(job.id) } label: {
                        Image(systemName: "xmark").font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                    .tint(.secondary)
                    .accessibilityLabel("Dismiss")
                }
            }
            if job.state == .running, let p = live.progress {
                ProgressView(value: p).tint(Theme.accent)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(failed ? AnyShapeStyle(Color.red.opacity(0.15)) : AnyShapeStyle(.bar), ignoresSafeAreaEdges: .top)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .combine)
    }

    private func stepText(_ job: JobCenter.Job) -> String {
        guard job.state == .running else { return job.step }
        if let p = live.progress { return "\(live.step) \(Int((p * 100).rounded()))%" }
        return live.step
    }
}

/// Remembers which steps of a job already finished, so "Try again" picks up where it stopped
/// (and never puts the same post on the calendar twice).
final class JobMemo: @unchecked Sendable {
    var file: URL?
    var media: [(key: String, type: String)] = []
    var extras: [(key: String, type: String)]?
    /// A carousel's clip at 4:5 (the tall one goes to YouTube).
    var carouselFile: URL?
    var postID: String?
}

enum PostJobs {
    static func whenText(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
    }

    /// Makes a clip (unless it's already made), uploads it with any carousel items, puts it on the
    /// calendar, then posts it now or moves other posts back if asked.
    static func scheduleClip(_ clip: ClipSuggestion, analysis: VideoAnalysis, posts: PostsStore, at when: Date,
                             autoPost: Bool, youtube: Bool, youtubeTitle: String,
                             now: PostNowTarget? = nil, pushBack: Bool = false, collaborators: [String] = []) -> JobCenter.Work {
        let memo = JobMemo()
        return { report in
            if memo.file == nil || !FileManager.default.fileExists(atPath: memo.file!.path) {
                if let done = clip.renderedURL, FileManager.default.fileExists(atPath: done.path) {
                    memo.file = done
                } else {
                    report("Making the clip…", 0)
                    memo.file = try await ClipRenderer.render(clip: clip, analysis: analysis) { p in
                        report("Making the clip…", p)
                    }
                }
            }
            // A carousel: the clip again at 4:5 for Instagram (the tall version goes to YouTube).
            if !clip.carousel.isEmpty, memo.carouselFile == nil || !FileManager.default.fileExists(atPath: memo.carouselFile!.path) {
                report("Making the clip for the carousel…", 0)
                memo.carouselFile = try await ClipRenderer.renderCarousel(clip: clip, analysis: analysis) { p in
                    report("Making the clip for the carousel…", p)
                }
            }
            if memo.extras == nil {
                memo.extras = clip.carousel.isEmpty ? [] : try await ExtraMedia.upload(clip.carousel) { step, p in
                    report(step, p)
                }
            }
            if memo.postID == nil {
                report("Uploading…", nil)
                memo.postID = try await posts.schedule(file: memo.file!, carouselFile: memo.carouselFile, clip: clip, at: when, autoPost: autoPost,
                                                       youtube: youtube, youtubeTitle: youtubeTitle,
                                                       extraMedia: memo.extras ?? [], sourceAssetID: analysis.sourceAssetID,
                                                       sourceProjectID: analysis.sourceProjectID, collaborators: collaborators)
                // Keep the clip's footage on this phone so it can always be edited again from the original.
                await KeptFootage.keep(postID: memo.postID!, source: analysis.url, sourceOffset: analysis.sourceOffset,
                                       start: clip.start, end: clip.end)
            }
            return try await finish(memo.postID!, posts: posts, when: when, now: now, pushBack: pushBack, report: report)
        }
    }

    /// Posting now, or moving the other posts back, once the post is on the calendar.
    static func finish(_ id: String, posts: PostsStore, when: Date, now: PostNowTarget?, pushBack: Bool,
                       report: JobCenter.Report) async throws -> String {
        switch now {
        case .instagram:
            report("Sending to Instagram…", nil)
            try await posts.postNow(id: id, instagram: true, youtube: false)
            return "Posting to Instagram now"
        case .youtube:
            report("Sending to YouTube…", nil)
            try await posts.postNow(id: id, instagram: false, youtube: true)
            return "Posting to YouTube now"
        case .all:
            report("Posting…", nil)
            try await posts.postNow(id: id, all: true)
            return "Posting now"
        case nil:
            if pushBack {
                report("Moving the other posts back…", nil)
                await posts.pushBackAfterScheduling(true, day: when, newID: id)
            }
            return "Scheduled for \(whenText(when))"
        }
    }
}

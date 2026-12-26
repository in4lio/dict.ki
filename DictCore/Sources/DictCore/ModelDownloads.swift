import Foundation
import HuggingFace

/// Downloads the weights of open models through a background session of the system, so that a download goes on with
/// the screen locked, with the app in the background, and after the system has ended the app (the owner, 19 December
/// 2026: a download stopped when the phone went to sleep). A learner who closes the app in the app switcher stops the
/// download; what the system kept of it then is kept here too (`Pause`), and the next download goes on from there.
///
/// The library downloads the small files of a model itself, in the foreground (`ModelProvider.fetch`); the weights,
/// 97–99% of a model, come here. A finished file goes straight into the library's download folder, as the library
/// itself stores a file: the file under its etag in `blobs/`, a link to it in the snapshot folder of its commit.
/// Loading finds it there.
///
/// Each file has at most one download that owns it (`running`); reports of any other task change nothing of it.
/// A task that reports before the app has listed the session's tasks again (the system ended the app, and its events
/// come at the next launch) becomes the download of its file, unless the file has one or the task has ended before
/// (`finished`). A stop ends a download only once both answers of the system have come, its resume data and the end
/// of the task, so the next download always finds what was kept. Deleting a model first fences it off
/// (`forgottenRepos`: no file of it is put in place, no pause kept), which can be undone; then its downloads are
/// retired at once, so that no later download of it joins one of them.
///
/// A download belongs to a commit of its model's repository (`Job.commit`), and only one of the commit the app loads
/// (`manifests`) is gone on with. A download of another commit, which an earlier build of the app began, is obsolete:
/// it owns no file, is cancelled when the session's tasks are listed, and its end changes nothing, so that it is never
/// taken for the download of the model; what was kept of it to go on from is removed (`isCurrent`).
///
/// A file that is in place is never downloaded over (the review of 26 December 2026). A download of it still under
/// way when the session's tasks are listed is cancelled, one that ends puts nothing over it, and a pause kept of it
/// goes: it counted as bytes of a download still to come. A download that goes on from fewer bytes than its pause
/// had, or begins anew because the system no longer has the pause, is checked against the free space again
/// (`shortOfSpace`): the check before the download counted the whole pause as fetched.
public final class ModelDownloads: NSObject, @unchecked Sendable {
    public static let shared = ModelDownloads(manifests: ModelChoice.manifests)
    /// The background session's name: the system hands the events of the session to the app under it.
    public static let sessionIdentifier = "com.mobiusprompt.dictki.model-weights"

    /// One file of a model.
    public struct Job: Codable, Hashable, Sendable {
        public let repo: String
        public let commit: String
        public let path: String
        public let etag: String
        public let size: Int64

        public init(repo: String, commit: String, path: String, etag: String, size: Int64) {
            self.repo = repo; self.commit = commit; self.path = path; self.etag = etag; self.size = size
        }
    }

    /// What travels with a download (`URLSessionTask.taskDescription`), so that a download that ends after the app was
    /// started anew knows where its file goes, and whether it went on from a pause.
    struct Ticket: Codable {
        let job: Job
        let resumed: Bool
        /// The bytes the pause had that the download went on from: the space check counted them as fetched. Nil for
        /// a download from the start, and in a ticket of a build before 26 December 2026.
        let credited: Int64?

        init(job: Job, resumed: Bool, credited: Int64? = nil) {
            self.job = job; self.resumed = resumed; self.credited = credited
        }
    }

    public struct Failure: LocalizedError {
        public let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// What the system kept of a download that stopped, to go on from it: its resume data and how many bytes it had.
    struct Pause: Codable {
        let job: Job
        let received: Int64
        let data: Data
    }

    /// A stop under way: it ends when both answers of the system have come, the resume data (`callback`) and the end
    /// of the task (`outcome`, with any resume data the error carries). `pause(repo:)` waits for it (`done`).
    private struct Saving {
        var callback: (data: Data?, bytes: Int64)?
        var outcome: Result<Void, Error>?
        var systemData: Data?
        var done: [CheckedContinuation<Void, Never>] = []
    }

    private let lock = NSLock()
    private let configuration: URLSessionConfiguration?
    private let cacheRoot: URL?
    private let pauseFolder: URL
    /// What the snapshot of each open model's commit holds, by repository (`ModelChoice.manifests`): the commit the
    /// app loads, and the files with their sizes. A repository that is not among them has no such commit, and every
    /// download of it counts: the self-checks download from those.
    private let manifests: [String: SnapshotManifest]
    /// The free space for the app's files; nil where the system does not say. The self-check replaces it.
    private let freeSpace: @Sendable () -> Int64?
    /// Whether the session's tasks are listed when it is created (`restore`). Only a self-check that hands over the
    /// list itself, to report downloads before it, says no.
    private let listsTasks: Bool
    private var session: URLSession?
    /// The download that owns each file. Filled from the session's tasks when it is created (`restore`).
    private var running: [Job: URLSessionDownloadTask] = [:]
    private var restored = false
    private var restoredWaiters: [CheckedContinuation<Void, Never>] = []
    /// The callers waiting for each file. A caller's token says whether it still waits, for its cancellation.
    private var waiters: [Job: [Waiter]] = [:]
    private struct Waiter {
        let token: UUID
        let c: CheckedContinuation<Void, Error>
    }
    private var observers: [Job: [UUID: @Sendable (Int64) -> Void]] = [:]
    private var received: [Job: Int64] = [:]
    /// How placing the file of a finished task went, from `didFinishDownloadingTo` to `didCompleteWithError`.
    private var placed: [Int: Result<Void, Error>] = [:]
    private var saving: [Int: Saving] = [:]
    /// Tasks that ended or were retired: none of them becomes the download of a file again.
    private var finished: Set<Int> = []
    /// The bytes the current download of a file went on from, as the system reported them (`didResumeAtOffset`).
    private var resumedAt: [Job: Int64] = [:]
    /// The tasks that were held to the free space again because they had fewer bytes than their pause (`endedForRoom`).
    private var roomChecked: Set<Int> = []
    /// Models being deleted, or deleted: nothing of their downloads is kept or put in place until a new download of
    /// the model begins.
    private var forgottenRepos: Set<String> = []
    /// Why the last download of a model's files failed, for a failure no one waited for (the app was not running).
    private var failures: [String: ModelIssue] = [:]
    /// Told the model of a download no one waits for when it ends or begins anew (`onUnattended`).
    private var unattended: (@Sendable (String) -> Void)?
    private var eventsDone: (() -> Void)?
    /// The session's events ended before the app was handed what to call then: it is called as soon as it comes.
    private var eventsEndedEarly = false

    /// `configuration` replaces the background session, `cacheRoot` the library's download folder and `pauseFolder`
    /// the folder of the pauses; only the self-checks pass them, and `freeSpace` and `listsTasks`.
    init(configuration: URLSessionConfiguration? = nil, cacheRoot: URL? = nil, pauseFolder: URL? = nil,
         manifests: [String: SnapshotManifest] = [:], freeSpace: (@Sendable () -> Int64?)? = nil, listsTasks: Bool = true) {
        self.configuration = configuration
        self.cacheRoot = cacheRoot
        self.pauseFolder = pauseFolder
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("ModelDownloads")
        self.manifests = manifests
        self.freeSpace = freeSpace ?? { ModelProvider.freeSpaceBytes }
        self.listsTasks = listsTasks
        super.init()
    }

    /// A downloader for the self-check: an ordinary session, its own download folder and folder of pauses, and the
    /// lists of the snapshots it holds its repositories to.
    public static func forCheck(cacheRoot: URL, pauseFolder: URL, manifests: [String: SnapshotManifest] = [:]) -> ModelDownloads {
        ModelDownloads(configuration: .ephemeral, cacheRoot: cacheRoot, pauseFolder: pauseFolder, manifests: manifests)
    }

    /// Whether a file belongs to the commit the app loads of its repository, so that its download counts.
    private func isCurrent(_ job: Job) -> Bool { manifests[job.repo].map { $0.commit == job.commit } ?? true }

    /// The file of the list a download is of, when its repository has a list and the download is of its commit.
    private func listed(_ job: Job) -> (manifest: SnapshotManifest, file: SnapshotManifest.File)? {
        guard let manifest = manifests[job.repo], manifest.commit == job.commit, let file = manifest.file(job.path) else { return nil }
        return (manifest, file)
    }

    /// The size the file of a download must have: the size its list gives, or else the one the download was told.
    private func expectedSize(_ job: Job) -> Int64 { listed(job)?.file.size ?? job.size }

    /// What a download of `job` that has `offset` bytes of it lacks in free space; nil when the rest fits, and where
    /// the system does not say how much is free.
    private func shortOfSpace(_ job: Job, from offset: Int64) -> ModelProvider.NotEnoughSpace? {
        let size = expectedSize(job)
        guard size > 0, let free = freeSpace() else { return nil }
        let needed = max(0, size - offset)
        guard needed > free else { return nil }
        return ModelProvider.NotEnoughSpace(neededGB: Double(needed) / 1_000_000_000, freeGB: Double(free) / 1_000_000_000)
    }

    // MARK: The session

    /// `handler` gets the model of each download no one in the app waits for when it ends or begins anew: one the
    /// system went on with while the app was not running, whose reports the system hands over after the app has looked
    /// at the downloads under way (the third and fourth reviews, 19 December 2026). The app then shows it as in one run.
    public func onUnattended(_ handler: @escaping @Sendable (_ repo: String) -> Void) {
        lock.withLock { unattended = handler }
    }

    /// Creates the session if there is none. The app calls it at launch, so that downloads that went on while it was
    /// not running report to it.
    public func connect() { _ = currentSession() }

    /// The system woke the app for events of the session; `done` goes back to the system once they are handled.
    public func handleBackgroundEvents(_ done: @escaping () -> Void) {
        let ended = lock.withLock { () -> Bool in
            if eventsEndedEarly {
                eventsEndedEarly = false
                return true
            }
            eventsDone = done
            return false
        }
        connect()
        if ended { DispatchQueue.main.async { done() } }
    }

    private func currentSession() -> URLSession {
        lock.lock()
        if let session { lock.unlock(); return session }
        let config: URLSessionConfiguration
        if let configuration {
            config = configuration
        } else {
            config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
            // The learner asked for the download: the system must not put it off to a moment it finds better.
            config.isDiscretionary = false
            config.sessionSendsLaunchEvents = true
        }
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "model weights"
        let made = URLSession(configuration: config, delegate: self, delegateQueue: queue)
        session = made
        lock.unlock()
        if listsTasks { made.getAllTasks { tasks in self.restore(tasks) } }
        return made
    }

    /// The downloads the system went on with while the app was not running. One of another commit than the app loads
    /// is retired here, and the pauses of such downloads go: no caller has seen the downloads yet (`untilRestored`), so
    /// none of them is joined or gone on with (the review of 26 December 2026: they were matched by repository alone).
    /// So is a download of a file that is in place by now, as after the folders of models joined: it would fetch
    /// gigabytes again and put its copy over a good file. A pause of a file that is in place, or that a download under
    /// way stands for, goes too: nothing goes on from it, and it counted as bytes still to come.
    private func restore(_ tasks: [URLSessionTask]) {
        var retired: [URLSessionDownloadTask] = []
        let ready: [CheckedContinuation<Void, Never>] = lock.withLock {
            for case let task as URLSessionDownloadTask in tasks where task.state == .running || task.state == .suspended {
                guard let ticket = Self.ticket(of: task), !finished.contains(task.taskIdentifier) else { continue }
                guard isCurrent(ticket.job) else {
                    finished.insert(task.taskIdentifier)
                    retired.append(task)
                    ModelLog.note("weights \(ticket.job.repo): a download of another commit under way, retired")
                    continue
                }
                guard running[ticket.job] == nil else { continue }
                guard !isPlaced(ticket.job) else {
                    finished.insert(task.taskIdentifier)
                    retired.append(task)
                    ModelLog.note("weights \(ticket.job.repo): a download of \(ticket.job.path) under way, which is in place: retired")
                    continue
                }
                running[ticket.job] = task
                received[ticket.job] = max(received[ticket.job] ?? 0, task.countOfBytesReceived)
                ModelLog.note("weights \(ticket.job.repo): found a download under way, \(task.countOfBytesReceived) bytes")
            }
            for pause in pauses() {
                if !isCurrent(pause.job) {
                    removePause(of: pause.job)
                    ModelLog.note("weights \(pause.job.repo): the pause of another commit goes, \(pause.received) bytes")
                } else if running[pause.job] != nil || isPlaced(pause.job) {
                    removePause(of: pause.job)
                    ModelLog.note("weights \(pause.job.repo): a pause of \(pause.job.path), which is in place or downloading, goes")
                }
            }
            restored = true
            defer { restoredWaiters = [] }
            return restoredWaiters
        }
        retired.forEach { $0.cancel() }
        ready.forEach { $0.resume() }
    }

    private func untilRestored() async {
        _ = currentSession()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let ready = lock.withLock { () -> Bool in
                if restored { return true }
                restoredWaiters.append(c)
                return false
            }
            if ready { c.resume() }
        }
    }

    // MARK: Downloading

    /// Downloads one file into the library's download folder and returns once it is there. A download of the same
    /// file under way, also one begun before the app was started anew, is joined; a download that stopped with a
    /// pause goes on from it. `progress` gets the bytes of this file downloaded so far. Cancelling the task that waits
    /// stops the download, and what the system has of it is kept as a pause.
    ///
    /// A download of the whole file begins only when the file fits in the free space (`fresh`); otherwise the call
    /// ends with `NotEnoughSpace`. With `joining`, no download begins at all: the caller came for one that was under
    /// way, and when that one has ended meanwhile without its file the call fails.
    public func download(_ job: Job, joining: Bool = false, progress: @escaping @Sendable (Int64) -> Void) async throws {
        try Self.validate(job)
        guard isCurrent(job) else { throw Failure("not the commit the app loads: \(job.commit)") }
        if isPlaced(job) { return }
        await untilRestored()
        try Task.checkCancellation()
        let observer = UUID()
        lock.withLock { observers[job, default: [:]][observer] = progress }
        defer { lock.withLock { observers[job]?[observer] = nil } }
        if let bytes = lock.withLock({ received[job] }) { progress(bytes) }
        let token = UUID()
        try await withTaskCancellationHandler {
            try await begin(job, token, joining: joining)
        } onCancel: {
            self.stopNow(job, token)
        }
    }

    private func begin(_ job: Job, _ token: UUID, joining: Bool) async throws {
        let session = currentSession()
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            // Under the lock, the reports of the delegate cannot come between finding no download and beginning one,
            // and a cancellation either finds the download begun or comes before it.
            let start: (task: URLSessionDownloadTask, resumed: Int64?)? = lock.withLock {
                if isPlaced(job) { c.resume(); return nil }
                if Task.isCancelled { c.resume(throwing: CancellationError()); return nil }
                if let task = running[job] {
                    // The learner wants the model again.
                    forgottenRepos.remove(job.repo)
                    waiters[job, default: []].append(Waiter(token: token, c: c))
                    if task.state == .suspended { task.resume() }
                    return nil
                }
                guard !joining else { c.resume(throwing: Failure("the download of \(job.path) is no longer under way")); return nil }
                let task: URLSessionDownloadTask
                var resumed: Int64?
                if let pause = pause(of: job) {
                    task = session.downloadTask(withResumeData: pause.data)
                    task.taskDescription = Self.describe(Ticket(job: job, resumed: true, credited: pause.received))
                    task.countOfBytesClientExpectsToReceive = job.size
                    resumed = pause.received
                } else {
                    do { task = try fresh(job, in: session) } catch { c.resume(throwing: error); return nil }
                }
                forgottenRepos.remove(job.repo)
                waiters[job, default: []].append(Waiter(token: token, c: c))
                received[job] = resumed ?? 0
                running[job] = task
                resumedAt[job] = nil
                removePause(of: job)
                return (task, resumed)
            }
            if let start {
                ModelLog.note("weights \(job.repo): download begins (\(job.path), \(job.size) bytes"
                              + (start.resumed.map { ", going on from \($0)" } ?? "") + ")")
                start.task.resume()
            }
        }
    }

    /// Under the lock: a download of the whole of a file, made only when the file fits in the free space. Every
    /// download that begins at zero is made here, whatever led to it: the space check before a download counts what a
    /// pause kept as fetched, and the pause can be gone, or be of no use, by the time the weights begin (the second
    /// review of 26 December 2026: with 4 GB counted and 1.5 GB free, a download of 5 GB began).
    private func fresh(_ job: Job, in session: URLSession) throws -> URLSessionDownloadTask {
        if let short = shortOfSpace(job, from: 0) { throw short }
        let task = session.downloadTask(with: Self.request(for: job))
        task.taskDescription = Self.describe(Ticket(job: job, resumed: false))
        task.countOfBytesClientExpectsToReceive = job.size
        return task
    }

    /// The files of a model downloading now, also those the system went on with while the app was not running. They
    /// are files of the commit the app loads: a download of another commit is never under way here (`isCurrent`).
    public func jobsUnderWay(repo: String) async -> [Job] {
        await untilRestored()
        return lock.withLock { running.keys.filter { $0.repo == repo }.sorted { $0.path < $1.path } }
    }

    /// The bytes of a file downloaded so far, as the delegate last reported them.
    public func receivedBytes(_ job: Job) -> Int64 { lock.withLock { received[job] ?? 0 } }

    /// The bytes the current download of a file went on from, as the system reported them; nil when it began from the
    /// start or has not said yet.
    public func resumeOffset(_ job: Job) -> Int64? { lock.withLock { resumedAt[job] } }

    /// Why the last download of a model's files failed, when no one waited for it: it failed while the app was not
    /// running. Read once. What the system said of it is in the model log; the app words the failure itself.
    public func takeFailure(repo: String) -> ModelIssue? { lock.withLock { failures.removeValue(forKey: repo) } }

    /// The bytes of a model's weights that stopped downloads have and the next download goes on from: the space a
    /// download needs is counted without them. Only bytes that are of use count (the review of 26 December 2026).
    /// What was kept of a download of another commit does not: no download goes on from it. Nor does a pause of a
    /// file that is in place, or that a download under way stands for: the file is counted where it is. Nor one that
    /// a download would not find (`pause(of:)`), or of a file of another size than the list gives. Each file counts
    /// once, with no more than its size, and the least when two pauses name it.
    public func pausedBytes(repo: String) -> Int64 {
        let downloading = lock.withLock { Set(running.keys) }
        var kept: [String: Int64] = [:]
        for pause in pauses() where pause.job.repo == repo && reusable(pause) && !downloading.contains(pause.job) && !isPlaced(pause.job) {
            let size = expectedSize(pause.job)
            let bytes = max(0, size > 0 ? min(pause.received, size) : pause.received)
            kept[pause.job.path] = min(kept[pause.job.path] ?? bytes, bytes)
        }
        return kept.values.reduce(0, +)
    }

    /// Whether a download of the file would go on from the pause: it is of the commit the app loads, it lies where a
    /// download looks for it (`pause(of:)`), and its file is one of the list, with the list's size.
    private func reusable(_ pause: Pause) -> Bool {
        guard isCurrent(pause.job), self.pause(of: pause.job) != nil else { return false }
        guard let manifest = manifests[pause.job.repo] else { return true }
        return manifest.file(pause.job.path)?.size == pause.job.size
    }

    /// Whether anything of the model weights is downloading or paused: then the leftovers of the temporary folder stay,
    /// in case the system keeps a part there. What an obsolete download left there is a leftover, and goes; so does
    /// what a pause of a file that is in place by now kept.
    public func hasWork() async -> Bool {
        await untilRestored()
        return !lock.withLock({ running.isEmpty }) || pauses().contains { isCurrent($0.job) && !isPlaced($0.job) }
    }

    /// Stops the downloads of a model's files and keeps what the system has of them as pauses, to go on from them.
    /// Returns once the downloads have ended and the pauses are saved: a download begun next starts from them.
    public func pause(repo: String) async {
        await untilRestored()
        let tasks = lock.withLock { running.filter { $0.key.repo == repo } }
        for (job, task) in tasks {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                switch lock.withLock({ recordStop(task, job, then: c) }) {
                case .notOwner: c.resume()
                case .joined: break
                case .begun: cancelKeeping(task, job)
                }
            }
        }
    }

    /// `pause` for one file, without waiting: the caller `token` was cancelled. Only while that caller still waits
    /// for the download: one let go already (its download ended, stopped or was retired) must not stop a newer
    /// download of the file (the third review, 19 December 2026).
    private func stopNow(_ job: Job, _ token: UUID) {
        let task: URLSessionDownloadTask? = lock.withLock {
            guard waiters[job]?.contains(where: { $0.token == token }) == true, let task = running[job],
                  recordStop(task, job, then: nil) == .begun else { return nil }
            return task
        }
        if let task { cancelKeeping(task, job) }
    }

    private enum StopStep { case notOwner, joined, begun }

    /// Under the lock: records the stop of `task`, the file's download, or joins the stop of it under way. `then` is
    /// resumed once the stop has ended, unless the result is `.notOwner`: then the task is no longer the file's
    /// download, nothing was done, and the caller resumes `then` itself. On `.begun` the caller cancels the task, outside
    /// the lock (`cancelKeeping`).
    private func recordStop(_ task: URLSessionDownloadTask, _ job: Job, then: CheckedContinuation<Void, Never>?) -> StopStep {
        let id = task.taskIdentifier
        guard running[job]?.taskIdentifier == id else { return .notOwner }
        if saving[id] != nil {
            if let then { saving[id]?.done.append(then) }
            return .joined
        }
        saving[id] = Saving(done: then.map { [$0] } ?? [])
        return .begun
    }

    /// Cancels a download, keeping what the system has of it.
    private func cancelKeeping(_ task: URLSessionDownloadTask, _ job: Job) {
        let id = task.taskIdentifier
        let bytes = task.countOfBytesReceived
        task.cancel(byProducingResumeData: { data in self.stopAnswered(id, job, bytes: bytes, data: data) })
    }

    /// The system gave what it kept of a stopped download (nil: nothing).
    private func stopAnswered(_ id: Int, _ job: Job, bytes: Int64, data: Data?) {
        let ended: Ended? = lock.withLock {
            guard saving[id] != nil else { return nil }
            saving[id]?.callback = (data, bytes)
            return saving[id]?.outcome == nil ? nil : endStop(id, job)
        }
        ended?.finish(job)
    }

    /// What ending a stop leaves to do outside the lock.
    private struct Ended {
        let outcome: Result<Void, Error>
        let waiting: [CheckedContinuation<Void, Error>]
        let done: [CheckedContinuation<Void, Never>]
        let kept: Int64?

        func finish(_ job: Job) {
            ModelLog.note("weights \(job.repo): stopped, " + (kept.map { "kept \($0) bytes to go on from" } ?? "nothing kept"))
            waiting.forEach { $0.resume(with: outcome) }
            done.forEach { $0.resume() }
        }
    }

    /// Under the lock, once both answers of a stop have come: the resume data is saved unless the model is being
    /// deleted or another download owns the file, and the download ends.
    private func endStop(_ id: Int, _ job: Job) -> Ended? {
        guard let record = saving.removeValue(forKey: id), let outcome = record.outcome else { return nil }
        let data = record.callback?.data ?? record.systemData
        let bytes = record.callback?.bytes ?? 0
        var kept: Int64?
        if let data, running[job]?.taskIdentifier == id, !forgottenRepos.contains(job.repo) {
            savePause(job, received: bytes, data: data)
            kept = bytes
        }
        return Ended(outcome: outcome, waiting: settle(id, job, outcome), done: record.done, kept: kept)
    }

    /// The end of the download `id` of a file, under the lock: if it still owns the file, the file has no download
    /// any more, and the waiters are returned to be resumed outside the lock.
    private func settle(_ id: Int, _ job: Job, _ outcome: Result<Void, Error>) -> [CheckedContinuation<Void, Error>] {
        finished.insert(id)
        guard running[job]?.taskIdentifier == id else { return [] }
        running[job] = nil
        received[job] = nil
        resumedAt[job] = nil
        // The file is in place: nothing is left to go on from.
        if case .success = outcome { removePause(of: job) }
        let waiting = (waiters.removeValue(forKey: job) ?? []).map(\.c)
        if case .failure(let e) = outcome, waiting.isEmpty, !Self.isCancel(e) { failures[job.repo] = ModelIssue(e) }
        return waiting
    }

    /// Fences a model off before its deletion: no file of it is put in place and no pause of it is kept from now on.
    /// Returns once a file being put in place meanwhile has been, so that the files deleted next do not come back.
    /// `unfence` undoes it when the deletion is called off; `forgetNow` goes on with it.
    public func fence(repo: String) async {
        await untilRestored()
        lock.withLock { _ = forgottenRepos.insert(repo) }
        // The delegate's reports come one after another on its queue: once this one has run, a file being put in place
        // has been, and every later report finds the model fenced off.
        if let queue = lock.withLock({ session?.delegateQueue }) {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in queue.addOperation { c.resume() } }
        }
    }

    /// The deletion of a fenced model was called off: its downloads go on as before.
    public func unfence(repo: String) { lock.withLock { _ = forgottenRepos.remove(repo) } }

    /// Retires the downloads of a fenced model and forgets its pauses, at once: a download of it begun next starts
    /// anew and joins none of them. Their waiters end with a cancellation.
    public func forgetNow(repo: String) {
        let (tasks, waiting, done): ([URLSessionDownloadTask], [CheckedContinuation<Void, Error>], [CheckedContinuation<Void, Never>]) = lock.withLock {
            _ = forgottenRepos.insert(repo)
            _ = failures.removeValue(forKey: repo)
            var tasks: [URLSessionDownloadTask] = []
            var waiting: [CheckedContinuation<Void, Error>] = []
            var done: [CheckedContinuation<Void, Never>] = []
            for (job, task) in running where job.repo == repo {
                let id = task.taskIdentifier
                tasks.append(task)
                finished.insert(id)
                running[job] = nil
                waiting += (waiters.removeValue(forKey: job) ?? []).map(\.c)
                done += saving.removeValue(forKey: id)?.done ?? []
            }
            received = received.filter { $0.key.repo != repo }
            resumedAt = resumedAt.filter { $0.key.repo != repo }
            return (tasks, waiting, done)
        }
        tasks.forEach { $0.cancel() }
        for pause in pauses() where pause.job.repo == repo { removePause(of: pause.job) }
        waiting.forEach { $0.resume(throwing: CancellationError()) }
        done.forEach { $0.resume() }
    }

    /// `fence` and `forgetNow` together: the model is being deleted.
    public func forget(repo: String) async {
        await fence(repo: repo)
        forgetNow(repo: repo)
    }

    // MARK: The library's download folder

    private var cache: HuggingFace.HubCache { cacheRoot.map { HuggingFace.HubCache(cacheDirectory: $0) } ?? HuggingFace.HubCache.default }

    /// Whether the file is in its snapshot folder: what its name leads to there is a file of its size. For a file of
    /// an open model's commit the list of its snapshot says so (`SnapshotManifest.holds`), as it does for readiness;
    /// for any other, the size the download was told.
    public func isPlaced(_ job: Job) -> Bool {
        guard let repo = HuggingFace.Repo.ID(rawValue: job.repo), let folder = try? cache.snapshotPath(repo: repo, kind: .model, commitHash: job.commit)
        else { return false }
        if let listed = listed(job) { return listed.manifest.holds(listed.file, in: folder) }
        let values = try? folder.appendingPathComponent(job.path).resolvingSymlinksInPath()
            .resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true, let size = values?.fileSize else { return false }
        return job.size <= 0 || Int64(size) == job.size
    }

    /// Moves a downloaded file into the library's download folder: under its etag in `blobs/`, and a link to it in the
    /// snapshot folder of its commit, as the library itself stores a file (`HubCache.storeFile`, which copies it: a
    /// copy of several gigabytes would need the room twice). The link comes first and the file last, so that an app
    /// ended in between leaves a model that is plainly not complete, never weights the snapshot folder lacks.
    public func place(_ file: URL, _ job: Job) throws {
        try Self.validate(job)
        guard let repo = HuggingFace.Repo.ID(rawValue: job.repo) else { throw Failure("not a model name: \(job.repo)") }
        let fm = FileManager.default
        let blob = try cache.blobPath(repo: repo, kind: .model, etag: job.etag)
        let folder = try cache.snapshotPath(repo: repo, kind: .model, commitHash: job.commit)
        let link = folder.appendingPathComponent(job.path)
        try fm.createDirectory(at: blob.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = "../../blobs/" + blob.lastPathComponent
        if (try? fm.destinationOfSymbolicLink(atPath: link.path)) != target {
            if (try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil || fm.fileExists(atPath: link.path) {
                try fm.removeItem(at: link)
            }
            try fm.createSymbolicLink(atPath: link.path, withDestinationPath: target)
        }
        if fm.fileExists(atPath: blob.path) { try fm.removeItem(at: blob) }
        try fm.moveItem(at: file, to: blob)
    }

    /// A file name of one part, a commit hash and an etag that cannot lead out of the download folder.
    public static func validate(_ job: Job) throws {
        let path = job.path
        guard !path.isEmpty, !path.contains("/"), !path.contains("\\"), path != ".", path != "..", !path.hasPrefix(".")
        else { throw Failure("unsafe file name: \(path)") }
        guard job.commit.count == 40, job.commit.allSatisfy(\.isHexDigit) else { throw Failure("not a commit: \(job.commit)") }
        guard !job.etag.isEmpty, job.etag.allSatisfy({ $0.isHexDigit }) else { throw Failure("not an etag: \(job.etag)") }
    }

    static func request(for job: Job) -> URLRequest {
        let url = HuggingFace.HubClient.default.host.appending(path: job.repo).appending(path: "resolve")
            .appending(path: job.commit).appending(path: job.path)
        return URLRequest(url: url)
    }

    static func describe(_ ticket: Ticket) -> String {
        guard let data = try? JSONEncoder().encode(ticket) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func ticket(of task: URLSessionTask) -> Ticket? {
        guard let text = task.taskDescription, let data = text.data(using: .utf8) else { return nil }
        if let ticket = try? JSONDecoder().decode(Ticket.self, from: data) { return ticket }
        // The first form of the description: the file alone.
        return (try? JSONDecoder().decode(Job.self, from: data)).map { Ticket(job: $0, resumed: false) }
    }

    // MARK: Pauses

    private func pauseFile(_ job: Job) -> URL { pauseFolder.appendingPathComponent(job.etag + ".pause") }

    private func pause(of job: Job) -> Pause? {
        guard let data = try? Data(contentsOf: pauseFile(job)), let pause = try? PropertyListDecoder().decode(Pause.self, from: data),
              pause.job == job else { return nil }
        return pause
    }

    private func pauses() -> [Pause] {
        let files = (try? FileManager.default.contentsOfDirectory(at: pauseFolder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "pause" }.compactMap {
            (try? Data(contentsOf: $0)).flatMap { try? PropertyListDecoder().decode(Pause.self, from: $0) }
        }
    }

    private func savePause(_ job: Job, received: Int64, data: Data) {
        try? FileManager.default.createDirectory(at: pauseFolder, withIntermediateDirectories: true)
        if let encoded = try? PropertyListEncoder().encode(Pause(job: job, received: received, data: data)) {
            try? encoded.write(to: pauseFile(job), options: .atomic)
        }
    }

    private func removePause(of job: Job) { try? FileManager.default.removeItem(at: pauseFile(job)) }
}

extension ModelDownloads: URLSessionDownloadDelegate {
    /// Under the lock: whether `task` is the download of its file. A task that reports before `restore` has listed it
    /// becomes the download of its file when the file has none, the model is not fenced off, the task has not ended
    /// before and the file is of the commit the app loads: a download of another commit owns nothing, so its file is
    /// not put in place and its end is no one's (`isCurrent`).
    private func owns(_ task: URLSessionTask, _ ticket: Ticket) -> Bool {
        let id = task.taskIdentifier
        if let owner = running[ticket.job] { return owner.taskIdentifier == id }
        guard !finished.contains(id), !forgottenRepos.contains(ticket.job.repo), let download = task as? URLSessionDownloadTask
        else { return false }
        guard isCurrent(ticket.job) else { return false }
        // A file that is in place needs no download: this one is retired, as `restore` would have retired it.
        guard !isPlaced(ticket.job) else {
            finished.insert(id)
            download.cancel()
            ModelLog.note("weights \(ticket.job.repo): a download of \(ticket.job.path) reported, which is in place: retired")
            return false
        }
        running[ticket.job] = download
        ModelLog.note("weights \(ticket.job.repo): a download reported before it was listed, taken up")
        return true
    }

    /// The observers of a file, when `task` is its download: the reports of another task change nothing.
    private func observing(_ task: URLSessionTask, bytes: Int64, resumed: Bool = false) -> [@Sendable (Int64) -> Void] {
        guard let ticket = Self.ticket(of: task) else { return [] }
        return lock.withLock {
            guard owns(task, ticket) else { return [] }
            received[ticket.job] = bytes
            if resumed { resumedAt[ticket.job] = bytes }
            return Array((observers[ticket.job] ?? [:]).values)
        }
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                           totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if endedForRoom(downloadTask, at: totalBytesWritten, resumed: false) { return }
        observing(downloadTask, bytes: totalBytesWritten).forEach { $0(totalBytesWritten) }
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didResumeAtOffset fileOffset: Int64,
                           expectedTotalBytes: Int64) {
        if endedForRoom(downloadTask, at: fileOffset, resumed: true) { return }
        observing(downloadTask, bytes: fileOffset, resumed: true).forEach { $0(fileOffset) }
    }

    /// A download that goes on from a pause begins at the bytes the pause had, or at fewer: the system may have lost
    /// part of what it kept, or all of it when the phone ran short of space. The space check before the download
    /// counted the whole pause as fetched, so a download that has fewer bytes is held to the free space again, and
    /// ends with the same refusal when the rest does not fit (the review of 26 December 2026: with a pause of 4 GB and
    /// 1.5 GB free, a download of 5 GB began). Whether it was ended.
    ///
    /// The system says where a download goes on (`resumed`), and that is asked whenever it shows a loss. One whose
    /// pause the system does not take may begin at zero without saying so: then the bytes written tell, once, and
    /// only while nothing was asked before. A report that shows no loss asks nothing and uses nothing up. What the
    /// download has by now counts, not only what the report says: a report can come late. `counted` stands for the
    /// bytes the system says the task has received; only the self-check passes it, since a task that never ran has
    /// none.
    private func endedForRoom(_ task: URLSessionDownloadTask, at bytes: Int64, resumed: Bool, counted: Int64? = nil) -> Bool {
        guard let ticket = Self.ticket(of: task), let credited = ticket.credited, bytes < credited else { return false }
        let first = lock.withLock { roomChecked.insert(task.taskIdentifier).inserted }
        guard resumed || first, let short = shortOfSpace(ticket.job, from: max(bytes, counted ?? task.countOfBytesReceived)),
              refuse(task, ticket, short) else { return false }
        ModelLog.note("weights \(ticket.job.repo): went on with \(bytes) bytes, not the \(credited) kept, and the rest does not fit: ended")
        return true
    }

    /// Ends the download of a file for want of room, when `task` is that download and no stop of it is under way;
    /// whether it did. The task is cancelled without keeping what it has: the room is short. The callers waiting for
    /// the file get the refusal, and a download no one waits for leaves it as its failure.
    private func refuse(_ task: URLSessionDownloadTask, _ ticket: Ticket, _ short: ModelProvider.NotEnoughSpace) -> Bool {
        let id = task.taskIdentifier
        let ended: (waiting: [CheckedContinuation<Void, Error>], tell: (@Sendable (String) -> Void)?)? = lock.withLock {
            guard saving[id] == nil, owns(task, ticket) else { return nil }
            let waiting = settle(id, ticket.job, .failure(short))
            return (waiting, waiting.isEmpty ? unattended : nil)
        }
        guard let ended else { return false }
        task.cancel()
        ended.waiting.forEach { $0.resume(throwing: short) }
        ended.tell?(ticket.job.repo)
        return true
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let ticket = Self.ticket(of: downloadTask) else { return }
        let job = ticket.job
        // The file is gone once this returns: it is checked and moved here.
        let result: Result<Void, Error>
        do {
            let (owner, fenced) = lock.withLock { (owns(downloadTask, ticket), forgottenRepos.contains(job.repo)) }
            if fenced { throw Failure("the model is being deleted") }
            if !owner { throw Failure("another download has the file") }
            if isPlaced(job) {
                // A good file is never put over: it may be one the folders of models brought, or real files copied
                // to the phone. What was downloaded goes with the temporary file.
                ModelLog.note("weights \(job.repo): \(job.path) was in place already, it stays")
            } else {
                if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    throw Failure("the server answered \(http.statusCode)")
                }
                let size = Int64((try? location.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1)
                let expected = expectedSize(job)
                if expected > 0, size != expected { throw Failure("the file has \(size) bytes instead of \(expected)") }
                try place(location, job)
            }
            result = .success(())
        } catch {
            result = .failure(error)
        }
        lock.withLock { placed[downloadTask.taskIdentifier] = result }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let ticket = Self.ticket(of: task) else { return }
        let job = ticket.job
        let id = task.taskIdentifier
        let systemData = error.flatMap { ($0 as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data }
        enum Next {
            case ignored, held, stopped(Ended), retry(URLSessionDownloadTask, tell: (@Sendable (String) -> Void)?)
            case settled([CheckedContinuation<Void, Error>], Result<Void, Error>, kept: Bool, tell: (@Sendable (String) -> Void)?)
        }
        let next: Next = lock.withLock {
            let placedResult = placed.removeValue(forKey: id)
            let outcome: Result<Void, Error> = error.map { .failure($0) } ?? placedResult ?? .failure(Failure("no file came"))
            // A stop of ours ends once its resume data has come too (`stopAnswered`).
            if saving[id] != nil {
                saving[id]?.outcome = outcome
                saving[id]?.systemData = systemData
                if saving[id]?.callback == nil { return .held }
                return endStop(id, job).map { .stopped($0) } ?? .held
            }
            // A retired task, or one that never owned the file: its end changes nothing.
            guard owns(task, ticket) else {
                finished.insert(id)
                return .ignored
            }
            let fenced = forgottenRepos.contains(job.repo)
            // The system stopped it (no network for long, the app closed in the app switcher): what it kept is saved.
            var kept = false
            if let systemData, !fenced {
                savePause(job, received: task.countOfBytesReceived, data: systemData)
                kept = true
            }
            // A pause the system no longer has: the download begins anew once, for the same waiters. The ticket says
            // whether the task went on from a pause, also for one taken up just now (the third review).
            if case .failure(let e) = outcome, ticket.resumed, !kept, !fenced, !Self.isCancel(e) {
                // Beginning anew fetches the whole file, and the space check counted the pause as fetched: refused
                // as before a download when the file does not fit (`fresh`).
                let fresh: URLSessionDownloadTask
                do {
                    fresh = try self.fresh(job, in: session)
                } catch {
                    let waiting = settle(id, job, .failure(error))
                    return .settled(waiting, .failure(error), kept: false, tell: waiting.isEmpty ? unattended : nil)
                }
                finished.insert(id)
                running[job] = fresh
                received[job] = 0
                resumedAt[job] = nil
                // No one waits for it: the app shows it, with its Stop button.
                return .retry(fresh, tell: (waiters[job] ?? []).isEmpty ? unattended : nil)
            }
            let waiting = settle(id, job, outcome)
            return .settled(waiting, outcome, kept: kept, tell: waiting.isEmpty ? unattended : nil)
        }
        switch next {
        case .ignored, .held:
            return
        case .stopped(let ended):
            ended.finish(job)
        case .retry(let fresh, let tell):
            ModelLog.note("weights \(job.repo): the pause did not go on (\(ModelLog.clean(error?.localizedDescription ?? "?"))), beginning anew")
            fresh.resume()
            tell?(job.repo)
        case .settled(let waiting, let outcome, let kept, let tell):
            switch outcome {
            case .success: ModelLog.note("weights \(job.repo): \(job.path) is in place")
            case .failure(let e): ModelLog.note("weights \(job.repo): ended, \(ModelLog.clean(e.localizedDescription)), kept: \(kept)")
            }
            waiting.forEach { $0.resume(with: outcome) }
            tell?(job.repo)
        }
    }

    public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let done = lock.withLock { () -> (() -> Void)? in
            defer { eventsDone = nil }
            if eventsDone == nil { eventsEndedEarly = true }
            return eventsDone
        }
        ModelLog.note("weights: the system's events are handled")
        DispatchQueue.main.async { done?() }
    }

    private static func isCancel(_ error: Error) -> Bool {
        (error as NSError).domain == NSURLErrorDomain && (error as NSError).code == NSURLErrorCancelled
    }
}

/// A short record of what the model operations did, in `Library/Caches/model-log.txt`, for finding faults on a phone:
/// the system log of a phone can be read only with administrator rights. Technical lines only: models, sizes, steps,
/// errors without their folders. The file keeps about its last 200 KB.
public enum ModelLog {
    private static let lock = NSLock()
    /// On the phone only: the self-checks and the experiments of the Mac keep no record.
    #if os(iOS)
    nonisolated(unsafe) public static var enabled = true
    #else
    nonisolated(unsafe) public static var enabled = false
    #endif
    public static var file: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("model-log.txt")
    }

    public static func note(_ line: String) {
        guard enabled else { return }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let text = formatter.string(from: Date()) + " " + clean(line) + "\n"
        lock.withLock {
            let fm = FileManager.default
            if !fm.fileExists(atPath: file.path) { fm.createFile(atPath: file.path, contents: nil) }
            guard let handle = try? FileHandle(forUpdating: file) else { return }
            defer { try? handle.close() }
            let end = (try? handle.seekToEnd()) ?? 0
            if end > 400_000 {
                // Keeps the newer half.
                try? handle.seek(toOffset: end - 200_000)
                let tail = (try? handle.readToEnd()) ?? Data()
                try? handle.truncate(atOffset: 0)
                try? handle.seek(toOffset: 0)
                try? handle.write(contentsOf: tail)
            }
            try? handle.write(contentsOf: Data(text.utf8))
        }
    }

    /// An error as the record keeps it: a web address without its query, a path of the phone by its last part only.
    /// Neither says more than which file it was.
    public static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: #"(https?://[^\s?"']+)\?[^\s"']*"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"(?<![\w:/])(?:file://)?/(?:[^\s/"'()]+/)+([^\s/"'()]*)"#, with: "…/$1", options: .regularExpression)
    }
}

extension ModelDownloads {
    // MARK: Self-checks, for `dicteval --check-model-delete`

    /// The requests of a self-check's session stay unanswered: a download begun there asks nothing of the network, and
    /// ends only when the check ends it.
    private final class Unanswered: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {}
        override func stopLoading() {}
    }

    /// The models of the downloads a self-check was told of (`onUnattended`).
    private final class Told: @unchecked Sendable {
        private let lock = NSLock()
        private var repos: [String] = []
        var all: [String] { lock.withLock { repos } }
        func add(_ repo: String) { lock.withLock { repos.append(repo) } }
    }

    /// The free space a self-check says the phone has.
    private final class Room: @unchecked Sendable {
        private let lock = NSLock()
        private var bytes: Int64?
        var free: Int64? {
            get { lock.withLock { bytes } }
            set { lock.withLock { bytes = newValue } }
        }
    }

    /// A downloader in a made-up download folder under `folder`, which lists no tasks by itself: the check hands them
    /// over (`restore`), and can report downloads before that as the system does after it has ended the app.
    private static func selfCheck(_ folder: URL, manifests: [String: SnapshotManifest], room: Room? = nil) -> ModelDownloads {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Unanswered.self]
        return ModelDownloads(configuration: configuration, cacheRoot: folder.appendingPathComponent("hub"),
                              pauseFolder: folder.appendingPathComponent("pauses"), manifests: manifests,
                              freeSpace: room.map { room in { @Sendable in room.free } }, listsTasks: false)
    }

    /// A download as an earlier run would have left it with the system: made, and never started here. Its address
    /// leads nowhere, should a caller that joins the download start it.
    private func made(_ job: Job, resumedWith credited: Int64? = nil) -> URLSessionDownloadTask {
        let task = currentSession().downloadTask(with: URLRequest(url: URL(string: "https://unanswered.invalid/")!))
        task.taskDescription = Self.describe(Ticket(job: job, resumed: credited != nil, credited: credited))
        return task
    }

    /// The system reports that the download `task` ended with `file`.
    private func report(_ task: URLSessionDownloadTask, endedWith file: URL) {
        let session = currentSession()
        urlSession(session, downloadTask: task, didFinishDownloadingTo: file)
        urlSession(session, task: task, didCompleteWithError: nil)
    }

    /// A file of `bytes` bytes, each `fill`, as a download hands it over.
    private static func arrived(_ name: String, in folder: URL, bytes: Int = 2_000, fill: UInt8 = 0x41) -> URL {
        let url = folder.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? Data(repeating: fill, count: bytes).write(to: url)
        return url
    }

    private static func cancelled(_ task: URLSessionTask) -> Bool { task.state == .canceling || task.state == .completed }

    /// For the self-check of the folders of models: hands `file` over as the system hands over the end of a download
    /// of `job` that it went on with while the app was not running, and says whether the file is in place then.
    public func deliver(_ file: URL, for job: Job) async -> Bool {
        await untilRestored()
        let task = made(job)
        report(task, endedWith: file)
        task.cancel()
        return isPlaced(job)
    }

    /// A check of what becomes of downloads of another commit than the app loads: in a made-up download folder under
    /// `folder`, with downloads that are made and never started, so it needs no network. Each line says a rule and
    /// whether it holds.
    public static func commitCheck(folder: URL) async -> [(ok: Bool, what: String)] {
        var results: [(ok: Bool, what: String)] = []
        func expect(_ ok: Bool, _ what: String) { results.append((ok, what)) }
        let fm = FileManager.default
        let pinned = String(repeating: "c1", count: 20)
        let other = String(repeating: "d2", count: 20)
        let manifests = ["test/pinned": SnapshotManifest(repo: "test/pinned", commit: pinned, files: [.init("model.safetensors", 2_000)])]
        func job(_ repo: String, _ commit: String, etag: String) -> Job {
            Job(repo: repo, commit: commit, path: "model.safetensors", etag: String(repeating: etag, count: 32), size: 2_000)
        }
        let current = job("test/pinned", pinned, etag: "0a")
        let obsolete = job("test/pinned", other, etag: "0b")
        let unpinned = job("test/unpinned", other, etag: "0c")

        // What stopped downloads kept, as an earlier run would have left it, with no download under way.
        let idle = selfCheck(folder.appendingPathComponent("idle"), manifests: manifests)
        idle.savePause(current, received: 500, data: Data([1]))
        idle.savePause(obsolete, received: 700, data: Data([1]))
        idle.savePause(unpinned, received: 300, data: Data([1]))
        expect(idle.pausedBytes(repo: "test/pinned") == 500, "what a stopped download of another commit kept is nothing to go on from")
        expect(idle.pausedBytes(repo: "test/unpinned") == 300, "a repository the app pins to no commit keeps what any download of it left")
        idle.restore([])
        expect(!fm.fileExists(atPath: idle.pauseFile(obsolete).path) && fm.fileExists(atPath: idle.pauseFile(current).path)
               && idle.pausedBytes(repo: "test/pinned") == 500, "what the obsolete download kept is removed, and the pause of the pinned commit stays")
        // The leftovers of the temporary folder stay while a download may still need its part there (`hasWork`).
        let stale = selfCheck(folder.appendingPathComponent("stale"), manifests: manifests)
        stale.savePause(obsolete, received: 100, data: Data([1]))
        stale.restore([])
        let (obsoleteWork, currentWork) = (await stale.hasWork(), await idle.hasWork())
        expect(!obsoleteWork && currentWork, "what an obsolete download kept is no work to go on with, a pause of the pinned commit is")
        idle.currentSession().invalidateAndCancel()
        stale.currentSession().invalidateAndCancel()

        // Downloads the system went on with. The system hands their reports over at the launch, and some come before
        // the app has listed the downloads: here two do, of another commit and of the pinned one.
        let check = selfCheck(folder.appendingPathComponent("tasks"), manifests: manifests)
        let told = Told()
        check.onUnattended { told.add($0) }
        let session = check.currentSession()
        check.savePause(current, received: 500, data: Data([1]))
        let (mine, old, free) = (check.made(current), check.made(obsolete), check.made(unpinned))
        // Of a third commit, so that no download listed below stands for its file.
        let ended = job("test/pinned", String(repeating: "e3", count: 20), etag: "0d")
        let early = check.made(ended)
        check.urlSession(session, downloadTask: old, didWriteData: 100, totalBytesWritten: 100, totalBytesExpectedToWrite: 2_000)
        check.report(early, endedWith: arrived("early", in: folder))
        let listedYet = check.lock.withLock { check.restored }
        expect(!listedYet && !check.isPlaced(ended) && !check.isPlaced(current) && check.receivedBytes(obsolete) == 0,
               "a download of another commit that reports before the downloads are listed owns nothing: its file is put nowhere")
        expect(told.all.isEmpty && check.takeFailure(repo: "test/pinned") == nil, "and its end is not the end of the model's download")
        check.urlSession(session, downloadTask: mine, didWriteData: 300, totalBytesWritten: 300, totalBytesExpectedToWrite: 2_000)
        expect(check.receivedBytes(current) == 300, "a download of the pinned commit that reports before then is taken up")

        check.restore([old, mine, free])
        expect(await check.jobsUnderWay(repo: "test/pinned") == [current], "of the downloads under way, only the one of the pinned commit is the model's")
        expect(cancelled(old), "the download of another commit is cancelled")
        expect(await check.jobsUnderWay(repo: "test/unpinned") == [unpinned], "a download of a repository without a pinned commit goes on")
        expect(check.pausedBytes(repo: "test/pinned") == 0 && !fm.fileExists(atPath: check.pauseFile(current).path),
               "a download under way stands for what an earlier stop kept of its file: the pause goes, and counts nothing twice")

        // The download of the pinned commit ends, and is taken.
        check.report(mine, endedWith: arrived("mine", in: folder))
        expect(check.isPlaced(current), "the file of the pinned commit's download is put in place")
        expect(told.all == ["test/pinned"], "and the app is told that the download ended")
        expect(await check.jobsUnderWay(repo: "test/pinned").isEmpty, "then nothing of the model is under way")

        var refused = false
        do { try await check.download(obsolete) { _ in } } catch { refused = error.localizedDescription.hasPrefix("not the commit the app loads") }
        expect(refused && !check.isPlaced(obsolete), "a download of another commit is not begun")
        session.invalidateAndCancel()
        return results
    }

    /// A check that what a launch makes of the record of a download (`PendingDownload.takenUp`) does not depend on
    /// when the system reports the end of the download: before the downloads are listed or after (the second review of
    /// 26 December 2026: the commit of a record without one was guessed from the downloads met, and came out
    /// differently by that moment). `kept` is a record an earlier build wrote, `today` one of the commit `kept` is
    /// taken up for. As `commitCheck`: made-up folders, no network.
    public static func recordCheck(folder: URL, kept: PendingDownload, today: PendingDownload) async -> [(ok: Bool, what: String)] {
        var results: [(ok: Bool, what: String)] = []
        guard let pin = today.commit else { return [(false, "the record of today names its commit")] }
        let manifest = SnapshotManifest(repo: "test/pinned", commit: pin, files: [.init("model.safetensors", 2_000)])
        let job = Job(repo: manifest.repo, commit: pin, path: "model.safetensors", etag: String(repeating: "0a", count: 32), size: 2_000)
        /// The model is whole at the end, and what each record decides then.
        var ends: [String] = []
        for early in [true, false] {
            let here = folder.appendingPathComponent(early ? "early" : "late")
            let check = selfCheck(here, manifests: [manifest.repo: manifest])
            let task = check.made(job)
            if early { check.report(task, endedWith: arrived("weights", in: here)) }
            check.restore(early ? [] : [task])
            let (old, new) = (kept.takenUp(pin: pin), today.takenUp(pin: pin))
            if !early { check.report(task, endedWith: arrived("weights", in: here)) }
            ends.append("\(check.isPlaced(job)) \(old.choose) \(old.agreed) \(old.previous) \(new.choose) \(new.agreed)")
            check.currentSession().invalidateAndCancel()
        }
        let unnamed = kept.takenUp(pin: pin)
        results.append((ends[0] == ends[1] && ends[0].hasPrefix("true false [] "),
                        "a download that ends before the downloads are listed and one that ends after leave the same: the model whole, and a record without a commit that chooses and deletes nothing"))
        results.append((unnamed.commit == pin && !unnamed.choose && unnamed.agreed.isEmpty && today.takenUp(pin: pin).choose == today.choose
                        && today.takenUp(pin: pin).agreed == today.agreed, "while the record of today's commit decides as it was written, either way"))
        return results
    }

    /// A check that a file in place is never downloaded again or put over, and that what the downloads kept counts
    /// once (the review of 26 December 2026). As `commitCheck`: made-up folders, no network.
    public static func placedCheck(folder: URL) async -> [(ok: Bool, what: String)] {
        var results: [(ok: Bool, what: String)] = []
        func expect(_ ok: Bool, _ what: String) { results.append((ok, what)) }
        let fm = FileManager.default
        let pinned = String(repeating: "c1", count: 20)
        let manifest = SnapshotManifest(repo: "test/pinned", commit: pinned, files: [.init("config.json", 20), .init("model.safetensors", 2_000)])
        let manifests = [manifest.repo: manifest]
        func job(etag: String) -> Job {
            Job(repo: manifest.repo, commit: pinned, path: "model.safetensors", etag: String(repeating: etag, count: 32), size: 2_000)
        }
        let current = job(etag: "0a")
        func weights(of check: ModelDownloads) -> URL {
            check.cacheRoot!.appendingPathComponent("models--test--pinned/snapshots/\(pinned)/model.safetensors")
        }
        /// Whether the weights in the snapshot folder are the file that was there first: every byte `A`.
        func untouched(_ check: ModelDownloads) -> Bool {
            (try? Data(contentsOf: weights(of: check))) == Data(repeating: 0x41, count: 2_000)
        }
        func isLink(_ url: URL) -> Bool { (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil }
        func made(_ name: String) -> (check: ModelDownloads, told: Told, folder: URL) {
            let folder = folder.appendingPathComponent(name)
            let check = selfCheck(folder, manifests: manifests)
            let told = Told()
            check.onUnattended { told.add($0) }
            return (check, told, folder)
        }
        func inPlace(_ check: ModelDownloads) -> Int64 { ModelProvider.bytesInPlace(manifest, cacheRoot: check.cacheRoot) }

        // A pause that outlives its file: the file came another way, as when the folders of models join.
        var (check, told, here) = made("outlived")
        check.savePause(current, received: 500, data: Data([1]))
        expect(check.pausedBytes(repo: manifest.repo) == 500 && inPlace(check) == 0, "a stopped download kept 500 bytes of the weights to go on from")
        try? check.place(arrived("came", in: here), current)
        expect(check.isPlaced(current) && check.pausedBytes(repo: manifest.repo) == 0 && inPlace(check) == 2_000,
               "once the file is in place, what was kept of its download counts nothing: 2,000 bytes are there, not 2,500")
        check.restore([])
        let workLeft = await check.hasWork()
        expect(!fm.fileExists(atPath: check.pauseFile(current).path) && !workLeft,
               "and the pause goes when the downloads are listed: nothing is left to go on with")
        check.currentSession().invalidateAndCancel()

        // A download ends while a pause of its file is still kept.
        (check, told, here) = made("ended")
        check.savePause(current, received: 500, data: Data([1]))
        check.report(check.made(current), endedWith: arrived("new", in: here))
        expect(check.isPlaced(current) && told.all == [manifest.repo], "a download that ends puts its file in place")
        expect(check.pausedBytes(repo: manifest.repo) == 0 && !fm.fileExists(atPath: check.pauseFile(current).path),
               "and no pause of the file outlives it: nothing paused is counted beside the file")
        check.currentSession().invalidateAndCancel()

        // A download still under way when its file is in place: it is cancelled, and its late end changes nothing.
        (check, told, here) = made("under way")
        try? check.place(arrived("came", in: here), current)
        var task = check.made(current)
        check.restore([task])
        let underWay = await check.jobsUnderWay(repo: manifest.repo)
        expect(cancelled(task) && underWay.isEmpty, "a download under way of a file that is in place is cancelled, not gone on with")
        check.report(task, endedWith: arrived("late", in: here, fill: 0x42))
        expect(untouched(check) && told.all.isEmpty, "and what it hands over late is not put over the file")
        check.currentSession().invalidateAndCancel()

        // The same for a download that reports its end before the downloads are listed.
        (check, told, here) = made("early")
        try? check.place(arrived("came", in: here), current)
        task = check.made(current)
        check.report(task, endedWith: arrived("late", in: here, fill: 0x42))
        expect(untouched(check) && cancelled(task) && told.all.isEmpty, "nor does one that reports its end before the downloads are listed replace the file")
        check.currentSession().invalidateAndCancel()

        // The weights as a real file in the snapshot folder, which a tool that makes no links copied to the phone
        // while a download of them was under way: the download ends, and the real file stays.
        (check, told, here) = made("real file")
        task = check.made(current)
        check.restore([task])
        try? fm.createDirectory(at: weights(of: check).deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(repeating: 0x41, count: 2_000).write(to: weights(of: check))
        check.report(task, endedWith: arrived("late", in: here, fill: 0x42))
        let nothingUnderWay = await check.jobsUnderWay(repo: manifest.repo).isEmpty
        expect(untouched(check) && !isLink(weights(of: check)) && nothingUnderWay && told.all == [manifest.repo],
               "a download that ends when real weights are in place ends well, and leaves them as they are")
        expect(!fm.fileExists(atPath: check.cacheRoot!.appendingPathComponent("models--test--pinned/blobs").path),
               "what it downloaded is not stored beside them")
        check.currentSession().invalidateAndCancel()

        // A file cut short in place is no file: the download of it is gone on with, and its end replaces it.
        (check, told, here) = made("cut short")
        try? check.place(arrived("short", in: here, bytes: 1_999), current)
        task = check.made(current)
        check.restore([task])
        let goesOn = await check.jobsUnderWay(repo: manifest.repo) == [current]
        check.report(task, endedWith: arrived("whole", in: here))
        expect(goesOn && check.isPlaced(current) && untouched(check), "weights cut short in place are replaced by the download that ends")
        check.currentSession().invalidateAndCancel()

        // Each file counts once, and with no more than its size.
        (check, told, here) = made("once")
        check.savePause(current, received: 500, data: Data([1]))
        check.savePause(job(etag: "0e"), received: 900, data: Data([1]))
        expect(check.pausedBytes(repo: manifest.repo) == 500, "two pauses that name one file count as one, the lesser")
        check.removePause(of: current)
        check.savePause(job(etag: "0e"), received: 5_000, data: Data([1]))
        expect(check.pausedBytes(repo: manifest.repo) == 2_000, "a pause counts no more than its file has")
        check.removePause(of: job(etag: "0e"))

        // Only what a download would go on from counts (the second review of 26 December 2026).
        check.savePause(current, received: 500, data: Data([1]))
        try? fm.moveItem(at: check.pauseFile(current), to: check.pauseFile(job(etag: "0f")))
        expect(check.pausedBytes(repo: manifest.repo) == 0, "a pause that no download of its file would find counts nothing")
        try? fm.removeItem(at: check.pauseFile(job(etag: "0f")))
        let short = Job(repo: manifest.repo, commit: pinned, path: "model.safetensors", etag: String(repeating: "1a", count: 32), size: 1_999)
        check.savePause(short, received: 500, data: Data([1]))
        expect(check.pausedBytes(repo: manifest.repo) == 0, "nor does a pause of a file of another size than the list gives")
        check.removePause(of: short)
        check.savePause(Job(repo: manifest.repo, commit: pinned, path: "other.safetensors", etag: String(repeating: "1b", count: 32), size: 2_000),
                        received: 500, data: Data([1]))
        expect(check.pausedBytes(repo: manifest.repo) == 0, "nor one of a file the list does not have")
        check.currentSession().invalidateAndCancel()
        return results
    }

    /// A check that a download which goes on from fewer bytes than its pause had, or begins anew, is held to the free
    /// space again (the review of 26 December 2026). As `commitCheck`: made-up folders, no network.
    public static func spaceCheck(folder: URL) async -> [(ok: Bool, what: String)] {
        var results: [(ok: Bool, what: String)] = []
        func expect(_ ok: Bool, _ what: String) { results.append((ok, what)) }
        let pinned = String(repeating: "c1", count: 20)
        let manifest = SnapshotManifest(repo: "test/pinned", commit: pinned, files: [.init("model.safetensors", 2_000)])
        let room = Room()
        let check = selfCheck(folder, manifests: [manifest.repo: manifest], room: room)
        let told = Told()
        check.onUnattended { told.add($0) }
        let session = check.currentSession()
        var etags = 0
        /// A download that went on from a pause of 1,500 bytes, found under way.
        func resumed() -> (job: Job, task: URLSessionDownloadTask) {
            etags += 1
            let job = Job(repo: manifest.repo, commit: pinned, path: "model.safetensors", etag: String(format: "%064x", etags), size: 2_000)
            let task = check.made(job, resumedWith: 1_500)
            check.restore([task])
            return (job, task)
        }
        func underWay() async -> [Job] { await check.jobsUnderWay(repo: manifest.repo) }
        func refusal() -> Bool {
            guard case .space(let needed, let free)? = check.takeFailure(repo: manifest.repo) else { return false }
            return abs(needed - 0.000002) < 1e-9 && abs(free - 0.0000006) < 1e-9
        }
        let lost = NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotDecodeRawData)
        /// Ends the downloads of the step before, as deleting the model does, and lets the next ones be the model's.
        func retire() {
            check.forgetNow(repo: manifest.repo)
            check.unfence(repo: manifest.repo)
        }

        room.free = 0
        var (job, task) = resumed()
        check.urlSession(session, downloadTask: task, didResumeAtOffset: 1_500, expectedTotalBytes: 2_000)
        var now = await underWay()
        expect(check.resumeOffset(job) == 1_500 && now == [job], "a download that goes on from all its pause had is not checked again")
        retire()

        room.free = 600
        (job, task) = resumed()
        check.urlSession(session, downloadTask: task, didResumeAtOffset: 1_450, expectedTotalBytes: 2_000)
        now = await underWay()
        expect(check.resumeOffset(job) == 1_450 && now == [job], "one that goes on from fewer bytes goes on when the rest fits: 550 bytes into 600")
        // The room it writes into is its own from then on.
        room.free = 0
        check.urlSession(session, downloadTask: task, didWriteData: 10, totalBytesWritten: 1_460, totalBytesExpectedToWrite: 2_000)
        now = await underWay()
        expect(now == [job] && check.receivedBytes(job) == 1_460, "and it is asked once, not again as it writes and the free space goes down")
        room.free = 600
        retire()

        (job, task) = resumed()
        check.urlSession(session, downloadTask: task, didResumeAtOffset: 0, expectedTotalBytes: 2_000)
        now = await underWay()
        expect(cancelled(task) && now.isEmpty, "one that goes on from the start with too little room is ended: 2,000 bytes into 600")
        expect(told.all == [manifest.repo] && refusal(), "and leaves the refusal of the space check, with what it needs and what is free")
        expect(ModelIssue.space(neededGB: 5.1, freeGB: 1.5).message(.download, .en).contains(ModelProvider.NotEnoughSpace(neededGB: 5.1, freeGB: 1.5).message(.en))
               && ModelIssue.space(neededGB: 5.1, freeGB: 1.5).message(.download, .ru).contains(ModelProvider.NotEnoughSpace(neededGB: 5.1, freeGB: 1.5).message(.ru)),
               "which the row words as the space check before a download does")

        // The system took no pause and said nothing of it: the first bytes written show it.
        (job, task) = resumed()
        check.urlSession(session, downloadTask: task, didWriteData: 100, totalBytesWritten: 100, totalBytesExpectedToWrite: 2_000)
        now = await underWay()
        expect(cancelled(task) && now.isEmpty && told.all == [manifest.repo, manifest.repo] && check.takeFailure(repo: manifest.repo) != nil,
               "one that begins anew without a word is ended at its first bytes: 1,900 bytes into 600")
        (job, task) = resumed()
        check.urlSession(session, downloadTask: task, didResumeAtOffset: 1_500, expectedTotalBytes: 2_000)
        check.urlSession(session, downloadTask: task, didWriteData: 100, totalBytesWritten: 1_600, totalBytesExpectedToWrite: 2_000)
        now = await underWay()
        expect(now == [job] && check.receivedBytes(job) == 1_600, "and one that went on from its pause goes on writing")
        // What the system says of where the download goes on counts whenever it comes: the reports before it, which
        // showed no loss or one that fitted, did not use the question up (the second review of 26 December 2026).
        check.urlSession(session, downloadTask: task, didResumeAtOffset: 0, expectedTotalBytes: 2_000)
        now = await underWay()
        expect(cancelled(task) && now.isEmpty && check.takeFailure(repo: manifest.repo) != nil,
               "a report that shows no loss does not use the question up: the download is ended when it is said to go on from the start")
        (job, task) = resumed()
        check.urlSession(session, downloadTask: task, didWriteData: 10, totalBytesWritten: 1_450, totalBytesExpectedToWrite: 2_000)
        now = await underWay()
        let wentOn = now == [job]
        check.urlSession(session, downloadTask: task, didResumeAtOffset: 0, expectedTotalBytes: 2_000)
        now = await underWay()
        expect(wentOn && cancelled(task) && now.isEmpty && check.takeFailure(repo: manifest.repo) != nil,
               "and where the download goes on, as the system says it, outranks the bytes written before: asked again, and ended")
        (job, task) = resumed()
        check.urlSession(session, downloadTask: task, didResumeAtOffset: 1_500, expectedTotalBytes: 2_000)
        check.urlSession(session, downloadTask: task, didWriteData: 100, totalBytesWritten: 100, totalBytesExpectedToWrite: 2_000)
        now = await underWay()
        expect(cancelled(task) && now.isEmpty && check.takeFailure(repo: manifest.repo) != nil,
               "nor is the question used up for the bytes written: one that went on from all its pause and then begins anew is ended at those bytes")

        // The bytes the system counts for the task stand beside the report, and the larger number is taken (the
        // third review of 26 December 2026 doubts that the count says what is kept of the file; shown here as it is,
        // not changed). The made-up tasks never ran and count nothing, so the count is passed.
        (job, task) = resumed()
        let fitted = check.endedForRoom(task, at: 0, resumed: true, counted: 1_450)
        now = await underWay()
        expect(!fitted && now == [job] && !cancelled(task),
               "a report of the start for a download that counts 1,450 bytes received asks for the rest from there: 550 bytes into 600, it goes on")
        retire()
        (job, task) = resumed()
        let short = check.endedForRoom(task, at: 0, resumed: true, counted: 1_300)
        now = await underWay()
        expect(short && cancelled(task) && now.isEmpty && check.takeFailure(repo: manifest.repo) != nil,
               "and with 1,300 bytes counted, 700 bytes into 600, it is ended")

        // The same for a caller that waits for the download.
        (job, task) = resumed()
        let asked = job
        let toldBefore = told.all.count
        let waiting = Task { () -> Error? in
            do { try await check.download(asked) { _ in } } catch { return error }
            return nil
        }
        for _ in 0..<500 where check.lock.withLock({ check.waiters[asked]?.isEmpty != false }) { try? await Task.sleep(for: .milliseconds(10)) }
        check.urlSession(session, downloadTask: task, didResumeAtOffset: 700, expectedTotalBytes: 2_000)
        let thrown = await waiting.value
        expect((thrown as? ModelProvider.NotEnoughSpace).map { abs($0.neededGB - 0.0000013) < 1e-9 } == true && told.all.count == toldBefore,
               "a caller that waits for the download gets that refusal, and no one else is told: 1,300 bytes into 600")
        _ = check.takeFailure(repo: manifest.repo)

        // A pause the system no longer takes: the download begins anew, the whole file, only when that fits.
        (job, task) = resumed()
        check.urlSession(session, task: task, didCompleteWithError: lost)
        now = await underWay()
        expect(now.isEmpty && refusal(), "a download whose pause is lost does not begin anew with too little room for the whole file")
        room.free = 5_000
        (job, task) = resumed()
        check.urlSession(session, task: task, didCompleteWithError: lost)
        now = await underWay()
        let fresh = check.lock.withLock { check.running[job] }
        expect(now == [job] && fresh != nil && fresh?.taskIdentifier != task.taskIdentifier && check.takeFailure(repo: manifest.repo) == nil,
               "with room for it, it begins anew")
        room.free = nil
        (job, task) = resumed()
        check.urlSession(session, downloadTask: task, didResumeAtOffset: 0, expectedTotalBytes: 2_000)
        now = await underWay()
        expect(now.contains(job), "where the system does not say how much is free, nothing is refused")
        retire()

        // Every download from the start is held to the free space, whatever led to it (the second review of
        // 26 December 2026): the space check before a download counted a pause that the download does not find.
        func call(_ job: Job, joining: Bool = false) -> Task<Error?, Never> {
            Task {
                do { try await check.download(job, joining: joining) { _ in } } catch { return error }
                return nil
            }
        }
        func begun(_ job: Job) -> Bool { check.lock.withLock { check.running[job] != nil } }
        func next() -> Job {
            etags += 1
            return Job(repo: manifest.repo, commit: pinned, path: "model.safetensors", etag: String(format: "%064x", etags), size: 2_000)
        }
        room.free = 600
        job = next()
        var answer = await call(job).value
        expect(answer is ModelProvider.NotEnoughSpace && !begun(job),
               "a download with no pause to go on from does not begin when the whole file does not fit: 2,000 bytes into 600")
        let kept = next()
        check.savePause(kept, received: 1_500, data: Data([1]))
        let counted = check.pausedBytes(repo: manifest.repo)
        answer = await call(job).value
        expect(counted == 1_500 && answer is ModelProvider.NotEnoughSpace && !begun(job),
               "nor when the pause that was counted is of another name on the server, and so not its to go on from")
        check.removePause(of: kept)
        room.free = 5_000
        var waiting2 = call(job)
        for _ in 0..<500 where !begun(job) { try? await Task.sleep(for: .milliseconds(10)) }
        expect(begun(job), "with room for the whole file it begins")
        retire()
        _ = await waiting2.value

        // A caller that came for a download under way joins it and begins none (the same review): one that ended
        // meanwhile is not begun anew without a word.
        job = next()
        check.savePause(job, received: 1_500, data: Data([1]))
        answer = await call(job, joining: true).value
        expect(answer != nil && !(answer is CancellationError) && !begun(job) && check.pausedBytes(repo: manifest.repo) == 1_500,
               "a caller that joins begins no download when none is under way, with room and a pause to go on from: it fails, and the pause stays")
        check.removePause(of: job)
        task = check.made(job)
        check.restore([task])
        waiting2 = call(job, joining: true)
        for _ in 0..<500 where check.lock.withLock({ check.waiters[job]?.isEmpty != false }) { try? await Task.sleep(for: .milliseconds(10)) }
        check.report(task, endedWith: arrived("joined", in: folder))
        answer = await waiting2.value
        let joinedPlaced = await call(job, joining: true).value
        expect(answer == nil && check.isPlaced(job) && joinedPlaced == nil, "one under way is joined to its end, and a file in place is no failure")
        session.invalidateAndCancel()
        return results
    }

    /// A check of the system's background downloads, for the simulator (`-checkweights` of the app): a small file of a
    /// model's repository downloaded whole; then a large one stopped, gone on with from what the system kept, and
    /// forgotten. Into a download folder of its own: it touches no model of the app. The lines of the report, the last
    /// says whether all passed.
    public static func backgroundCheck(folder: URL) async -> [String] {
        var lines: [String] = []
        var failed = 0
        func expect(_ good: Bool, _ what: String) {
            lines.append((good ? "ok   " : "FAIL ") + what)
            if !good { failed += 1 }
        }
        let fm = FileManager.default
        try? fm.removeItem(at: folder)
        defer { try? fm.removeItem(at: folder) }
        let cacheRoot = folder.appendingPathComponent("hub")
        let check = ModelDownloads(configuration: .background(withIdentifier: sessionIdentifier + ".check"), cacheRoot: cacheRoot,
                                   pauseFolder: folder.appendingPathComponent("pauses"))
        let id = "mlx-community/Qwen3.5-2B-4bit"
        do {
            guard let repo = HuggingFace.Repo.ID(rawValue: id) else { return ["FAIL not a model name"] }
            let hub = HuggingFace.HubClient(cache: HuggingFace.HubCache(cacheDirectory: cacheRoot))
            let commit = try await hub.downloadSnapshot(of: repo, revision: "main", matching: ["config.json"]).lastPathComponent
            let entries = try await hub.listFiles(in: repo, revision: commit, recursive: true)
            func job(_ entry: HuggingFace.Git.TreeEntry) -> Job? {
                (entry.lfs?.oid ?? entry.oid).map { Job(repo: id, commit: commit, path: entry.path, etag: $0, size: Int64(entry.effectiveSize ?? 0)) }
            }
            let lfs = entries.filter { $0.type == .file && $0.lfs != nil }.sorted { ($0.effectiveSize ?? 0) < ($1.effectiveSize ?? 0) }
            guard let small = lfs.first.flatMap(job), let big = lfs.last.flatMap(job), big.size > 100_000_000 else {
                return ["FAIL no small and large file in \(id)"]
            }

            var t = Date()
            try await check.download(small) { _ in }
            expect(check.isPlaced(small), String(format: "%@ (%lld bytes) downloaded in the background and in place, %.1f s",
                                                small.path, small.size, Date().timeIntervalSince(t)))

            // A large file, stopped once it has some 20 MB, and gone on with at once: the stop ends only when what the
            // system kept is saved, so the next download starts from it and joins nothing of the old one.
            func until(_ ok: () -> Bool) async throws {
                let t = Date()
                while !ok(), Date().timeIntervalSince(t) < 90 { try await Task.sleep(for: .milliseconds(300)) }
            }
            let first = Task { try await check.download(big) { _ in } }
            try await until { check.receivedBytes(big) >= 20_000_000 }
            await check.pause(repo: id)
            let kept = check.pausedBytes(repo: id)
            let second = Task { try await check.download(big) { _ in } }
            let stopped = await first.result
            expect((try? stopped.get()) == nil, "stopping ends the download with an error")
            expect(kept >= 20_000_000, "the system kept \(kept) bytes of \(big.size) to go on from")
            try await until { check.resumeOffset(big) != nil }
            let offset = check.resumeOffset(big) ?? -1
            expect(offset > 0 && offset <= kept, "the next download went on from \(offset) bytes, as the system said")
            try await until { check.receivedBytes(big) > max(offset, 0) + 10_000_000 }
            expect(check.receivedBytes(big) > max(offset, 0) + 10_000_000 && check.resumeOffset(big) == offset,
                   "and the same download got further: \(check.receivedBytes(big)) bytes")

            // Forgotten, and downloaded again at once: the new download begins anew and the old one changes nothing.
            await check.forget(repo: id)
            let third = Task { try await check.download(big) { _ in } }
            let forgotten = await second.result
            expect((try? forgotten.get()) == nil, "forgetting ends the download with an error")
            try await until { check.receivedBytes(big) >= 5_000_000 }
            expect(check.receivedBytes(big) >= 5_000_000 && check.resumeOffset(big) == nil,
                   "a download begun right after forgetting starts anew: \(check.receivedBytes(big)) bytes")
            await check.forget(repo: id)
            let again = await third.result
            expect((try? again.get()) == nil, "forgetting it ends it too")
            expect(check.pausedBytes(repo: id) == 0, "nothing is kept of a forgotten download")
            expect(await check.jobsUnderWay(repo: id).isEmpty, "and nothing is under way")
            expect(!check.isPlaced(big), "the large file was never placed")
        } catch {
            expect(false, "the check stopped: \(error.localizedDescription)")
        }
        lines.append(failed == 0 ? "background check: all passed" : "background check: \(failed) FAILED")
        return lines
    }
}

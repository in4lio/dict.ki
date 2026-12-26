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
/// (`pins`) is gone on with. A download of another commit, which an earlier build of the app began, is obsolete: it
/// owns no file, is cancelled when the session's tasks are listed, and its end changes nothing, so that it is never
/// taken for the download of the model; what was kept of it to go on from is removed (`isCurrent`).
public final class ModelDownloads: NSObject, @unchecked Sendable {
    public static let shared = ModelDownloads(pins: ModelChoice.pinnedCommits)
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
    /// The commit the app loads of each repository (`ModelChoice.pinnedCommits`). A repository that is not among them
    /// has no such commit, and every download of it counts: the self-checks download from those.
    private let pins: [String: String]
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
    /// Models being deleted, or deleted: nothing of their downloads is kept or put in place until a new download of
    /// the model begins.
    private var forgottenRepos: Set<String> = []
    /// Why the last download of a model's files failed, for a failure no one waited for (the app was not running).
    private var failures: [String: String] = [:]
    /// Told the model of a download no one waits for when it ends or begins anew (`onUnattended`).
    private var unattended: (@Sendable (String) -> Void)?
    private var eventsDone: (() -> Void)?
    /// The session's events ended before the app was handed what to call then: it is called as soon as it comes.
    private var eventsEndedEarly = false

    /// `configuration` replaces the background session, `cacheRoot` the library's download folder and `pauseFolder`
    /// the folder of the pauses; only the self-checks pass them.
    init(configuration: URLSessionConfiguration? = nil, cacheRoot: URL? = nil, pauseFolder: URL? = nil, pins: [String: String] = [:]) {
        self.configuration = configuration
        self.cacheRoot = cacheRoot
        self.pauseFolder = pauseFolder
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("ModelDownloads")
        self.pins = pins
        super.init()
    }

    /// A downloader for the self-check: an ordinary session, its own download folder and folder of pauses, and the
    /// commits it holds its repositories to.
    public static func forCheck(cacheRoot: URL, pauseFolder: URL, pins: [String: String] = [:]) -> ModelDownloads {
        ModelDownloads(configuration: .ephemeral, cacheRoot: cacheRoot, pauseFolder: pauseFolder, pins: pins)
    }

    /// Whether a file belongs to the commit the app loads of its repository, so that its download counts.
    private func isCurrent(_ job: Job) -> Bool { pins[job.repo].map { $0 == job.commit } ?? true }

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
        made.getAllTasks { tasks in self.restore(tasks) }
        return made
    }

    /// The downloads the system went on with while the app was not running. One of another commit than the app loads
    /// is retired here, and the pauses of such downloads go: no caller has seen the downloads yet (`untilRestored`), so
    /// none of them is joined or gone on with (the review of 26 December 2026: they were matched by repository alone).
    private func restore(_ tasks: [URLSessionTask]) {
        var obsolete: [URLSessionDownloadTask] = []
        let ready: [CheckedContinuation<Void, Never>] = lock.withLock {
            for case let task as URLSessionDownloadTask in tasks where task.state == .running || task.state == .suspended {
                guard let ticket = Self.ticket(of: task), !finished.contains(task.taskIdentifier) else { continue }
                guard isCurrent(ticket.job) else {
                    finished.insert(task.taskIdentifier)
                    obsolete.append(task)
                    ModelLog.note("weights \(ticket.job.repo): a download of another commit under way, retired")
                    continue
                }
                guard running[ticket.job] == nil else { continue }
                running[ticket.job] = task
                received[ticket.job] = max(received[ticket.job] ?? 0, task.countOfBytesReceived)
                ModelLog.note("weights \(ticket.job.repo): found a download under way, \(task.countOfBytesReceived) bytes")
            }
            for pause in pauses() where !isCurrent(pause.job) {
                removePause(of: pause.job)
                ModelLog.note("weights \(pause.job.repo): the pause of another commit goes, \(pause.received) bytes")
            }
            restored = true
            defer { restoredWaiters = [] }
            return restoredWaiters
        }
        obsolete.forEach { $0.cancel() }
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
    public func download(_ job: Job, progress: @escaping @Sendable (Int64) -> Void) async throws {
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
            try await begin(job, token)
        } onCancel: {
            self.stopNow(job, token)
        }
    }

    private func begin(_ job: Job, _ token: UUID) async throws {
        let session = currentSession()
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            // Under the lock, the reports of the delegate cannot come between finding no download and beginning one,
            // and a cancellation either finds the download begun or comes before it.
            let start: (task: URLSessionDownloadTask, resumed: Int64?)? = lock.withLock {
                if isPlaced(job) { c.resume(); return nil }
                if Task.isCancelled { c.resume(throwing: CancellationError()); return nil }
                // The learner wants the model again.
                forgottenRepos.remove(job.repo)
                waiters[job, default: []].append(Waiter(token: token, c: c))
                if let task = running[job] {
                    if task.state == .suspended { task.resume() }
                    return nil
                }
                let task: URLSessionDownloadTask
                var resumed: Int64?
                if let pause = pause(of: job) {
                    task = session.downloadTask(withResumeData: pause.data)
                    received[job] = pause.received
                    resumed = pause.received
                } else {
                    task = session.downloadTask(with: Self.request(for: job))
                    received[job] = 0
                }
                task.taskDescription = Self.describe(Ticket(job: job, resumed: resumed != nil))
                task.countOfBytesClientExpectsToReceive = job.size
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
    /// running. Read once.
    public func takeFailure(repo: String) -> String? { lock.withLock { failures.removeValue(forKey: repo) } }

    /// The bytes of a model's weights that stopped downloads have and can go on from. What was kept of a download of
    /// another commit does not count: no download goes on from it, and it is removed when the downloads are listed.
    public func pausedBytes(repo: String) -> Int64 {
        pauses().filter { $0.job.repo == repo && isCurrent($0.job) }.reduce(0) { $0 + $1.received }
    }

    /// Whether anything of the model weights is downloading or paused: then the leftovers of the temporary folder stay,
    /// in case the system keeps a part there. What an obsolete download left there is a leftover, and goes.
    public func hasWork() async -> Bool {
        await untilRestored()
        return !lock.withLock({ running.isEmpty }) || pauses().contains { isCurrent($0.job) }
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
        let waiting = (waiters.removeValue(forKey: job) ?? []).map(\.c)
        if case .failure(let e) = outcome, waiting.isEmpty, !Self.isCancel(e) { failures[job.repo] = ModelLog.clean(e.localizedDescription) }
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

    /// Whether the file is in its snapshot folder, linked to a file of its size.
    public func isPlaced(_ job: Job) -> Bool {
        guard let repo = HuggingFace.Repo.ID(rawValue: job.repo), let folder = try? cache.snapshotPath(repo: repo, kind: .model, commitHash: job.commit)
        else { return false }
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
        guard !finished.contains(id), !forgottenRepos.contains(ticket.job.repo), isCurrent(ticket.job),
              let download = task as? URLSessionDownloadTask else { return false }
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
        observing(downloadTask, bytes: totalBytesWritten).forEach { $0(totalBytesWritten) }
    }

    /// A download that goes on from a pause begins at the bytes the pause had.
    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didResumeAtOffset fileOffset: Int64,
                           expectedTotalBytes: Int64) {
        observing(downloadTask, bytes: fileOffset, resumed: true).forEach { $0(fileOffset) }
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
            if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw Failure("the server answered \(http.statusCode)")
            }
            let size = Int64((try? location.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1)
            if job.size > 0, size != job.size { throw Failure("the file has \(size) bytes instead of \(job.size)") }
            try place(location, job)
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
                finished.insert(id)
                let fresh = session.downloadTask(with: Self.request(for: job))
                fresh.taskDescription = Self.describe(Ticket(job: job, resumed: false))
                fresh.countOfBytesClientExpectsToReceive = job.size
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
    /// A check of what becomes of downloads of another commit than the app loads, for `dicteval --check-model-delete`:
    /// in a made-up download folder under `folder`, with downloads that are made and never started, so it needs no
    /// network. Each line says a rule and whether it holds.
    public static func commitCheck(folder: URL) async -> [(ok: Bool, what: String)] {
        var results: [(ok: Bool, what: String)] = []
        func expect(_ ok: Bool, _ what: String) { results.append((ok, what)) }
        final class Told: @unchecked Sendable {
            private let lock = NSLock()
            private var repos: [String] = []
            var all: [String] { lock.withLock { repos } }
            func add(_ repo: String) { lock.withLock { repos.append(repo) } }
        }
        let fm = FileManager.default
        let pauseFolder = folder.appendingPathComponent("pauses")
        let pinned = String(repeating: "c1", count: 20)
        let other = String(repeating: "d2", count: 20)
        let check = ModelDownloads(configuration: .ephemeral, cacheRoot: folder.appendingPathComponent("hub"), pauseFolder: pauseFolder,
                                   pins: ["test/pinned": pinned])
        let told = Told()
        check.onUnattended { told.add($0) }
        func job(_ repo: String, _ commit: String, etag: String) -> Job {
            Job(repo: repo, commit: commit, path: "model.safetensors", etag: String(repeating: etag, count: 32), size: 2_000)
        }
        let current = job("test/pinned", pinned, etag: "0a")
        let obsolete = job("test/pinned", other, etag: "0b")
        let unpinned = job("test/unpinned", other, etag: "0c")

        // What stopped downloads kept, as an earlier run would have left it.
        check.savePause(current, received: 500, data: Data([1]))
        check.savePause(obsolete, received: 700, data: Data([1]))
        check.savePause(unpinned, received: 300, data: Data([1]))
        expect(check.pausedBytes(repo: "test/pinned") == 500, "what a stopped download of another commit kept is nothing to go on from")
        expect(check.pausedBytes(repo: "test/unpinned") == 300, "a repository the app pins to no commit keeps what any download of it left")

        // Downloads as an earlier run would have left them with the system: made, and never started here.
        await check.untilRestored()
        let session = check.currentSession()
        func task(_ job: Job) -> URLSessionDownloadTask {
            let task = session.downloadTask(with: URLRequest(url: URL(fileURLWithPath: "/dev/null")))
            task.taskDescription = describe(Ticket(job: job, resumed: false))
            return task
        }
        func arrived(_ name: String) -> URL {
            let url = folder.appendingPathComponent(name)
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try? Data(count: 2_000).write(to: url)
            return url
        }
        let (mine, stale, free) = (task(current), task(obsolete), task(unpinned))
        check.restore([stale, mine, free])
        expect(await check.jobsUnderWay(repo: "test/pinned") == [current], "of the downloads under way, only the one of the pinned commit is the model's")
        expect(stale.state == .canceling || stale.state == .completed, "the download of another commit is cancelled")
        expect(await check.jobsUnderWay(repo: "test/unpinned") == [unpinned], "a download of a repository without a pinned commit goes on")
        expect(!fm.fileExists(atPath: check.pauseFile(obsolete).path) && fm.fileExists(atPath: check.pauseFile(current).path)
               && check.pausedBytes(repo: "test/pinned") == 500, "what the obsolete download kept is removed, and the pause of the pinned commit stays")
        // The leftovers of the temporary folder stay while a download may still need its part there (`hasWork`).
        func hasWork(after pause: Job) async -> Bool {
            let idle = ModelDownloads(configuration: .ephemeral, cacheRoot: folder.appendingPathComponent("hub"),
                                      pauseFolder: folder.appendingPathComponent("pauses-\(pause.commit.prefix(2))"), pins: ["test/pinned": pinned])
            idle.savePause(pause, received: 100, data: Data([1]))
            defer { idle.currentSession().invalidateAndCancel() }
            return await idle.hasWork()
        }
        let (obsoleteWork, currentWork) = (await hasWork(after: obsolete), await hasWork(after: current))
        expect(!obsoleteWork && currentWork, "what an obsolete download kept is no work to go on with, a pause of the pinned commit is")

        // A download of another commit that ended while the app was not running reports before it is listed. It is
        // of a third commit, so that no download listed above stands for its file.
        let ended = job("test/pinned", String(repeating: "e3", count: 20), etag: "0d")
        let late = task(ended)
        check.urlSession(session, downloadTask: late, didFinishDownloadingTo: arrived("late"))
        check.urlSession(session, task: late, didCompleteWithError: nil)
        expect(!check.isPlaced(ended) && !check.isPlaced(current), "the file of an obsolete download that ended is put nowhere")
        expect(told.all.isEmpty && check.takeFailure(repo: "test/pinned") == nil, "and its end is not the end of the model's download")
        expect(await check.jobsUnderWay(repo: "test/pinned") == [current], "which goes on as before")

        // The download of the pinned commit ends the same way, and is taken.
        check.urlSession(session, downloadTask: mine, didFinishDownloadingTo: arrived("mine"))
        check.urlSession(session, task: mine, didCompleteWithError: nil)
        expect(check.isPlaced(current), "the file of the pinned commit's download is put in place")
        expect(told.all == ["test/pinned"], "and the app is told that the download ended")
        expect(await check.jobsUnderWay(repo: "test/pinned").isEmpty, "then nothing of the model is under way")

        var refused = false
        do { try await check.download(obsolete) { _ in } } catch { refused = error.localizedDescription.hasPrefix("not the commit the app loads") }
        expect(refused && !check.isPlaced(obsolete), "a download of another commit is not begun")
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

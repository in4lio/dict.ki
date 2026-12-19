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
/// A stop ends a download only once what the system kept of it is saved, so the next download always finds it.
/// Deleting a model marks it (`forgottenRepos`): nothing of it is kept or put in place until it is downloaded again.
public final class ModelDownloads: NSObject, @unchecked Sendable {
    public static let shared = ModelDownloads()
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

    /// A stop whose resume data is not saved yet. The end of the download waits here until it is (`held`), and so does
    /// `pause(repo:)` (`done`).
    private struct Saving {
        var held: Result<Void, Error>?
        var done: [CheckedContinuation<Void, Never>] = []
    }

    private let lock = NSLock()
    private let configuration: URLSessionConfiguration?
    private let cacheRoot: URL?
    private let pauseFolder: URL
    private var session: URLSession?
    /// The download that owns each file. Filled from the session's tasks when it is created (`restore`).
    private var running: [Job: URLSessionDownloadTask] = [:]
    private var restored = false
    private var restoredWaiters: [CheckedContinuation<Void, Never>] = []
    private var waiters: [Job: [CheckedContinuation<Void, Error>]] = [:]
    private var observers: [Job: [UUID: @Sendable (Int64) -> Void]] = [:]
    private var received: [Job: Int64] = [:]
    /// How placing the file of a finished task went, from `didFinishDownloadingTo` to `didCompleteWithError`.
    private var placed: [Int: Result<Void, Error>] = [:]
    /// Tasks begun from a pause: when one fails without a new pause, the download begins anew once.
    private var fromPause: Set<Int> = []
    private var saving: [Int: Saving] = [:]
    /// Models being deleted, or deleted: nothing of their downloads is kept or put in place until a new download of
    /// the model begins.
    private var forgottenRepos: Set<String> = []
    /// Why the last download of a model's files failed, for a failure no one waited for (the app was not running).
    private var failures: [String: String] = [:]
    private var eventsDone: (() -> Void)?
    /// The session's events ended before the app was handed what to call then: it is called as soon as it comes.
    private var eventsEndedEarly = false

    /// `configuration` replaces the background session, `cacheRoot` the library's download folder and `pauseFolder`
    /// the folder of the pauses; only the self-checks pass them.
    init(configuration: URLSessionConfiguration? = nil, cacheRoot: URL? = nil, pauseFolder: URL? = nil) {
        self.configuration = configuration
        self.cacheRoot = cacheRoot
        self.pauseFolder = pauseFolder
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("ModelDownloads")
        super.init()
    }

    /// A downloader for the self-check: an ordinary session, its own download folder and folder of pauses.
    public static func forCheck(cacheRoot: URL, pauseFolder: URL) -> ModelDownloads {
        ModelDownloads(configuration: .ephemeral, cacheRoot: cacheRoot, pauseFolder: pauseFolder)
    }

    // MARK: The session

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

    /// The downloads the system went on with while the app was not running.
    private func restore(_ tasks: [URLSessionTask]) {
        let ready: [CheckedContinuation<Void, Never>] = lock.withLock {
            for case let task as URLSessionDownloadTask in tasks where task.state == .running || task.state == .suspended {
                guard let ticket = Self.ticket(of: task), running[ticket.job] == nil else { continue }
                running[ticket.job] = task
                received[ticket.job] = max(received[ticket.job] ?? 0, task.countOfBytesReceived)
                if ticket.resumed { fromPause.insert(task.taskIdentifier) }
                ModelLog.note("weights \(ticket.job.repo): found a download under way, \(task.countOfBytesReceived) bytes")
            }
            restored = true
            defer { restoredWaiters = [] }
            return restoredWaiters
        }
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
        if isPlaced(job) { return }
        await untilRestored()
        try Task.checkCancellation()
        let observer = UUID()
        lock.withLock { observers[job, default: [:]][observer] = progress }
        defer { lock.withLock { observers[job]?[observer] = nil } }
        if let bytes = lock.withLock({ received[job] }) { progress(bytes) }
        try await withTaskCancellationHandler {
            try await begin(job)
        } onCancel: {
            self.stopNow(job)
        }
    }

    private func begin(_ job: Job) async throws {
        let session = currentSession()
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            // Under the lock, the reports of the delegate cannot come between finding no download and beginning one,
            // and a cancellation either finds the download begun or comes before it.
            let start: (task: URLSessionDownloadTask, resumed: Int64?)? = lock.withLock {
                if isPlaced(job) { c.resume(); return nil }
                if Task.isCancelled { c.resume(throwing: CancellationError()); return nil }
                // The learner wants the model again.
                forgottenRepos.remove(job.repo)
                waiters[job, default: []].append(c)
                if let task = running[job] {
                    if task.state == .suspended { task.resume() }
                    return nil
                }
                let task: URLSessionDownloadTask
                var resumed: Int64?
                if let pause = pause(of: job) {
                    task = session.downloadTask(withResumeData: pause.data)
                    received[job] = pause.received
                    fromPause.insert(task.taskIdentifier)
                    resumed = pause.received
                } else {
                    task = session.downloadTask(with: Self.request(for: job))
                }
                task.taskDescription = Self.describe(Ticket(job: job, resumed: resumed != nil))
                task.countOfBytesClientExpectsToReceive = job.size
                running[job] = task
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

    /// The files of a model downloading now, also those the system went on with while the app was not running.
    public func jobsUnderWay(repo: String) async -> [Job] {
        await untilRestored()
        return lock.withLock { running.keys.filter { $0.repo == repo }.sorted { $0.path < $1.path } }
    }

    /// The bytes of a file downloaded so far, as the delegate last reported them.
    public func receivedBytes(_ job: Job) -> Int64 { lock.withLock { received[job] ?? 0 } }

    /// Why the last download of a model's files failed, when no one waited for it: it failed while the app was not
    /// running. Read once.
    public func takeFailure(repo: String) -> String? { lock.withLock { failures.removeValue(forKey: repo) } }

    /// The bytes of a model's weights that stopped downloads have and can go on from.
    public func pausedBytes(repo: String) -> Int64 {
        pauses().filter { $0.job.repo == repo }.reduce(0) { $0 + $1.received }
    }

    /// Whether anything of the model weights is downloading or paused: then the leftovers of the temporary folder stay,
    /// in case the system keeps a part there.
    public func hasWork() async -> Bool {
        await untilRestored()
        return !lock.withLock({ running.isEmpty }) || !pauses().isEmpty
    }

    /// Stops the downloads of a model's files and keeps what the system has of them as pauses, to go on from them.
    /// Returns once the pauses are saved; the downloads end, for those who wait for them, only then.
    public func pause(repo: String) async {
        await untilRestored()
        let tasks = lock.withLock { running.filter { $0.key.repo == repo } }
        for (job, task) in tasks {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                if !beginStop(task, job, then: c) { c.resume() }
            }
        }
    }

    /// `pause` for one file, without waiting: the task that waited for it was cancelled.
    private func stopNow(_ job: Job) {
        guard let task = lock.withLock({ running[job] }) else { return }
        _ = beginStop(task, job, then: nil)
    }

    /// Cancels a download, keeping what the system has of it. `then` is resumed once the pause is saved, also when
    /// the stop was begun before; the result says whether it will be. False when the task is no longer the file's
    /// download: then nothing was done, and the caller resumes `then` itself.
    private func beginStop(_ task: URLSessionDownloadTask, _ job: Job, then: CheckedContinuation<Void, Never>?) -> Bool {
        enum Step { case notOwner, joined, begun }
        let id = task.taskIdentifier
        let step: Step = lock.withLock {
            guard running[job]?.taskIdentifier == id else { return .notOwner }
            if saving[id] != nil {
                if let then { saving[id]?.done.append(then) }
                return .joined
            }
            saving[id] = Saving(done: then.map { [$0] } ?? [])
            return .begun
        }
        if step == .begun {
            let bytes = task.countOfBytesReceived
            task.cancel(byProducingResumeData: { data in self.endStop(id, job, bytes: bytes, data: data) })
        }
        return step != .notOwner
    }

    /// The system gave what it kept of a stopped download. It is saved unless the model is being deleted or another
    /// download owns the file now; then the end of the download that waited for it goes on.
    private func endStop(_ id: Int, _ job: Job, bytes: Int64, data: Data?) {
        let (record, waiting, kept): (Saving?, [CheckedContinuation<Void, Error>], Bool) = lock.withLock {
            let record = saving.removeValue(forKey: id)
            let owner = running[job]?.taskIdentifier
            let kept = data != nil && (owner == nil || owner == id) && !forgottenRepos.contains(job.repo)
            if kept, let data { savePause(job, received: bytes, data: data) }
            let waiting = record?.held.map { settle(id, job, $0) } ?? []
            return (record, waiting, kept)
        }
        ModelLog.note("weights \(job.repo): stopped at \(bytes) bytes, " + (kept ? "kept to go on from" : "nothing kept"))
        if let outcome = record?.held { waiting.forEach { $0.resume(with: outcome) } }
        record?.done.forEach { $0.resume() }
    }

    /// The end of the download `id` of a file, under the lock: if it still owns the file, the file has no download
    /// any more, and the waiters are returned to be resumed outside the lock.
    private func settle(_ id: Int, _ job: Job, _ outcome: Result<Void, Error>) -> [CheckedContinuation<Void, Error>] {
        guard running[job]?.taskIdentifier == id else { return [] }
        running[job] = nil
        let waiting = waiters.removeValue(forKey: job) ?? []
        switch outcome {
        case .success: received[job] = nil
        case .failure(let e): if waiting.isEmpty, !Self.isCancel(e) { failures[job.repo] = ModelLog.clean(e.localizedDescription) }
        }
        return waiting
    }

    /// Stops the downloads of a model's files and forgets their pauses: the model is being deleted. Returns once no
    /// file of the model is being put in place, so that the files deleted next do not come back.
    public func forget(repo: String) async {
        await untilRestored()
        let tasks = lock.withLock {
            forgottenRepos.insert(repo)
            _ = failures.removeValue(forKey: repo)
            return running.filter { $0.key.repo == repo }.map(\.value)
        }
        tasks.forEach { $0.cancel() }
        for pause in pauses() where pause.job.repo == repo { removePause(of: pause.job) }
        // The delegate's reports come one after another on its queue: once this one has run, a file being put in place
        // has been, and every later report finds the model marked.
        if let queue = lock.withLock({ session?.delegateQueue }) {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in queue.addOperation { c.resume() } }
        }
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
        return try? JSONDecoder().decode(Ticket.self, from: data)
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
    /// The observers of a file, when `task` is its download: the reports of another task change nothing.
    private func observing(_ task: URLSessionTask, bytes: Int64) -> [@Sendable (Int64) -> Void] {
        guard let job = Self.ticket(of: task)?.job else { return [] }
        return lock.withLock {
            guard running[job]?.taskIdentifier == task.taskIdentifier else { return [] }
            received[job] = bytes
            return Array((observers[job] ?? [:]).values)
        }
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                           totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        observing(downloadTask, bytes: totalBytesWritten).forEach { $0(totalBytesWritten) }
    }

    /// A download that goes on from a pause begins at the bytes the pause had.
    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didResumeAtOffset fileOffset: Int64,
                           expectedTotalBytes: Int64) {
        observing(downloadTask, bytes: fileOffset).forEach { $0(fileOffset) }
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let job = Self.ticket(of: downloadTask)?.job else { return }
        // The file is gone once this returns: it is checked and moved here.
        let result: Result<Void, Error>
        do {
            let (owner, forgotten) = lock.withLock { (running[job]?.taskIdentifier, forgottenRepos.contains(job.repo)) }
            if forgotten { throw Failure("the model is being deleted") }
            if owner != downloadTask.taskIdentifier { throw Failure("another download has the file") }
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
        guard let job = Self.ticket(of: task)?.job else { return }
        let id = task.taskIdentifier
        let outcome: Result<Void, Error> = lock.withLock {
            if let error { _ = placed.removeValue(forKey: id); return .failure(error) }
            return placed.removeValue(forKey: id) ?? .failure(Failure("no file came"))
        }
        let systemData = error.flatMap { ($0 as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data }
        enum Next { case held, retry(URLSessionDownloadTask), settled([CheckedContinuation<Void, Error>], kept: Bool) }
        let next: Next = lock.withLock {
            let wasFromPause = fromPause.remove(id) != nil
            // A stop of ours: the end waits until what the system kept is saved (`endStop`).
            if saving[id] != nil {
                saving[id]?.held = outcome
                return .held
            }
            let owner = running[job]?.taskIdentifier
            let forgotten = forgottenRepos.contains(job.repo)
            // The system stopped it (no network for long, the app closed in the app switcher): what it kept is saved.
            var kept = false
            if let systemData, (owner == nil || owner == id), !forgotten {
                savePause(job, received: task.countOfBytesReceived, data: systemData)
                kept = true
            }
            // A pause the system no longer has: the download begins anew once, for the same waiters.
            if owner == id, case .failure(let e) = outcome, wasFromPause, !kept, !forgotten, !Self.isCancel(e) {
                let fresh = session.downloadTask(with: Self.request(for: job))
                fresh.taskDescription = Self.describe(Ticket(job: job, resumed: false))
                fresh.countOfBytesClientExpectsToReceive = job.size
                running[job] = fresh
                received[job] = 0
                return .retry(fresh)
            }
            return .settled(settle(id, job, outcome), kept: kept)
        }
        switch next {
        case .held:
            return
        case .retry(let fresh):
            ModelLog.note("weights \(job.repo): the pause did not go on (\(ModelLog.clean(error?.localizedDescription ?? "?"))), beginning anew")
            fresh.resume()
        case .settled(let waiting, let kept):
            switch outcome {
            case .success: ModelLog.note("weights \(job.repo): \(job.path) is in place")
            case .failure(let e): ModelLog.note("weights \(job.repo): ended, \(ModelLog.clean(e.localizedDescription)), kept: \(kept)")
            }
            waiting.forEach { $0.resume(with: outcome) }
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

            // A large file, stopped once it has some 20 MB.
            let first = Task { try await check.download(big) { _ in } }
            t = Date()
            while check.receivedBytes(big) < 20_000_000, Date().timeIntervalSince(t) < 90 { try await Task.sleep(for: .milliseconds(300)) }
            await check.pause(repo: id)
            let stopped = await first.result
            let kept = check.pausedBytes(repo: id)
            expect((try? stopped.get()) == nil, "stopping ends the download with an error")
            expect(kept >= 20_000_000, "the system kept \(kept) bytes of \(big.size) to go on from")

            // It goes on from there, not from the start, and is then forgotten.
            final class FirstReport: @unchecked Sendable {
                private let lock = NSLock()
                private var bytes: Int64?
                var value: Int64? { lock.withLock { bytes } }
                func see(_ new: Int64) { lock.withLock { if bytes == nil { bytes = new } } }
            }
            let report = FirstReport()
            let second = Task { try await check.download(big) { report.see($0) } }
            t = Date()
            while check.receivedBytes(big) < kept + 10_000_000, Date().timeIntervalSince(t) < 90 { try await Task.sleep(for: .milliseconds(300)) }
            expect((report.value ?? 0) >= kept, "the download went on from \(report.value ?? -1) bytes")
            expect(check.receivedBytes(big) > kept, "and got further: \(check.receivedBytes(big)) bytes")
            await check.forget(repo: id)
            let forgotten = await second.result
            expect((try? forgotten.get()) == nil, "forgetting ends the download with an error")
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

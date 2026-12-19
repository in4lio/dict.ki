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
public final class ModelDownloads: NSObject, @unchecked Sendable {
    public static let shared = ModelDownloads()
    /// The background session's name: the system hands the events of the session to the app under it.
    public static let sessionIdentifier = "com.mobiusprompt.dictki.model-weights"

    /// One file of a model. It travels with its download (`URLSessionTask.taskDescription`), so that a download that
    /// ends after the app was started anew knows where its file goes.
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

    private let lock = NSLock()
    private let configuration: URLSessionConfiguration?
    private let cacheRoot: URL?
    private let pauseFolder: URL
    private var session: URLSession?
    /// The downloads under way, by file. Filled from the session's tasks when it is created (`restore`), and kept by
    /// the delegate's reports.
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
    /// Why the last download of a model's files failed, for a failure no one waited for (the app was not running).
    private var failures: [String: String] = [:]
    /// Tasks stopped because their model is being deleted: nothing of them is kept.
    private var forgotten: Set<Int> = []
    private var eventsDone: (() -> Void)?

    /// `configuration` replaces the background session, `cacheRoot` the library's download folder and `pauseFolder`
    /// the folder of the pauses; only the self-check passes them.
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
        lock.withLock { eventsDone = done }
        connect()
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
                guard let job = Self.job(of: task) else { continue }
                running[job] = task
                received[job] = max(received[job] ?? 0, task.countOfBytesReceived)
                ModelLog.note("weights \(job.repo): found a download under way, \(task.countOfBytesReceived) bytes")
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
            self.pauseNow(job)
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
                task.taskDescription = Self.describe(job)
                task.countOfBytesClientExpectsToReceive = job.size
                running[job] = task
                return (task, resumed)
            }
            if let start {
                removePause(of: job)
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
    /// Returns once the pauses are kept.
    public func pause(repo: String) async {
        await untilRestored()
        let tasks = lock.withLock { running.filter { $0.key.repo == repo } }
        for (job, task) in tasks {
            let bytes = task.countOfBytesReceived
            let data: Data? = await withCheckedContinuation { c in task.cancel(byProducingResumeData: { c.resume(returning: $0) }) }
            if let data { savePause(job, received: bytes, data: data) }
            ModelLog.note("weights \(job.repo): stopped at \(bytes) bytes, " + (data == nil ? "nothing kept" : "kept to go on from"))
        }
    }

    /// `pause` for one file, without waiting: the waiting task was cancelled.
    private func pauseNow(_ job: Job) {
        guard let task = lock.withLock({ running[job] }) else { return }
        let bytes = task.countOfBytesReceived
        task.cancel(byProducingResumeData: { data in
            if let data { self.savePause(job, received: bytes, data: data) }
        })
    }

    /// Stops the downloads of a model's files and forgets their pauses: the model is being deleted.
    public func forget(repo: String) async {
        await untilRestored()
        let tasks = lock.withLock {
            let tasks = running.filter { $0.key.repo == repo }.map(\.value)
            forgotten.formUnion(tasks.map(\.taskIdentifier))
            return tasks
        }
        tasks.forEach { $0.cancel() }
        for pause in pauses() where pause.job.repo == repo { removePause(of: pause.job) }
        lock.withLock { _ = failures.removeValue(forKey: repo) }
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
    /// copy of several gigabytes would need the room twice).
    public func place(_ file: URL, _ job: Job) throws {
        try Self.validate(job)
        guard let repo = HuggingFace.Repo.ID(rawValue: job.repo) else { throw Failure("not a model name: \(job.repo)") }
        let fm = FileManager.default
        let blob = try cache.blobPath(repo: repo, kind: .model, etag: job.etag)
        let folder = try cache.snapshotPath(repo: repo, kind: .model, commitHash: job.commit)
        let link = folder.appendingPathComponent(job.path)
        try fm.createDirectory(at: blob.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        if fm.fileExists(atPath: blob.path) { try fm.removeItem(at: blob) }
        try fm.moveItem(at: file, to: blob)
        if (try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil || fm.fileExists(atPath: link.path) {
            try fm.removeItem(at: link)
        }
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "../../blobs/" + blob.lastPathComponent)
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

    static func describe(_ job: Job) -> String {
        guard let data = try? JSONEncoder().encode(job) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func job(of task: URLSessionTask) -> Job? {
        guard let text = task.taskDescription, let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(Job.self, from: data)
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
    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                           totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let job = Self.job(of: downloadTask) else { return }
        let report: [@Sendable (Int64) -> Void] = lock.withLock {
            received[job] = totalBytesWritten
            return Array((observers[job] ?? [:]).values)
        }
        report.forEach { $0(totalBytesWritten) }
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let job = Self.job(of: downloadTask) else { return }
        // The file is gone once this returns: it is checked and moved here.
        let result: Result<Void, Error>
        do {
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
        guard let job = Self.job(of: task) else { return }
        var outcome: Result<Void, Error>
        var paused = false
        let forget = lock.withLock { forgotten.remove(task.taskIdentifier) != nil }
        if let error {
            if !forget, let data = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
                savePause(job, received: task.countOfBytesReceived, data: data)
                paused = true
            }
            outcome = .failure(error)
        } else {
            outcome = lock.withLock { placed.removeValue(forKey: task.taskIdentifier) } ?? .failure(Failure("no file came"))
        }
        let retry: Bool = lock.withLock {
            let wasFromPause = fromPause.remove(task.taskIdentifier) != nil
            if running[job]?.taskIdentifier == task.taskIdentifier { running[job] = nil }
            if case .failure = outcome, wasFromPause, !paused, !(error.map(Self.isCancel) ?? false) { return true }
            return false
        }
        if retry {
            // A pause the system no longer has: the download begins anew, for the same waiters.
            ModelLog.note("weights \(job.repo): the pause did not resume (\(error?.localizedDescription ?? "?")), beginning anew")
            let fresh = session.downloadTask(with: Self.request(for: job))
            fresh.taskDescription = Self.describe(job)
            fresh.countOfBytesClientExpectsToReceive = job.size
            lock.withLock { running[job] = fresh; received[job] = 0 }
            fresh.resume()
            return
        }
        let waiting: [CheckedContinuation<Void, Error>] = lock.withLock {
            defer { waiters[job] = nil }
            if case .failure(let e) = outcome, (waiters[job] ?? []).isEmpty, !Self.isCancel(e) { failures[job.repo] = e.localizedDescription }
            if case .success = outcome { received[job] = nil }
            return waiters[job] ?? []
        }
        switch outcome {
        case .success: ModelLog.note("weights \(job.repo): \(job.path) is in place")
        case .failure(let e): ModelLog.note("weights \(job.repo): failed (\(e.localizedDescription)), pause kept: \(paused)")
        }
        waiting.forEach { $0.resume(with: outcome) }
    }

    public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let done = lock.withLock { () -> (() -> Void)? in
            defer { eventsDone = nil }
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
/// errors. The file keeps about its last 200 KB.
public enum ModelLog {
    private static let lock = NSLock()
    /// On the phone only: the self-check and the experiments of the Mac keep no record.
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
        let text = formatter.string(from: Date()) + " " + line + "\n"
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
}

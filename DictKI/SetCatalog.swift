import DictCore
import Foundation
import Observation

/// The catalog of word sets on the server (`TrainerCatalog.address`) and the downloads from it. Settings reads the
/// catalog each time it opens and lists its sets beside those on the phone; a set is downloaded when the learner taps
/// its button. The app goes to the network for sets only then: nothing runs in the background, no cookie and no id of
/// the phone go with a request, nothing is cached and no redirect is followed. The server hands out static files and
/// keeps no log of them (docs/decisions.md). Files come and are checked off the main thread.
@MainActor
@Observable
final class SetCatalog {
    /// The catalog as it was read last; it goes when a reading fails, so that a set taken off the server is not offered.
    private(set) var catalog: TrainerCatalog?
    /// Why the last reading failed, for the footer of the word sets.
    private(set) var failure: Failure?
    private(set) var reading = false
    /// The set whose file is downloading now, until its work has stopped, a cancelled one's too. One set downloads at a
    /// time: the files are small, and two at once would only hold twice the memory.
    private(set) var downloading: String?
    @ObservationIgnored private var current: Task<Void, Never>?
    @ObservationIgnored private let session: URLSession

    enum Failure: Error, Equatable {
        /// No answer, or not the file: the network, the server.
        case network
        /// The catalog is made for a newer version of the app.
        case newerFormat
        /// The catalog or a file of a set is not what it should be.
        case damaged
        /// The set is no longer in the catalog as it was when its download began: the catalog was read again meanwhile.
        case gone
    }

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 120
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        session = URLSession(configuration: configuration)
    }

    var entries: [TrainerCatalog.Entry] { catalog?.entries ?? [] }

    /// The address of the catalog. In the simulator `-autocatalog <url>` names another, a server on the Mac, to try a
    /// catalog the real server does not have.
    private var address: URL {
        #if targetEnvironment(simulator)
        if let raw = Automation.value("-autocatalog"), let url = URL(string: raw) { return url }
        #endif
        return TrainerCatalog.address
    }

    /// Reads the catalog, unless a reading is under way. It belongs to the catalog, not to Settings, so that closing
    /// Settings does not cut it off half way. `-autocatalogoff` leaves it unread, as without a network.
    func refresh() {
        guard !reading, !ProcessInfo.processInfo.arguments.contains("-autocatalogoff") else { return }
        reading = true
        let address = address, session = session
        Task {
            defer { reading = false }
            do {
                catalog = try await Self.readCatalog(at: address, session: session)
                failure = nil
            } catch {
                catalog = nil
                failure = Self.failure(error)
            }
        }
    }

    /// Whether a set can be downloaded now: not while another downloads, nor while the catalog is read, as the set may
    /// be gone from it.
    var canDownload: Bool { downloading == nil && !reading }

    /// Downloads the file of a set and checks it against the catalog: its size, its sha256, a file of a set that keeps
    /// the rules, that set in that revision, and still so in the catalog. `done` gets the bytes and the set, or what
    /// went wrong (`Failure`, `TrainerSetError`, `TrainerCatalogError`), unless `cancelDownloads` came first.
    func download(_ entry: TrainerCatalog.Entry, done: @escaping @MainActor (Result<(Data, TrainerSetFile), Error>) -> Void) {
        guard canDownload else { return }
        let url = entry.url(beside: address), session = session
        downloading = entry.id
        current = Task {
            var result: Result<(Data, TrainerSetFile), Error>
            do {
                result = .success(try await Self.receive(entry, from: url, session: session))
            } catch {
                result = .failure(error)
            }
            // Only one download at a time, and none starts before this one has stopped: the slot is still its own.
            current = nil
            downloading = nil
            guard !Task.isCancelled else { return }
            // a catalog read again meanwhile, or being read, may no longer hold it
            if case .success = result, reading || catalog?.entries.contains(entry) != true { result = .failure(Failure.gone) }
            done(result)
        }
    }

    /// Stops the download under way, and its set is not taken. Settings calls it when it closes, so that a set never
    /// changes under a study session or after the learner has left the list. The download keeps its slot until its work
    /// has stopped.
    func cancelDownloads() {
        current?.cancel()
    }

    private static func failure(_ error: Error) -> Failure {
        if let failure = error as? Failure { return failure }
        if case TrainerCatalogError.newerFormat = error { return .newerFormat }
        if error is TrainerCatalogError { return .damaged }
        return .network
    }

    // Off the main thread: @concurrent, these run on the pool of the concurrency runtime.

    @concurrent nonisolated private static func readCatalog(at url: URL, session: URLSession) async throws -> TrainerCatalog {
        try TrainerCatalog(data: try await fetch(url, limit: TrainerCatalog.maxBytes, session: session))
    }

    @concurrent nonisolated private static func receive(_ entry: TrainerCatalog.Entry, from url: URL,
                                                        session: URLSession) async throws -> (Data, TrainerSetFile) {
        let data = try await fetch(url, limit: entry.size, session: session)
        try Task.checkCancellation()
        return (data, try TrainerCatalog.set(in: data, for: entry))
    }

    /// The bytes at an address, never more than `limit`: a larger answer is not the file asked for. A redirect is
    /// refused, and its answer is not the file either.
    @concurrent nonisolated private static func fetch(_ url: URL, limit: Int, session: URLSession) async throws -> Data {
        let (bytes, response) = try await session.bytes(from: url, delegate: NoRedirects.shared)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw Failure.network }
        guard http.expectedContentLength <= Int64(limit) else { throw Failure.damaged }
        var data = Data()
        data.reserveCapacity(min(limit, 1 << 20))
        for try await byte in bytes {
            data.append(byte)
            if data.count > limit { throw Failure.damaged }
        }
        return data
    }
}

/// Refuses every redirect: the catalog and the sets lie at the addresses the app knows, and nowhere else.
private final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = NoRedirects()

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}

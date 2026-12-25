import DictCore
import Foundation
import Observation

/// The catalog of word sets on the server (`TrainerCatalog.address`) and the downloads from it. Settings reads the
/// catalog when it opens and lists its sets beside those on the phone; a set is downloaded when the learner taps its
/// button. The app goes to the network for sets only then: nothing runs in the background, no cookie and no id of the
/// phone go with a request, and nothing is cached. The server hands out static files and keeps no log of them
/// (docs/decisions.md).
@MainActor
@Observable
final class SetCatalog {
    /// The catalog as it was read last; it stays when a later reading fails.
    private(set) var catalog: TrainerCatalog?
    /// Why the last reading failed, for the footer of the word sets.
    private(set) var failure: Failure?
    private(set) var reading = false
    /// The sets whose files are downloading now.
    private(set) var downloading: Set<String> = []
    private var readAt: Date?
    @ObservationIgnored private let session: URLSession
    /// A catalog read this recently is not read again: it changes only when sets are published, a few times a month.
    private static let fresh: TimeInterval = 10 * 60

    enum Failure: Error, Equatable {
        /// No answer, or not the file: the network, the server.
        case network
        /// The catalog is made for a newer version of the app.
        case newerFormat
        /// The catalog or a file of a set is not what it should be.
        case damaged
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

    /// Reads the catalog unless it was read a moment ago. `-autocatalogoff` leaves it unread, as without a network.
    func refresh() async {
        guard !reading, !ProcessInfo.processInfo.arguments.contains("-autocatalogoff") else { return }
        if catalog != nil, failure == nil, let readAt, Date().timeIntervalSince(readAt) < Self.fresh { return }
        reading = true
        defer { reading = false }
        do {
            let data = try await fetch(address, limit: TrainerCatalog.maxBytes)
            catalog = try TrainerCatalog(data: data)
            failure = nil
            readAt = Date()
        } catch TrainerCatalogError.newerFormat {
            failure = .newerFormat
        } catch is TrainerCatalogError {
            failure = .damaged
        } catch Failure.damaged {
            failure = .damaged
        } catch {
            failure = .network
        }
    }

    /// Downloads the file of a set and checks it against the catalog: its size, its sha256, a file of a set that keeps
    /// the rules, that set in that revision. -> its bytes and the set; throws `Failure`, `TrainerSetError` or
    /// `TrainerCatalogError`.
    func download(_ entry: TrainerCatalog.Entry) async throws -> (Data, TrainerSetFile) {
        guard !downloading.contains(entry.id) else { throw CancellationError() }
        downloading.insert(entry.id)
        defer { downloading.remove(entry.id) }
        let data = try await fetch(entry.url(beside: address), limit: entry.size)
        return (data, try TrainerCatalog.set(in: data, for: entry))
    }

    /// The bytes at an address, never more than `limit`: a larger answer is not the file asked for.
    private func fetch(_ url: URL, limit: Int) async throws -> Data {
        let (bytes, response) = try await session.bytes(from: url)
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

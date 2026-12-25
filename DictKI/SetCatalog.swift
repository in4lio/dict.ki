import DictCore
import Foundation
import Observation

/// The catalogs of word sets on the server and the downloads from them: the public catalog (`TrainerCatalog.address`),
/// which every app reads, and the catalog behind each link opened on the phone (`TrainerCatalog.linkCatalog`). Settings
/// reads them each time it opens and lists their sets beside those on the phone; a set is downloaded when the learner
/// taps its button, or when a link to it was just opened. The app goes to the network for sets only then: nothing runs
/// in the background, no cookie and no id of the phone go with a request, nothing is cached and no redirect is followed.
/// The server hands out static files and keeps no log of them (docs/decisions.md). Files come and are checked off the
/// main thread.
@MainActor
@Observable
final class SetCatalog {
    /// Where a set of the server comes from: the public catalog, or the catalog behind a link.
    enum Source: Hashable, Sendable {
        case shared
        case link(String)
    }

    /// A set a catalog offers, with the catalog that offers it.
    struct Offer: Identifiable, Equatable, Sendable {
        let entry: TrainerCatalog.Entry
        let source: Source
        var id: String { entry.id }
        var fromLink: Bool {
            if case .link = source { return true }
            return false
        }
    }

    /// The catalogs as they were read last. One goes when its reading fails, so that a set taken off the server is not
    /// offered.
    private(set) var catalogs: [Source: TrainerCatalog] = [:]
    /// Why the last reading of a catalog failed, for the footer of the word sets.
    private(set) var failures: [Source: Failure] = [:]
    /// The names of the links opened on this phone, in the order they came; their catalogs are read with the public
    /// one. A link the server no longer has is forgotten, and the sets taken from it stay.
    private(set) var links: [String] {
        didSet { UserDefaults.standard.set(links, forKey: Self.linksKey) }
    }
    /// A link just opened: its name, and a number of its own, so that a tap on a link while Settings is bringing its
    /// sets is a new arrival and is not lost.
    struct Arrival: Equatable {
        let name: String
        let number: Int
    }
    /// The links just opened, in the order they came. Settings brings their sets, one link after another, and takes
    /// each off when it is done (`finishArrival`). A link that waits already is not put in twice.
    private(set) var arrivals: [Arrival] = []
    /// The link whose sets Settings brings now.
    var arrival: Arrival? { arrivals.first }
    @ObservationIgnored private var arrivalsMade = 0
    /// The links this launch forgot because the server no longer has them, until they are opened again: Settings says
    /// so of such a link, though a later reading no longer has its failure.
    private(set) var forgotten: Set<String> = []
    private(set) var reading = false
    /// The set whose file is downloading now, until its work has stopped, a cancelled one's too. One set downloads at a
    /// time: the files are small, and two at once would only hold twice the memory.
    private(set) var downloading: String?
    /// The sets of the downloads under way that have not been taken yet. They are not hidden or deleted meanwhile: the
    /// download would bring them back.
    private(set) var queued: Set<String> = []
    private var paused = false
    @ObservationIgnored private var current: Task<Void, Never>?
    @ObservationIgnored private var readTask: Task<Void, Never>?
    /// How many readings have begun, and the number of the last one that ended. A reading reads the links kept when it
    /// began.
    @ObservationIgnored private var readingsBegun = 0
    @ObservationIgnored private var lastReading = 0
    /// For each link opened in this launch, how many readings had begun when it was opened last: a reading that began
    /// before that says nothing about it.
    @ObservationIgnored private var arrivedAt: [String: Int] = [:]
    @ObservationIgnored private let session: URLSession
    private static let linksKey = "setLinks"
    /// The oldest link is forgotten past this many.
    private static let maxLinks = 20

    enum Failure: Error, Equatable {
        /// No answer, or not the file: the network, the server.
        case network
        /// The server has no such file (404, 410): for a link, the link is gone.
        case missing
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
        links = (UserDefaults.standard.stringArray(forKey: Self.linksKey) ?? []).filter(TrainerCatalog.isLinkName)
    }

    /// The sets the catalogs offer: the public catalog's first, then each link's, in the order the links came. A set
    /// stands once, as the first catalog has it; a link offers none of the sets the app ships with.
    var offers: [Offer] {
        var seen = Set<String>()
        var all: [Offer] = []
        for source in sources {
            for entry in catalogs[source]?.entries ?? [] {
                if case .link = source, !TrainerCatalog.linkMayOffer(entry) { continue }
                if seen.insert(entry.id).inserted { all.append(Offer(entry: entry, source: source)) }
            }
        }
        return all
    }

    /// The public catalog, then the links.
    private var sources: [Source] { [.shared] + links.map(Source.link) }

    /// The sets of a link's own catalog, as the list offers them: a set that another catalog offers first comes from
    /// there.
    func offers(of name: String) -> [Offer] {
        let ids = Set((catalogs[.link(name)]?.entries ?? []).filter(TrainerCatalog.linkMayOffer).map(\.id))
        return offers.filter { ids.contains($0.id) }
    }

    /// The address of the public catalog. In the simulator `-autocatalog <url>` names another, a server on this Mac, to
    /// try a catalog the real server does not have; the links lie beside it there too, so only a server of the Mac
    /// itself is taken: the names of the links kept go to no other host.
    private var sharedAddress: URL {
        #if targetEnvironment(simulator)
        if let raw = Automation.value("-autocatalog"), let url = URL(string: raw),
           ["127.0.0.1", "localhost", "::1"].contains(url.host ?? "") { return url }
        #endif
        return TrainerCatalog.address
    }

    private func address(of source: Source) -> URL {
        switch source {
        case .shared: return sharedAddress
        case .link(let name): return TrainerCatalog.linkCatalog(name, beside: sharedAddress)
        }
    }

    /// Keeps a link that was opened, and puts it among the arrivals for Settings. A link opened again keeps its place;
    /// past the limit the oldest link goes once a reading has found the new one (`refresh`).
    func remember(_ name: String) {
        guard TrainerCatalog.isLinkName(name) else { return }
        if !links.contains(name) { links.append(name) }
        arrivedAt[name] = readingsBegun
        forgotten.remove(name)
        // a link that waits keeps its place with a new number, which closing Settings counts as new (`cancelDownloads`)
        arrivalsMade += 1
        let arrival = Arrival(name: name, number: arrivalsMade)
        if let waiting = arrivals.indices.dropFirst().first(where: { arrivals[$0].name == name }) {
            arrivals[waiting] = arrival
        } else {
            arrivals.append(arrival)
        }
    }

    /// Settings has brought the sets of a link, or said why not.
    func finishArrival(_ arrival: Arrival) {
        arrivals.removeAll { $0 == arrival }
    }

    /// Reads the catalogs, unless a reading is under way. It belongs to the catalog, not to Settings, so that closing
    /// Settings does not cut it off half way. `-autocatalogoff` leaves them unread, as without a network.
    /// Not while a download runs either: a set that comes while the catalogs are read is refused, as it may be gone from
    /// them (`read(for:)` waits for the download).
    func refresh() {
        guard !paused, !reading, downloading == nil, !ProcessInfo.processInfo.arguments.contains("-autocatalogoff") else { return }
        reading = true
        readingsBegun += 1
        let number = readingsBegun
        let sources = sources, session = session
        let addresses = sources.map(address(of:))
        readTask = Task {
            let results = await Self.readAll(addresses, session: session)
            // stopped when the app left the foreground (`pause`): what came is not taken, and the next reading begins anew
            if Task.isCancelled {
                reading = false
                readTask = nil
                return
            }
            var catalogs: [Source: TrainerCatalog] = [:]
            var failures: [Source: Failure] = [:]
            for (source, result) in zip(sources, results) {
                switch result {
                case .success(let catalog): catalogs[source] = catalog
                case .failure(let error): failures[source] = Self.failure(error)
                }
            }
            // A link the server no longer has is forgotten, unless it was opened again after this reading began: the
            // next reading answers for it. Its failure stays until the next reading, for the footer and Settings.
            for case .link(let name) in sources where failures[.link(name)] == .missing && number > arrivedAt[name, default: 0] {
                links.removeAll { $0 == name }
                forgotten.insert(name)
            }
            // Past the limit the oldest links go: only once this reading has found each link opened in this launch, and
            // begun after it was opened last, so that a new one the server does not have, or that did not answer, never
            // pushes out one that works; and never a link whose sets Settings is about to bring. A link kept from before
            // was found then, and an old one that fails holds nothing up.
            if links.allSatisfy({ name in
                arrivedAt[name].map { catalogs[.link(name)] != nil && number > $0 } ?? true
            }) {
                let waiting = Set(arrivals.map(\.name))
                while links.count > Self.maxLinks, let oldest = links.firstIndex(where: { !waiting.contains($0) }) {
                    links.remove(at: oldest)
                }
            }
            self.catalogs = catalogs
            self.failures = failures
            lastReading = number
            reading = false
            readTask = nil
        }
    }

    /// Waits until the catalogs are read as they are since a link was opened: a reading under way is waited for, and
    /// when it began before the link was opened, the catalogs are read again. Only then: a second reading would no
    /// longer see a link the first found gone, and forgot. Nothing new is read once the caller is cancelled.
    func read(for name: String) async {
        while !Task.isCancelled {
            if let readTask { await readTask.value; continue }
            // a download under way ends first: a reading while it runs would refuse the sets it brings
            if downloading != nil { try? await Task.sleep(for: .milliseconds(200)); continue }
            guard lastReading <= arrivedAt[name, default: 0] else { return }
            refresh()
            guard readTask != nil else { return }    // nothing is read (-autocatalogoff)
        }
    }

    /// Reads the catalogs when Settings opens, once a download still under way, a cancelled one that has not stopped
    /// yet, has ended: a reading is not begun while it runs.
    /// A reading under way is waited for and does instead, unless it was cancelled.
    func refreshWhenIdle() async {
        let before = lastReading
        while !Task.isCancelled {
            if let readTask { await readTask.value; continue }
            if downloading != nil { try? await Task.sleep(for: .milliseconds(200)); continue }
            break
        }
        guard !Task.isCancelled, lastReading == before else { return }
        refresh()
    }

    /// The number of the last link opened, for `cancelDownloads(arrivalsUpTo:)`.
    var lastArrival: Int { arrivalsMade }

    /// Whether a set can be downloaded now: not while another downloads, nor while the catalogs are read, as the set may
    /// be gone from them.
    var canDownload: Bool { downloading == nil && !reading && !paused }

    /// Downloads the files of sets one after another and checks each against its catalog: its size, its sha256, a file
    /// of a set that keeps the rules, that set in that revision, and still so in the catalog. `take` gets the bytes and
    /// the set, or what went wrong (`Failure`, `TrainerSetError`, `TrainerCatalogError`), as each comes, and returns
    /// what Settings is to say about it; `done` gets all that was said, after the last. After `cancelDownloads` neither
    /// is called again.
    func download(_ offers: [Offer], take: @escaping @MainActor (Offer, Result<(Data, TrainerSetFile), Error>) -> String?,
                  done: @escaping @MainActor ([String]) -> Void) {
        guard canDownload, let first = offers.first else { return }
        let jobs = offers.map { ($0, $0.entry.url(beside: address(of: $0.source))) }
        let session = session
        downloading = first.id
        queued = Set(offers.map(\.id))
        current = Task {
            var said: [String] = []
            for (offer, url) in jobs {
                if Task.isCancelled { break }
                downloading = offer.id
                var result: Result<(Data, TrainerSetFile), Error>
                if !self.offers.contains(offer) {
                    // gone from the catalogs before its turn, its link forgotten perhaps: nothing is asked for
                    result = .failure(Failure.gone)
                } else {
                    do {
                        try Task.checkCancellation()
                        result = .success(try await Self.receive(offer.entry, from: url, session: session))
                    } catch {
                        result = .failure(error)
                    }
                }
                if Task.isCancelled { break }
                // a catalog read again meanwhile, or being read, may no longer hold it
                if case .success = result, reading || !self.offers.contains(offer) { result = .failure(Failure.gone) }
                if let line = take(offer, result) { said.append(line) }
                queued.remove(offer.id)
            }
            // Only one download at a time, and none starts before this one has stopped: the slot is still its own.
            current = nil
            downloading = nil
            queued = []
            guard !Task.isCancelled else { return }
            done(said)
        }
    }

    /// Stops the downloads under way, and the set that is coming is not taken; a link just opened brings no more sets.
    /// Settings calls it when it closes, so that a set never changes under a study session or after the learner has left
    /// the list. The downloads keep their slot until their work has stopped.
    /// `arrivalsUpTo`: only the links opened up to that number are dropped, those of the Settings that closed; a link
    /// opened while it was closing waits for Settings to open again.
    func cancelDownloads(arrivalsUpTo last: Int? = nil) {
        current?.cancel()
        arrivals.removeAll { $0.number <= last ?? .max }
    }

    /// Stops everything that goes to the network, the readings of the catalogs too, and begins nothing new until
    /// `resume`: the app left the foreground. The app calls both, whether Settings is open or not.
    func pause() {
        paused = true
        cancelDownloads()
        readTask?.cancel()
    }

    func resume() {
        paused = false
    }

    private static func failure(_ error: Error) -> Failure {
        if let failure = error as? Failure { return failure }
        if case TrainerCatalogError.newerFormat = error { return .newerFormat }
        if error is TrainerCatalogError { return .damaged }
        return .network
    }

    // Off the main thread: @concurrent, these run on the pool of the concurrency runtime.

    /// Each catalog, all at once: without a network each would wait for its own answer.
    @concurrent nonisolated private static func readAll(_ addresses: [URL], session: URLSession) async -> [Result<TrainerCatalog, Error>] {
        await withTaskGroup(of: (Int, Result<TrainerCatalog, Error>).self) { group in
            for (index, url) in addresses.enumerated() {
                group.addTask {
                    do {
                        return (index, .success(try await readCatalog(at: url, session: session)))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }
            var results = [Result<TrainerCatalog, Error>](repeating: .failure(Failure.network), count: addresses.count)
            for await (index, result) in group { results[index] = result }
            return results
        }
    }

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
        guard let http = response as? HTTPURLResponse else { throw Failure.network }
        if http.statusCode == 404 || http.statusCode == 410 { throw Failure.missing }
        guard http.statusCode == 200 else { throw Failure.network }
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

/// Refuses every redirect: the catalogs and the sets lie at the addresses the app knows, and nowhere else.
private final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = NoRedirects()

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}

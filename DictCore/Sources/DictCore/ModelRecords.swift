import Foundation

/// A download the app began, kept on the phone until what it began is settled. The system downloads the weights on
/// while the app is not running; when the app starts again, the download is finished as in one run: the model is
/// chosen, unless another one was, and the models agreed for it are deleted once it answers, or the model chosen
/// before comes back when it does not.
public struct PendingDownload: Codable, Sendable {
    /// The open models the learner agreed to delete for the download.
    public var agreed: [ModelChoice]
    /// The model chosen when the download began.
    public var previous: ModelChoice
    /// No other model was chosen since the download began: the model is chosen when it ends.
    public var choose: Bool
    /// The files are there and the model was chosen; its first answer settles the rest.
    public var settling = false
    /// At a launch nothing of it was under way and its files were not complete. The system may still hand over the
    /// end of its download in that run; at the next launch the record goes.
    public var foundIdle = false
    /// The commit of the model's repository the download is of: the one the app loaded when it began. Nil in a
    /// record a build before 26 December 2026 kept. Only a record of the commit the app loads now may choose its model
    /// and have others deleted (`takenUp`).
    public var commit: String?

    public init(agreed: [ModelChoice], previous: ModelChoice, choose: Bool, commit: String?) {
        self.agreed = agreed; self.previous = previous; self.choose = choose; self.commit = commit
    }

    /// A record of an earlier form chooses nothing and settles nothing.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        agreed = try c.decodeIfPresent([ModelChoice].self, forKey: .agreed) ?? []
        previous = try c.decode(ModelChoice.self, forKey: .previous)
        choose = try c.decodeIfPresent(Bool.self, forKey: .choose) ?? false
        settling = try c.decodeIfPresent(Bool.self, forKey: .settling) ?? false
        foundIdle = try c.decodeIfPresent(Bool.self, forKey: .foundIdle) ?? false
        commit = try c.decodeIfPresent(String.self, forKey: .commit)
    }

    /// The record as a launch takes it up for the commit the app loads now (`pin`). A record of that commit stands as
    /// it is. Any other one, of another commit or of none, loses what it could decide: it chooses no model and has no
    /// model deleted. It stays, so that its download shows on its row and goes on, and so that the model chosen before
    /// can come back when a model chosen already does not answer.
    ///
    /// These records named the model alone, and a download of another commit could choose the model and delete the
    /// models agreed for it once the new commit happened to be on the phone in full (the review of 26 December 2026).
    /// The first answer to that guessed the commit of an unnamed record from what was on the phone, and could guess
    /// wrong, and differently by the moment a download ended (the second review of that day). Nothing is guessed now.
    public func takenUp(pin: String?) -> PendingDownload {
        guard commit != pin else { return self }
        var record = self
        record.agreed = []
        record.choose = false
        record.commit = pin
        return record
    }
}

/// The learner's answer to the question of a download: the other models to delete for it and the ones to keep.
/// Continue on a download that stopped goes on with it and does not ask again. It is an answer about a download of one
/// commit (`commit`, as in `PendingDownload`).
public struct DownloadAnswer: Codable, Equatable, Sendable {
    public var replacing: [ModelChoice]
    public var keeping: [ModelChoice]
    public var commit: String?

    public init(replacing: [ModelChoice], keeping: [ModelChoice], commit: String?) {
        self.replacing = replacing; self.keeping = keeping; self.commit = commit
    }

    /// Whether the answer still says what becomes of each of `others`, for a download of the commit the app loads now
    /// (`pin`). An answer of another commit, or of none, covers nothing: Continue asks again.
    public func covers(_ others: [ModelChoice], pin: String?) -> Bool {
        commit == pin && Set(others).isSubset(of: Set(replacing + keeping))
    }
}

/// What went wrong with an operation on a model, as the app tells the learner. The system's own text of an error is
/// English whatever the interface and names no step a learner can take; it reached the model's row and the feed
/// through the notes of failed loads, downloads and first answers (the review of 26 December 2026). The text goes to
/// the model log, and the screen gets one of these messages.
public enum ModelIssue: Equatable, Sendable {
    case memory(neededGB: Double, availableGB: Double)
    case space(neededGB: Double, freeGB: Double)
    /// The system says that there is no connection to the internet.
    case offline
    /// The server was not found or did not answer, or the connection to it was lost: that happens with a working
    /// connection to the internet too, so the app does not say there is none (the second review of 26 December 2026).
    case unreachable
    /// The download ended, and part of the model is still missing.
    case incomplete
    case other

    public init(_ error: Error) {
        if let e = error as? ModelProvider.NotEnoughMemory {
            self = .memory(neededGB: e.neededGB, availableGB: e.availableGB)
        } else if let e = error as? ModelProvider.NotEnoughSpace {
            self = .space(neededGB: e.neededGB, freeGB: e.freeGB)
        } else if error is ModelProvider.Incomplete {
            self = .incomplete
        } else {
            self = Self.connection(error) ?? .other
        }
    }

    public enum Operation: Sendable {
        case load, download, delete, firstAnswer
    }

    /// The whole sentence for the model's row or the feed.
    public func message(_ operation: Operation, _ lang: ExplainLang) -> String {
        let ru = lang == .ru
        switch (operation, self) {
        case (.load, .memory(let needed, let available)), (.download, .memory(let needed, let available)):
            let text = ModelProvider.NotEnoughMemory(neededGB: needed, availableGB: available).message(lang)
            return operation == .load ? text : (ru ? "Загрузка не удалась: " : "Download failed: ") + text
        case (.load, .space(let needed, let free)), (.download, .space(let needed, let free)):
            let text = ModelProvider.NotEnoughSpace(neededGB: needed, freeGB: free).message(lang)
            return operation == .load ? text : (ru ? "Загрузка не удалась: " : "Download failed: ") + text
        case (.download, .offline):
            return ru ? "Загрузка не удалась: нет соединения с интернетом." : "Download failed: no internet connection."
        case (.download, .unreachable):
            return ru ? "Не удалось связаться с сервером загрузки. Попробуйте ещё раз." : "Couldn't reach the download server. Try again."
        case (.download, .incomplete):
            return ru ? "Загрузка не закончилась: модель скачалась не целиком. Проверьте интернет и попробуйте снова."
                      : "The download did not finish: part of the model is missing. Check the internet and try again."
        case (.download, .other):
            return ru ? "Загрузка не удалась. Попробуйте ещё раз." : "The download failed. Try again."
        case (.load, _):
            return ru ? "Не удалось загрузить модель." : "The model could not be loaded."
        case (.delete, _):
            return ru ? "Не удалось удалить модель." : "The model could not be deleted."
        case (.firstAnswer, _):
            return ru ? "Модель загрузилась, но не ответила." : "The model loaded but did not answer."
        }
    }

    /// What an error says of the connection, itself or in what it wraps; nil when it is about something else.
    static func connection(_ error: Error) -> ModelIssue? {
        let offline: Set<Int> = [NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff]
        let unreachable: Set<Int> = [NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed, NSURLErrorCannotConnectToHost,
                                     NSURLErrorNetworkConnectionLost]
        var next: NSError? = error as NSError
        for _ in 0..<5 {
            guard let e = next else { return nil }
            if e.domain == NSURLErrorDomain, offline.contains(e.code) { return .offline }
            if e.domain == NSURLErrorDomain, unreachable.contains(e.code) { return .unreachable }
            next = e.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return nil
    }
}

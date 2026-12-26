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
    /// The commit of the model's repository the download is of: the one the app loaded when it began. A record of
    /// another commit than the app loads now is about files the app no longer takes, so what was agreed for it is
    /// void (`RecordStanding`). Nil in a record a build before 26 December 2026 kept.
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

    /// The record as a launch takes it up; nil when it goes. A record of another commit goes: nothing is chosen and
    /// nothing deleted for a download of files the app does not load. One whose model was chosen already and waits for
    /// its first answer stays without its agreement, so that the model chosen before can still come back when the
    /// model does not answer.
    public func takenUp(_ standing: RecordStanding, pin: String?) -> PendingDownload? {
        var record = self
        switch standing {
        case .current: return record
        case .currentUnmarked:
            record.commit = pin
            return record
        case .void:
            guard settling else { return nil }
            record.agreed = []
            record.commit = pin
            return record
        }
    }
}

/// The learner's answer to the question of a download: the other models to delete for it and the ones to keep.
/// Continue on a download that stopped goes on with it and does not ask again. It is an answer about a download of one
/// commit (`commit`, as in `PendingDownload`): for a download of another commit the question is asked again.
public struct DownloadAnswer: Codable, Equatable, Sendable {
    public var replacing: [ModelChoice]
    public var keeping: [ModelChoice]
    public var commit: String?

    public init(replacing: [ModelChoice], keeping: [ModelChoice], commit: String?) {
        self.replacing = replacing; self.keeping = keeping; self.commit = commit
    }

    /// The answer as a launch takes it up; nil when it goes, and Continue asks again.
    public func takenUp(_ standing: RecordStanding, pin: String?) -> DownloadAnswer? {
        var answer = self
        switch standing {
        case .current: return answer
        case .currentUnmarked:
            answer.commit = pin
            return answer
        case .void: return nil
        }
    }
}

/// What is on the phone of a model's downloads, for a record that an earlier build kept without its commit.
public struct DownloadEvidence: Equatable, Sendable {
    /// A download of the commit the app loads is with the system, or a pause of one is kept.
    public var underWay = false
    /// The snapshot folder of that commit holds a file of it.
    public var pinnedSnapshot = false
    /// A snapshot folder of another commit is there.
    public var otherSnapshots = false
    /// A download of another commit, or what one kept, was met in this run and retired.
    public var retired = false

    public init(underWay: Bool = false, pinnedSnapshot: Bool = false, otherSnapshots: Bool = false, retired: Bool = false) {
        self.underWay = underWay; self.pinnedSnapshot = pinnedSnapshot; self.otherSnapshots = otherSnapshots; self.retired = retired
    }
}

/// Whether what the app kept about a download of a model (`PendingDownload`, `DownloadAnswer`) is about the commit
/// the app loads now. The downloads themselves were held to their commit, but these records named the model alone:
/// a download of another commit, retired by the new build, could still choose the model and delete the models agreed
/// for it, once the new commit happened to be on the phone in full (the review of 26 December 2026).
public enum RecordStanding: Equatable, Sendable {
    case current
    /// Kept without its commit, and what is on the phone shows that it is of today's commit: it stands, and gets the
    /// commit written into it.
    case currentUnmarked
    case void

    /// A record with its commit stands when that is the commit the app loads (`pin`). One without stands only on
    /// evidence: a download or a pause of today's commit is there, or the snapshot folder of today's commit holds
    /// files and no other commit has a folder, so the files the download left can only be of today's commit. Not when
    /// a download of another commit was just retired with nothing of today's under way: the record was its.
    public init(recorded: String?, pin: String?, evidence: DownloadEvidence) {
        guard let pin else { self = .void; return }
        if let recorded {
            self = recorded == pin ? .current : .void
        } else if evidence.underWay {
            self = .currentUnmarked
        } else if evidence.retired {
            self = .void
        } else {
            self = evidence.pinnedSnapshot && !evidence.otherSnapshots ? .currentUnmarked : .void
        }
    }
}

/// What went wrong with an operation on a model, as the app tells the learner. The system's own text of an error is
/// English whatever the interface and names no step a learner can take; it reached the model's row and the feed
/// through the notes of failed loads, downloads and first answers (the review of 26 December 2026). The text goes to
/// the model log, and the screen gets one of these messages.
public enum ModelIssue: Equatable, Sendable {
    case memory(neededGB: Double, availableGB: Double)
    case space(neededGB: Double, freeGB: Double)
    /// No connection to the server.
    case offline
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
            self = Self.isOffline(error) ? .offline : .other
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

    /// Whether an error says that the server could not be reached, itself or in what it wraps.
    static func isOffline(_ error: Error) -> Bool {
        let codes: Set<Int> = [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorCannotFindHost,
                               NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed, NSURLErrorDataNotAllowed,
                               NSURLErrorInternationalRoamingOff]
        var next: NSError? = error as NSError
        for _ in 0..<5 {
            guard let e = next else { return false }
            if e.domain == NSURLErrorDomain, codes.contains(e.code) { return true }
            next = e.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }
}

import Foundation
import os
import FoundationModels
import HuggingFace
import MLX
import MLXFoundationModels
import MLXHuggingFace
import MLXLLM
import MLXLMCommon
import Tokenizers

/// Which on-device model answers. `none` is approach B: instant dictionary search without a model.
public enum ModelChoice: String, CaseIterable, Sendable, Codable, Identifiable {
    case gemma4_e2b
    case gemma4_e4b
    case qwen3_4b
    case qwen35_2b
    case apple
    case none

    public var id: String { rawValue }

    /// Models from best to worst answer quality, as measured on 11 December 2026 on translating phrases and answering
    /// questions about words (points out of 84): Gemma 4 E4B 74, Gemma 4 E2B 63, Qwen 3 4B 54, Apple 50, Qwen 3.5 2B 39.
    /// "No model" comes last. Settings lists the models in this order.
    public static let byQuality: [ModelChoice] = [.gemma4_e4b, .gemma4_e2b, .qwen3_4b, .apple, .qwen35_2b, .none]

    public var displayName: String {
        switch self {
        case .apple: return "Apple Intelligence"
        case .qwen35_2b: return "Qwen 3.5 2B"
        case .qwen3_4b: return "Qwen 3 4B"
        case .gemma4_e2b: return "Gemma 4 E2B"
        case .gemma4_e4b: return "Gemma 4 E4B"
        case .none: return "Без модели"
        }
    }

    /// Download size in GB; nil when nothing is downloaded by the app.
    public var downloadGB: Double? {
        switch self {
        case .qwen35_2b: return 1.8
        case .qwen3_4b: return 2.3
        case .gemma4_e2b: return 3.6
        case .gemma4_e4b: return 5.2
        case .apple, .none: return nil
        }
    }

    public var isMLX: Bool { downloadGB != nil }

    /// The model surely cannot run here: its files, which are loaded into memory whole, are larger than all the memory
    /// iOS gives the app (`ModelProvider.memoryLimitBytes`). Such a model is not offered. One that may fit is, and
    /// loading it refuses when it does not (the owner, 18 December 2026).
    public func surelyTooBig(forLimit limit: Double?) -> Bool {
        guard let gb = downloadGB, let limit else { return false }
        return gb * 1_000_000_000 > limit
    }

    /// Short note shown under the model name in settings (Russian, English).
    public var note: (ru: String, en: String)? {
        switch self {
        case .gemma4_e2b: return ("рекомендуется: быстрая, хорошо знает немецкую грамматику", "recommended: fast, good German grammar")
        case .gemma4_e4b: return ("самая точная, но большая: может не поместиться в память", "most accurate but large: may not fit in memory")
        case .qwen3_4b: return ("точно находит слова, но медленнее и слабее в пояснениях", "finds words accurately, but slower and weaker at explanations")
        case .qwen35_2b: return ("самая лёгкая, чаще ошибается", "lightest, makes more mistakes")
        case .apple: return ("встроена в iOS, скачивать не нужно", "built into iOS, no download")
        case .none: return nil
        }
    }

    /// The commit of the model's repository that the app downloads and loads. The library's registry names only the
    /// repository, and its branch "main" would give a learner whatever the repository holds that day: a model the app
    /// was never checked with. These are the commits "main" named on 26 December 2026, unchanged since July 2026; the
    /// models on the Mac and on the owner's phone came from them, so pinning them downloads nothing again.
    public var commit: String? {
        switch self {
        case .qwen35_2b: return "674aaa7240b91e8012fcad5d791b7dfe5ba90207"
        case .qwen3_4b: return "4dcb3d101c2a062e5c1d4bb173588c54ea6c4d25"
        case .gemma4_e2b: return "238767527555cb75a05732a84dff5d6ba0dd6809"
        case .gemma4_e4b: return "475b9088d29754a3379866cf5aeb6b41acd313c2"
        case .apple, .none: return nil
        }
    }

    /// The library's configuration of the model, at its commit (`commit`).
    var mlxConfiguration: ModelConfiguration? {
        let registered: ModelConfiguration
        switch self {
        case .qwen35_2b: registered = LLMRegistry.qwen3_5_2b_4bit
        case .qwen3_4b: registered = LLMRegistry.qwen3_4b_4bit
        case .gemma4_e2b: registered = LLMRegistry.gemma4_e2b_it_4bit
        case .gemma4_e4b: registered = LLMRegistry.gemma4_e4b_it_4bit
        case .apple, .none: return nil
        }
        guard let commit, case .id(let repo, _) = registered.id else { return nil }
        var pinned = registered
        pinned.id = .id(repo, revision: commit)
        return pinned
    }

    /// The revision the library's configuration names: the self-check holds it to `commit`.
    public var configuredRevision: String? {
        guard case .id(_, let revision)? = mlxConfiguration?.id else { return nil }
        return revision
    }
}

public enum ModelStatus: Sendable, Equatable {
    case ready
    case needsDownload
    case downloading(Double)
    case unavailable(String)
    case notNeeded
}

/// Why a model cannot be used, as `ModelProvider.status` says it: in Russian, which is also the key, and in English.
/// The app shows it in the language of its interface (`text`): the English interface showed the Russian (Astra's design
/// review, 25 December 2026).
public enum ModelReason {
    public static let deviceNotEligible = "Устройство не поддерживает Apple Intelligence"
    public static let appleIntelligenceOff = "Apple Intelligence выключен в Настройках"
    public static let appleModelNotReady = "Модель Apple ещё загружается системой"
    public static let appleUnavailable = "Модель Apple недоступна"
    public static let simulator = "Открытые модели не работают в симуляторе"
    public static let unknownModel = "Неизвестная модель"
    public static let deviceNotCapable = "Устройство не поддерживает эту модель"

    static let english: [String: String] = [
        deviceNotEligible: "This device does not support Apple Intelligence",
        appleIntelligenceOff: "Apple Intelligence is off in Settings",
        appleModelNotReady: "The system is still downloading the Apple model",
        appleUnavailable: "The Apple model is not available",
        simulator: "Open models do not work in the simulator",
        unknownModel: "Unknown model",
        deviceNotCapable: "This device does not support this model",
    ]

    /// The reason in the language of the interface. A reason the app wrote itself is already in it, and stays.
    public static func text(_ why: String, _ lang: ExplainLang) -> String {
        lang == .en ? english[why] ?? why : why
    }
}

/// How a model's answer failed, as the feed says it: Apple's model declined the question, or the model could not
/// answer. The system's own text of the error tells a learner nothing to act on and is English whatever the interface;
/// it goes to the model log.
public enum AnswerFailure: Equatable, Sendable {
    /// Apple's model declined: its safety filter stopped the question or the answer.
    case declined
    /// Any other failure.
    case failed

    /// `choice` is the model that was asked, which the app notes when the answer begins: the model chosen in Settings
    /// can be another by the time the failure arrives.
    public init(_ error: Error, from choice: ModelChoice) {
        self = choice == .apple && Self.isDeclined(error) ? .declined : .failed
    }

    /// Whether an error of Apple's model says that it declined: the two errors the system has for that on iOS 27. An
    /// error of the filter's own domain, `com.apple.SensitiveContentAnalysisML`, does not: the filter failed (in the
    /// simulator, which lacks the filter's model, every question ends in its error 15), and that is no answer to the
    /// question. Until 26 December 2026 it read as a refusal (the review of that day).
    public static func isDeclined(_ error: Error) -> Bool {
        guard let error = error as? LanguageModelError else { return false }
        switch error {
        case .guardrailViolation, .refusal: return true
        default: return false
        }
    }

    /// What the block of the answer shows. A refusal takes the place of what the model had written: the filter
    /// stopped that text, and it must not stay on the screen with the refusal under it. Any other failure goes under
    /// the part of the answer that came.
    public func shown(partial: String, message: String) -> String {
        switch self {
        case .declined: return message
        case .failed: return partial + (partial.isEmpty ? "" : "\n") + message
        }
    }

    /// Reads a model's answer to its end, for the block of the feed that shows it: `onText` gets the answer as it
    /// grows, and the result says how it ended. `asked` is the model that was asked, noted when the answer began: the
    /// failure and its record are about that model, not the one chosen since. A failure of an answer that was stopped
    /// is not shown: the answer stays as far as it got, as after any stop. The system's own text of an error goes to
    /// the model log; `message` gives the words of the feed. Here, not in the app, so that the self-check can try the
    /// rules (the review of 26 December 2026).
    public static func read(_ stream: AsyncThrowingStream<String, Error>, from asked: ModelChoice,
                            isolation: isolated (any Actor)? = #isolation, message: (AnswerFailure) -> String,
                            onText: (String) -> Void) async -> AnswerEnd {
        var text = ""
        do {
            for try await snapshot in stream {
                text = snapshot
                onText(snapshot)
            }
            return AnswerEnd(text: text, completed: true, failure: nil)
        } catch is CancellationError {
            return AnswerEnd(text: text, completed: false, failure: nil)
        } catch {
            guard !Task.isCancelled else { return AnswerEnd(text: text, completed: false, failure: nil) }
            ModelLog.note("answer \(asked.rawValue): failed, \(type(of: error)): \(ModelLog.clean(error.localizedDescription))")
            let failure = AnswerFailure(error, from: asked)
            return AnswerEnd(text: failure.shown(partial: text, message: message(failure)), completed: false, failure: failure)
        }
    }
}

/// How a model's answer ended (`AnswerFailure.read`).
public struct AnswerEnd: Sendable, Equatable {
    /// What the block shows: the answer as far as it got, or what a failure leaves of it (`AnswerFailure.shown`).
    public let text: String
    /// The answer came to its end by itself. One that was stopped can end so too: the caller asks whether it was.
    public let completed: Bool
    /// The failure the block shows. Nil when the answer ended by itself, was stopped, or failed after it was stopped.
    public let failure: AnswerFailure?
}

/// Creates and tracks the on-device language models behind one interface.
public final class ModelProvider: @unchecked Sendable {
    public static let shared = ModelProvider()
    private let lock = NSLock()
    private var mlxModels: [ModelChoice: MLXLanguageModel] = [:]
    /// The open models that passed the memory check and loaded since they were last unloaded. Preparing one of them
    /// again checks nothing: its own memory would count as taken. The library unloads a model only when asked.
    private var loaded: Set<ModelChoice> = []
    /// Raised for a model each time it is unloaded, so that a load that was under way then does not count as loaded.
    private var unloads: [ModelChoice: Int] = [:]

    public static var isSimulator: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    /// The model, built as the library's macro `#huggingFaceLanguageModel` builds it, but for the place of its files
    /// and for where loading takes them from. The macro looks for the files under the commit the cache's branch "main"
    /// names, and the cache writes that branch only for a download by branch: a model downloaded at its commit
    /// (`ModelChoice.commit`) would stay "not downloaded" for ever. Here the place is the snapshot of that very commit.
    /// And the macro loads through the library's downloader, which asks the server for the list of the repository
    /// whenever its own notes on the commit are missing: here loading reads the snapshot folder and nothing else
    /// (`SnapshotOnDisk`).
    private func mlx(_ choice: ModelChoice) -> MLXLanguageModel? {
        guard let cfg = choice.mlxConfiguration, let manifest = choice.manifest else { return nil }
        lock.lock(); defer { lock.unlock() }
        if let m = mlxModels[choice] { return m }
        let m = MLXLanguageModel(
            configuration: cfg,
            capabilities: [.guidedGeneration, .toolCalling],
            weightsLocation: { id in Self.snapshotFolder(forModelID: id, commit: manifest.commit) },
            load: { configuration, progress in
                try await loadModelContainer(from: SnapshotOnDisk(manifest: manifest), using: #huggingFaceTokenizerLoader(),
                                             configuration: configuration, progress: progress)
            })
        mlxModels[choice] = m
        return m
    }

    /// Where loading takes the files of an open model from: the snapshot folder of its commit, once it holds every
    /// file of its list, and never the network. Downloading is the app's own step (`fetch`), which the learner begins;
    /// a model that is ready loads with the phone offline, and one that is not complete does not load at all. Until
    /// 26 December 2026 loading went through the library's downloader, which asked the server for the file list of the
    /// repository when its notes on the commit were missing, and fetched any file of its patterns that the folder
    /// lacked (the second review of that day).
    struct SnapshotOnDisk: MLXLMCommon.Downloader {
        let manifest: SnapshotManifest
        var cacheRoot: URL?

        func download(id: String, revision: String?, matching patterns: [String], useLatest: Bool,
                      progressHandler: @Sendable @escaping (Progress) -> Void) async throws -> URL {
            guard id == manifest.repo, revision == manifest.commit, let folder = manifest.folder(in: cacheRoot),
                  manifest.isWhole(in: folder) else { throw Incomplete() }
            return folder
        }
    }

    /// The folders loading reads the model and its tokenizer from, as the library resolves them for the model's
    /// configuration (`MLXLMCommon.resolve`, the step of loading that goes to a downloader). For the self-check, with
    /// its own download folder.
    public static func foldersForLoading(_ choice: ModelChoice, cacheRoot: URL? = nil) async throws -> (model: URL, tokenizer: URL) {
        guard let cfg = choice.mlxConfiguration, let manifest = choice.manifest else { throw Incomplete() }
        let resolved = try await resolve(configuration: cfg, from: SnapshotOnDisk(manifest: manifest, cacheRoot: cacheRoot),
                                         useLatest: false, progressHandler: { _ in })
        return (resolved.modelDirectory, resolved.tokenizerDirectory)
    }

    /// The snapshot folder of a model's repository at a commit, in the default download folder (or `cacheRoot`, for
    /// the self-check). Where the identifier is no repository or the commit no safe folder name, the download folder
    /// itself, as the macro answers then: no `config.json` lies there, so the model counts as not downloaded.
    public static func snapshotFolder(forModelID id: String, commit: String, cacheRoot: URL? = nil) -> URL {
        let cache = cacheRoot.map { HuggingFace.HubCache(cacheDirectory: $0) } ?? HuggingFace.HubCache.default
        guard let repo = HuggingFace.Repo.ID(rawValue: id),
              let folder = try? cache.snapshotPath(repo: repo, kind: .model, commitHash: commit) else {
            return cache.cacheDirectory
        }
        return folder
    }

    /// Whether this device can run Apple Intelligence at all. It may still be switched off or be loading.
    public static var appleIntelligenceSupported: Bool {
        if case .unavailable(.deviceNotEligible) = SystemLanguageModel.default.availability { return false }
        return true
    }

    public func languageModel(for choice: ModelChoice) -> (any FoundationModels.LanguageModel)? {
        switch choice {
        case .none: return nil
        case .apple: return SystemLanguageModel.default
        default: return Self.isSimulator ? nil : mlx(choice)
        }
    }

    public func status(of choice: ModelChoice) async -> ModelStatus {
        switch choice {
        case .none:
            return .notNeeded
        case .apple:
            switch SystemLanguageModel.default.availability {
            case .available: return .ready
            case .unavailable(.deviceNotEligible): return .unavailable(ModelReason.deviceNotEligible)
            case .unavailable(.appleIntelligenceNotEnabled): return .unavailable(ModelReason.appleIntelligenceOff)
            case .unavailable(.modelNotReady): return .unavailable(ModelReason.appleModelNotReady)
            case .unavailable: return .unavailable(ModelReason.appleUnavailable)
            }
        default:
            if Self.isSimulator { return .unavailable(ModelReason.simulator) }
            guard let m = mlx(choice) else { return .unavailable(ModelReason.unknownModel) }
            let stored = isStoredInFull(choice)
            switch await m.availability {
            case .available:
                // The library takes a model for present as soon as `config.json` is there, and a download that was cut
                // short leaves that file behind.
                return stored ? .ready : .needsDownload
            case .downloading:
                // The library says "downloading" also while it loads a model that is already on the device.
                return stored ? .ready : .downloading(await downloadFraction(of: choice) ?? 0)
            // A failed download is reported by the app when it fails. Afterwards the model is simply not downloaded,
            // and that status is the one that offers the Download button again.
            case .unavailable(.modelNotDownloaded), .unavailable(.downloadFailed): return .needsDownload
            case .unavailable(.deviceNotCapable): return .unavailable(ModelReason.deviceNotCapable)
            }
        }
    }

    public func downloadFraction(of choice: ModelChoice) async -> Double? {
        guard let m = mlx(choice) else { return nil }
        let id = m.modelID
        return await MainActor.run { MLXDownloadProgress.shared.download(forModelID: id)?.fractionCompleted }
    }

    /// What `prepare` did.
    public enum Preparation: Sendable {
        /// It loaded the model now.
        case loaded
        /// The model was loaded already, or there is nothing to load (Apple's model, the simulator).
        case wasLoaded
        /// The model was unloaded while it loaded: it does not count as loaded, and a newer operation settles.
        case unloadedMeanwhile
    }

    /// Loads an open model that is on the device in full, after the memory check. It downloads nothing and needs no
    /// network and no free space (`SnapshotOnDisk`): a model that is not complete fails to load (`Incomplete`).
    public func prepare(_ choice: ModelChoice) async throws -> Preparation {
        guard let m = mlx(choice), !Self.isSimulator else { return .wasLoaded }
        let generation: Int? = lock.withLock { loaded.contains(choice) ? nil : unloads[choice, default: 0] }
        guard let generation else { return .wasLoaded }
        try Self.checkMemory(for: choice)
        try await m.preload()
        return lock.withLock {
            guard unloads[choice, default: 0] == generation else { return .unloadedMeanwhile }
            loaded.insert(choice)
            return .loaded
        }
    }

    /// The checks before a download, run while nothing else loads. The open models loaded now are unloaded first, so
    /// that the memory check counts their memory as free: with Gemma 4 E2B loaded, Gemma 4 E4B was refused although it
    /// fits once E2B is gone. `makingRoom` runs after the memory check and before the space check: it deletes the
    /// models the learner agreed to delete before the download, so they go only for a model that can run on the phone.
    public func checkDownload(_ choice: ModelChoice, makingRoom: (@Sendable () async throws -> Void)? = nil) async throws {
        guard choice.mlxConfiguration != nil, !Self.isSimulator else { return }
        await unloadAll()
        try Self.checkMemory(for: choice)
        try await makingRoom?()
        // What is in place, and what a stopped download kept of the weights, is on the phone already: the download
        // goes on from it.
        try Self.checkSpace(for: choice, fetched: resumableBytes(of: choice))
    }

    /// Downloads the files of an open model without loading it into memory, after `checkDownload`; the model is loaded
    /// when it is chosen (`prepare`). The files are the ones the library's own loader fetches, into the same folder.
    /// The download takes no memory. Needs the network.
    ///
    /// The small files (settings, tokenizer: a few megabytes) come through the library, in the foreground. The weights
    /// come through the system's background downloads (`ModelDownloads`), which go on with the screen locked and the
    /// app in the background (19 December 2026). All of them are files of the model's commit, and the list of its
    /// snapshot (`SnapshotManifest`) says which: the download ends only when the snapshot holds every file of the
    /// list, so it cannot end in a model the app then calls not downloaded.
    ///
    /// What is in place is not fetched again. A model whose weights are whole and that lacks a small file gets that
    /// file and nothing else: the row of such a model says "not downloaded in full" with nearly all of it there, and
    /// Continue costs a few megabytes, not the weights again.
    ///
    /// `smallFilesOnly` forbids the download of weights: where they are not whole the fetch fails instead. The
    /// self-check `dicteval --check-fetch` runs so, and cannot download weights whatever the folder looks like.
    public func fetch(_ choice: ModelChoice, smallFilesOnly: Bool = false, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let manifest = choice.manifest, !Self.isSimulator, let repo = HuggingFace.Repo.ID(rawValue: manifest.repo) else { return }
        let hub = HuggingFace.HubClient.default
        ModelLog.note("fetch \(choice.rawValue): the small files")
        let snapshot = try await Self.fetchSmallFiles(manifest, repo: repo, through: hub) { progress(Self.smallFilesShare * $0) }
        let jobs = try await Self.weightsToFetch(manifest, in: snapshot, smallFilesOnly: smallFilesOnly) {
            // The list of the repository gives the name the library stores each file under.
            try await hub.listFiles(in: repo, revision: manifest.commit, recursive: true)
        }
        ModelLog.note("fetch \(choice.rawValue): commit \(manifest.commit), weights to fetch \(jobs.map(\.path)), \(jobs.reduce(0) { $0 + $1.size }) bytes")
        try await downloadWeights(jobs, progress: progress)
        guard manifest.isWhole(in: snapshot) else {
            ModelLog.note("fetch \(choice.rawValue): ended, and the snapshot lacks \(manifest.lacking(in: snapshot).map(\.name))")
            throw Incomplete()
        }
    }

    /// The first part of `fetch`: the small files of a commit, through the library, into the snapshot folder of the
    /// commit, which it returns. `Incomplete` when that folder still lacks one of them afterwards. `hub` is the
    /// library's client and `cacheRoot` nil but in the self-check, which passes a client answered from memory over a
    /// made-up folder, so that the library's own steps run there without the network.
    public static func fetchSmallFiles(_ manifest: SnapshotManifest, repo: HuggingFace.Repo.ID, through hub: HuggingFace.HubClient,
                                       cacheRoot: URL? = nil, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        if let folder = manifest.folder(in: cacheRoot) { manifest.removeBrokenSmallFiles(in: folder) }
        let snapshot = try await hub.downloadSnapshot(of: repo, revision: manifest.commit, matching: smallFilePatterns) { p in
            progress(p.fractionCompleted)
        }
        try Task.checkCancellation()
        let lacking = manifest.smallFiles.filter { !manifest.holds($0, in: snapshot) }
        // Without a connection the library ends without an error when part of the files was there before.
        guard snapshot.lastPathComponent == manifest.commit, lacking.isEmpty else {
            ModelLog.note("fetch \(manifest.repo): the small files are not complete, lacking \(lacking.map(\.name))")
            throw Incomplete()
        }
        return snapshot
    }

    /// A download ended and the snapshot still lacks files of its list. The app says so in its own words
    /// (`ModelIssue.incomplete`).
    public struct Incomplete: Error {
        public init() {}
    }

    /// The rest of a download that the system went on with while the app was not running: its weights, joined where
    /// they are under way. Needs no network for the small files, which came before the weights. Only a download of
    /// the model's commit is under way for the app: one of another commit is retired, not joined (`ModelDownloads`).
    public func fetchUnderWay(_ choice: ModelChoice, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let id = repoID(of: choice) else { return }
        let jobs = await ModelDownloads.shared.jobsUnderWay(repo: id)
        ModelLog.note("fetch \(choice.rawValue): joining \(jobs.map(\.path))")
        // Joined, never begun: one that ended meanwhile is not begun anew without a word.
        try await downloadWeights(jobs, joining: true, progress: progress)
    }

    private func downloadWeights(_ jobs: [ModelDownloads.Job], joining: Bool = false,
                                 progress: @escaping @Sendable (Double) -> Void) async throws {
        let total = Double(max(jobs.reduce(0) { $0 + $1.size }, 1))
        var before: Int64 = 0
        for job in jobs {
            try Task.checkCancellation()
            let done = before
            try await ModelDownloads.shared.download(job, joining: joining) { bytes in
                progress(Self.smallFilesShare + (1 - Self.smallFilesShare) * min(Double(done + bytes) / total, 1))
            }
            before += job.size
        }
    }

    /// The files the library's loader takes but the weights (`modelDownloadPatterns` of MLXLMCommon, less
    /// `*.safetensors`), and the share of the progress bar they get.
    public static let smallFilePatterns = ["*.json", "*.jinja"]
    static let smallFilesShare = 0.02

    /// The downloads a fetch still has to make for a model's weights, with the snapshot folder as it is: none when
    /// the weights are whole, and the list of the repository (`entries`) is asked for only when they are not. With
    /// `smallFilesOnly` it fails then, before anything is asked.
    public static func weightsToFetch(_ manifest: SnapshotManifest, in snapshot: URL, smallFilesOnly: Bool,
                                      entries: () async throws -> [HuggingFace.Git.TreeEntry]) async throws -> [ModelDownloads.Job] {
        guard !manifest.weightsWhole(in: snapshot) else { return [] }
        guard !smallFilesOnly else { throw Incomplete() }
        return try weightJobs(manifest, entries: try await entries())
    }

    /// The downloads of a model's weights: the weight files of its list (`SnapshotManifest`), each with the etag the
    /// library names its stored copy by, which the list of the repository gives: the SHA-256 of a large file, the git
    /// hash of a small one. A repository that does not list a file, or lists it with another size than the commit's,
    /// is not the one the app was checked with, and nothing of it is downloaded.
    public static func weightJobs(_ manifest: SnapshotManifest, entries: [HuggingFace.Git.TreeEntry]) throws -> [ModelDownloads.Job] {
        try manifest.weights.sorted { $0.name < $1.name }.map { file in
            guard let entry = entries.first(where: { $0.type == .file && $0.path == file.name }), let etag = entry.lfs?.oid ?? entry.oid else {
                throw ModelDownloads.Failure("the repository does not list \(file.name)")
            }
            guard let listed = entry.effectiveSize, Int64(listed) == file.size else {
                throw ModelDownloads.Failure("the repository lists \(file.name) with \(entry.effectiveSize ?? -1) bytes, not \(file.size)")
            }
            return ModelDownloads.Job(repo: manifest.repo, commit: manifest.commit, path: file.name, etag: etag, size: file.size)
        }
    }

    /// The repository of an open model, as `mlx-community/gemma-4-e2b-it-4bit`.
    public func repoID(of choice: ModelChoice) -> String? {
        guard case .id(let id, _)? = choice.mlxConfiguration?.id else { return nil }
        return id
    }

    /// The bytes of a model's weights that stopped downloads of its commit have and can go on from (`ModelDownloads`).
    public func pausedBytes(of choice: ModelChoice) -> Int64 {
        repoID(of: choice).map { ModelDownloads.shared.pausedBytes(repo: $0) } ?? 0
    }

    /// The bytes a download of an open model goes on from: the files of its list that are in place in the snapshot of
    /// its commit (`bytesInPlace`) and what stopped downloads kept of the weights that are not (`pausedBytes`). The
    /// space a download needs is counted from them. The storage the model takes (`storedBytes`) is another number: the
    /// files of another commit take room, and deleting the model frees it, but they spare a download nothing. Until
    /// 26 December 2026 the space check counted them as fetched, and then every file in the snapshot folder, also
    /// weights cut short that the download fetches again (the reviews of that day).
    public func resumableBytes(of choice: ModelChoice) -> Int64 {
        bytesInPlace(of: choice) + pausedBytes(of: choice)
    }

    /// How many bytes the download of an open model lacks on this phone: what is still to fetch, less the free
    /// space. `fetched` are the bytes the download goes on from (`resumableBytes`). 0 when it fits, and where the
    /// system does not say (macOS, the simulator).
    public static func spaceShortfall(for choice: ModelChoice, fetched: Int64) -> Int64 {
        guard let free = freeSpaceBytes else { return 0 }
        return spaceShortfall(downloadGB: choice.downloadGB, fetched: fetched, free: free)
    }

    /// The arithmetic of `spaceShortfall(for:fetched:)`, apart so that the self-check can test it.
    public static func spaceShortfall(downloadGB: Double?, fetched: Int64, free: Int64) -> Int64 {
        guard let gb = downloadGB else { return 0 }
        return max(0, Int64(gb * 1_000_000_000) - fetched - free)
    }

    /// Free space for the app's files, in bytes; nil where the system does not say. A full phone says 0.
    static var freeSpaceBytes: Int64? {
        #if os(iOS)
        guard let free = try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        else { return nil }
        return max(0, free)
        #else
        return nil
        #endif
    }

    /// Removes what downloads cut short in earlier runs left in `directory`, the app's temporary folder. A download
    /// is written to a `CFNetworkDownload_*.tmp` file there, and when iOS ends the app in the middle the file stays:
    /// the library starts such a download over and never reads it again, and iOS clears the folder only when space
    /// runs short (on 18 December 2026 the owner's phone held 3.3 GB of them). A finished file is renamed
    /// `hf-download-<UUID>.tmp` before it moves into the model's folder, and stays too if the app ends in between.
    /// Only regular files changed before `date` go, so a download of this run is not touched. Returns the bytes freed.
    @discardableResult
    public static func removeLeftoverDownloads(in directory: URL, olderThan date: Date) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .totalFileAllocatedSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return 0 }
        var freed: Int64 = 0
        for file in files where isLeftoverDownload(file.lastPathComponent) {
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  let changed = values.contentModificationDate, changed < date,
                  (try? FileManager.default.removeItem(at: file)) != nil else { continue }
            freed += Int64(values.totalFileAllocatedSize ?? 0)
        }
        return freed
    }

    /// The names the downloads give their files: `CFNetworkDownload_<letters>.tmp` from URLSession, and
    /// `hf-download-<UUID>.tmp` from the library.
    static func isLeftoverDownload(_ name: String) -> Bool {
        guard name.hasSuffix(".tmp") else { return false }
        if name.hasPrefix("CFNetworkDownload_") { return true }
        guard name.hasPrefix("hf-download-") else { return false }
        return UUID(uuidString: String(name.dropFirst("hf-download-".count).dropLast(".tmp".count))) != nil
    }

    public struct NotEnoughSpace: LocalizedError {
        public let neededGB: Double
        public let freeGB: Double
        public func message(_ lang: ExplainLang) -> String {
            lang == .ru
                ? String(format: "Для загрузки нужно около %.1f ГБ свободного места, на телефоне свободно %.1f ГБ.", neededGB, freeGB)
                : String(format: "The download needs about %.1f GB of free space; the phone has %.1f GB free.", neededGB, freeGB)
        }
        public var errorDescription: String? { message(.ru) }
    }

    /// A download that cannot fit on the phone is refused before it starts, not after gigabytes of it.
    static func checkSpace(for choice: ModelChoice, fetched: Int64) throws {
        guard let gb = choice.downloadGB, let free = freeSpaceBytes,
              spaceShortfall(downloadGB: gb, fetched: fetched, free: free) > 0 else { return }
        throw NotEnoughSpace(neededGB: gb - Double(fetched) / 1_000_000_000, freeGB: Double(free) / 1_000_000_000)
    }

    public struct NotEnoughMemory: LocalizedError {
        public let neededGB: Double
        public let availableGB: Double
        public func message(_ lang: ExplainLang) -> String {
            lang == .ru
                ? String(format: "Модели нужно около %.1f ГБ памяти, приложению доступно %.1f ГБ. Выберите модель поменьше.", neededGB, availableGB)
                : String(format: "The model needs about %.1f GB of memory; the app has %.1f GB. Choose a smaller model.", neededGB, availableGB)
        }
        public var errorDescription: String? { message(.ru) }
    }

    /// The memory an open model needs by the estimate of 18 December 2026, in bytes: its files × 1.08 + 0.3 GB. The
    /// files are counted in decimal gigabytes, and so is the memory: until 19 December the memory was counted in
    /// binary gigabytes, and the check asked for 7% more of it than the estimate says.
    public static func memoryNeeded(downloadGB gb: Double) -> Double {
        (gb * 1.08 + 0.3) * 1_000_000_000
    }

    /// Memory the app may still use before iOS ends it, in GB; nil where the system does not say (macOS).
    public static var availableMemoryGB: Double? {
        #if os(iOS)
        return Double(os_proc_available_memory()) / 1_073_741_824
        #else
        return nil
        #endif
    }

    /// All the memory iOS lets the app hold, in bytes: what it may still take plus what it holds now. It does not
    /// change while the app runs, whatever is loaded. Nil where the system does not say (macOS, the simulator).
    public static var memoryLimitBytes: Double? {
        #if os(iOS)
        let available = os_proc_available_memory()
        guard available > 0 else { return nil }
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return Double(available) + Double(info.phys_footprint)
        #else
        return nil
        #endif
    }

    /// iOS ends an app that exceeds its memory limit, so refuse a model that cannot fit instead of crashing.
    static func checkMemory(for choice: ModelChoice) throws {
        #if os(iOS)
        guard let gb = choice.downloadGB else { return }
        // 0 means the app is at its limit already.
        let available = Double(os_proc_available_memory())
        let needed = memoryNeeded(downloadGB: gb)
        if needed > available {
            throw NotEnoughMemory(neededGB: needed / 1_000_000_000, availableGB: available / 1_000_000_000)
        }
        #endif
    }

    /// Frees the memory of all loaded open models; call before switching models. The library keeps up to 256 MB of
    /// freed buffers for reuse, and the memory check would count them as taken, so they are freed too. An answer that
    /// is being written keeps its model until it ends; the app stops it first.
    public func unloadAll() async {
        lock.withLock {
            for choice in ModelChoice.allCases { unloads[choice, default: 0] += 1 }
            loaded.removeAll()
        }
        await MLXLanguageModel.evictAll()
        if !Self.isSimulator { MLX.Memory.clearCache() }
    }

    // MARK: Downloaded files

    /// Bytes the downloaded files of an open model take on this device, whatever commit they belong to: what deleting
    /// the model frees. 0 when nothing is stored.
    public func storedBytes(of choice: ModelChoice) -> Int64 {
        guard let m = mlx(choice) else { return 0 }
        return Self.storedBytes(forModelID: m.modelID)
    }

    /// Whether an open model can be loaded as it is, with nothing to download: the snapshot of its commit holds every
    /// file of its list (`SnapshotManifest.isWhole`).
    public func isStoredInFull(_ choice: ModelChoice) -> Bool {
        choice.manifest.map { Self.isStoredInFull($0) } ?? false
    }

    /// Whether the snapshot of a model's commit holds every file of its list. The app loads the snapshot of the
    /// model's commit and no other, so that snapshot alone decides. Until 26 December 2026 the size of the whole
    /// repository did (90% of `downloadGB`): a phone with another commit in full and a few files of the model's own
    /// said "ready", and loading would have downloaded the rest in silence (the review of that day).
    public static func isStoredInFull(_ manifest: SnapshotManifest, cacheRoot: URL? = nil) -> Bool {
        manifest.folder(in: cacheRoot).map { manifest.isWhole(in: $0) } ?? false
    }

    /// Whether the weights of an open model are on the device in full: then loading and a download fetch at most its
    /// small files, and need no room for more.
    public func weightsStored(_ choice: ModelChoice) -> Bool {
        choice.manifest.map { Self.weightsStored($0) } ?? false
    }

    /// Whether the snapshot of a model's commit holds its weights, each file with its exact size. The bytes of a file
    /// cut short do not count, wherever they lie: the size of the repository alone took a resumed download for
    /// complete (the fifth review, 19 December 2026). Nor do the weights of another commit: loading does not take
    /// them (the review of 26 December 2026).
    public static func weightsStored(_ manifest: SnapshotManifest, cacheRoot: URL? = nil) -> Bool {
        manifest.folder(in: cacheRoot).map { manifest.weightsWhole(in: $0) } ?? false
    }

    /// The bytes of an open model's files that are in place for its commit (`SnapshotManifest.usableBytes`).
    public func bytesInPlace(of choice: ModelChoice) -> Int64 {
        choice.manifest.map { Self.bytesInPlace($0) } ?? 0
    }

    public static func bytesInPlace(_ manifest: SnapshotManifest, cacheRoot: URL? = nil) -> Int64 {
        manifest.folder(in: cacheRoot).map { manifest.usableBytes(in: $0) } ?? 0
    }

    /// Whether the snapshot folder of a model the app has no list for can be loaded as it is: it holds its weights
    /// (`weightsWhole`), its configuration and its tokenizer. For the folders of models that join the library's folder
    /// (`ModelStorage`); an open model of the app is checked against its list.
    static func snapshotWhole(_ folder: URL) -> Bool {
        weightsWhole(in: folder) && ["config.json", "tokenizer.json"].allSatisfy { isFile(folder.appendingPathComponent($0)) }
    }

    /// Whether one snapshot folder holds every file that its `model.safetensors.index.json` names, or
    /// `model.safetensors` when there is no index. An index that does not parse names nothing the loader can follow:
    /// the loader fails on it, so such a folder has no weights.
    static func weightsWhole(in folder: URL) -> Bool {
        var names: Set<String> = ["model.safetensors"]
        if FileManager.default.fileExists(atPath: folder.appendingPathComponent(SnapshotManifest.indexName).path) {
            guard let indexed = SnapshotManifest.indexedWeights(in: folder) else { return false }
            names = indexed
        }
        return names.allSatisfy { isFile(folder.appendingPathComponent($0)) }
    }

    /// Whether a link or file leads to a regular file that is not empty.
    static func isFile(_ url: URL) -> Bool {
        let values = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        return values?.isRegularFile == true && (values?.fileSize ?? 0) > 0
    }

    /// Unloads an open model: it is not loaded until it is prepared again.
    public func unload(_ choice: ModelChoice) async {
        guard let m = mlx(choice) else { return }
        lock.withLock {
            unloads[choice, default: 0] += 1
            loaded.remove(choice)
        }
        await m.evict()
    }

    /// Deletes the downloaded files of an open model, once it is unloaded (`unload`). The model can be downloaded
    /// again later. The app calls it right after its last check that the deletion is still wanted, with no wait in
    /// between.
    public func removeFiles(of choice: ModelChoice) throws {
        guard let m = mlx(choice) else { return }
        try Self.removeStorage(forModelID: m.modelID)
    }

    /// Unloads an open model and deletes its downloaded files.
    public func delete(_ choice: ModelChoice) async throws {
        await unload(choice)
        try removeFiles(of: choice)
    }

    /// The folders that hold one downloaded model: its files, the download metadata and the lock files.
    /// `cacheRoot` replaces the default download folder; only the self-check passes it.
    ///
    /// Every returned folder lies inside the download folder and is named after the model, so removing them cannot
    /// touch another model or the download folder itself. An identifier that is not a model name gives no folders.
    static func storageDirectories(forModelID id: String, cacheRoot: URL? = nil) -> [URL] {
        guard let repo = HuggingFace.Repo.ID(rawValue: id) else { return [] }
        let cache = cacheRoot.map { HuggingFace.HubCache(cacheDirectory: $0) } ?? HuggingFace.HubCache.default
        let files = cache.repoDirectory(repo: repo, kind: .model)
        let root = cache.cacheDirectory.standardizedFileURL.path
        return [files, cache.metadataDirectory(repo: repo, kind: .model), cache.lockPath(for: files)].filter {
            $0.standardizedFileURL.path.hasPrefix(root + "/") && $0.lastPathComponent.hasPrefix("models--")
        }
    }

    public static func storedBytes(forModelID id: String, cacheRoot: URL? = nil) -> Int64 {
        storageDirectories(forModelID: id, cacheRoot: cacheRoot).reduce(0) { $0 + storedBytes(in: $1) }
    }

    /// The bytes the regular files in one folder take. Each file is stored once and linked from the snapshot folder;
    /// links are not regular files, so nothing is counted twice.
    static func storedBytes(in directory: URL) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey]
        guard let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files {
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    /// Whether the row of a model that is not downloaded offers to delete the files left of it: `bytes` that no
    /// download goes on from. Without a failure, from a megabyte. After a download that failed, whatever is left,
    /// however little: a small file cut short under its right name in `blobs/` fails every download before the
    /// weights begin, since the library links it again each time, and what such a model keeps on the phone is under
    /// a megabyte, so its row had Download alone and no way out (the third review of 26 December 2026). Deleting
    /// clears the model's folders (`removeStorage`), and the next download fetches every file anew.
    public static func offersToDeleteLeftovers(_ bytes: Int64, afterFailure: Bool) -> Bool {
        bytes > (afterFailure ? 0 : 1_000_000)
    }

    /// Deletes the folders of one model and returns the bytes that were freed. A copy of the model in the folder of
    /// models the library does not use now goes too, as far as it can: it would join the library's folder at the next
    /// launch and bring the model back (the second review, 19 December 2026). That folder is `otherRoot` when the
    /// self-check passes its own folders, and on the phone `ModelStorage.otherFolder`. Its size is not counted anywhere
    /// else: the library cannot load that copy, so it must not make a model look stored.
    @discardableResult
    public static func removeStorage(forModelID id: String, cacheRoot: URL? = nil, otherRoot: URL? = nil) throws -> Int64 {
        var freed = storedBytes(forModelID: id, cacheRoot: cacheRoot)
        for directory in storageDirectories(forModelID: id, cacheRoot: cacheRoot)
        where FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
        if let other = cacheRoot == nil ? (otherRoot ?? ModelStorage.otherFolder) : otherRoot {
            for directory in storageDirectories(forModelID: id, cacheRoot: other)
            where FileManager.default.fileExists(atPath: directory.path) {
                let bytes = storedBytes(in: directory)
                do {
                    try FileManager.default.removeItem(at: directory)
                    freed += bytes
                } catch {
                    ModelLog.note("delete \(id): a copy in the other folder stays, \(error.localizedDescription)")
                }
            }
        }
        return freed
    }
}

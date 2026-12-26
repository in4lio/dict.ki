import Foundation
import HuggingFace

/// What the snapshot of an open model's commit must hold before the model is used: the files loading reads, each with
/// its exact size in bytes. A commit never changes, so its files never do, and a file of another size is not the
/// commit's file: cut short, or put there by something else.
///
/// One list and one check for everything that asks whether a model is on the phone (the review of 26 December 2026:
/// the checks had looked for weights that are not empty, a configuration and a tokenizer, and passed weights of one
/// byte, a snapshot without its chat template, and an index that does not parse). Readiness, the copy that stays when
/// the folders of models join, a file a download finds in place, and the bytes a download goes on from all read it;
/// the download fetches the same files (`ModelProvider.fetch`), so it cannot end in a snapshot the check refuses.
///
/// The files, as the loader reads them: the weights; `model.safetensors.index.json`, which names them and which the
/// loader follows when it is there; `config.json`; `generation_config.json` where the commit has one (Gemma's: the
/// loader reads it when it is there, and the model was checked with it); `tokenizer.json` and
/// `tokenizer_config.json`; `chat_template.jinja` where the template is a file of its own (Qwen 3 keeps it in
/// `tokenizer_config.json`). Without the template the library joins the messages as plain text, and the model answers
/// to prompts it was never checked with. A file of the commit that the loader does not read (`vocab.json`, the image
/// settings) is not asked for.
public struct SnapshotManifest: Sendable, Equatable {
    public struct File: Sendable, Equatable {
        public let name: String
        public let size: Int64

        public init(_ name: String, _ size: Int64) {
            self.name = name; self.size = size
        }

        /// The weights come through the system's background downloads, the other files through the library.
        public var isWeights: Bool { name.hasSuffix(".safetensors") }
    }

    public let repo: String
    public let commit: String
    public let files: [File]

    public init(repo: String, commit: String, files: [File]) {
        self.repo = repo; self.commit = commit; self.files = files
    }

    static let indexName = "model.safetensors.index.json"

    public var weights: [File] { files.filter(\.isWeights) }
    public var smallFiles: [File] { files.filter { !$0.isWeights } }
    public func file(_ name: String) -> File? { files.first { $0.name == name } }

    /// The snapshot folder of the commit in the library's download folder (or `cacheRoot`, for the self-check). Nil
    /// where the repository is no repository or the commit no safe folder name.
    public func folder(in cacheRoot: URL? = nil) -> URL? {
        guard let id = HuggingFace.Repo.ID(rawValue: repo) else { return nil }
        let cache = cacheRoot.map { HuggingFace.HubCache(cacheDirectory: $0) } ?? HuggingFace.HubCache.default
        return try? cache.snapshotPath(repo: id, kind: .model, commitHash: commit)
    }

    /// Whether `folder` holds one file of the list: what its name leads to there is a regular file of exactly its
    /// size, and the index names the weights of the list and nothing else. What the snapshot folder leads to decides,
    /// never what `blobs/` holds: the library links a file into the folder once it has downloaded in full, and files
    /// copied back to a phone by a tool that makes no links are real files there, with a blob beside them that may be
    /// empty or gone (met on a phone on 26 December 2026).
    public func holds(_ file: File, in folder: URL) -> Bool { isFile(file, at: folder.appendingPathComponent(file.name)) }

    /// The same of what lies at `url`, whatever its name: a file made beside its place is asked before it is put
    /// there (`ModelStorage`).
    func isFile(_ file: File, at url: URL) -> Bool {
        let values = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true, let size = values?.fileSize, Int64(size) == file.size else { return false }
        return file.name != Self.indexName || Self.indexedWeights(at: url) == Set(weights.map(\.name))
    }

    /// Whether the snapshot in `folder` can be loaded as it is, with nothing to download: it holds every file of the
    /// list. An index the list does not know must still agree with it, because the loader follows any index it finds.
    public func isWhole(in folder: URL) -> Bool {
        guard files.allSatisfy({ holds($0, in: folder) }) else { return false }
        if file(Self.indexName) != nil { return true }
        let index = folder.appendingPathComponent(Self.indexName)
        return !FileManager.default.fileExists(atPath: index.path) || Self.indexedWeights(in: folder) == Set(weights.map(\.name))
    }

    /// Whether every file of the weights is there: then a download fetches at most the small files.
    public func weightsWhole(in folder: URL) -> Bool {
        !weights.isEmpty && weights.allSatisfy { holds($0, in: folder) }
    }

    /// The files of the list that `folder` does not hold.
    public func lacking(in folder: URL) -> [File] { files.filter { !holds($0, in: folder) } }

    /// The bytes of the files of the list that `folder` holds: what a download finds in place and does not fetch
    /// again. A file cut short counts nothing, and each file counts once.
    public func usableBytes(in folder: URL) -> Int64 {
        files.reduce(0) { $0 + (holds($1, in: folder) ? $1.size : 0) }
    }

    /// The weight files the index of a snapshot folder names; nil when there is no index, or it does not parse as the
    /// loader reads it, or it names nothing.
    static func indexedWeights(in folder: URL) -> Set<String>? { indexedWeights(at: folder.appendingPathComponent(indexName)) }

    /// The same of an index at `url`.
    static func indexedWeights(at url: URL) -> Set<String>? {
        struct Index: Decodable {
            let weight_map: [String: String]
        }
        guard let data = try? Data(contentsOf: url),
              let index = try? JSONDecoder().decode(Index.self, from: data), !index.weight_map.isEmpty else { return nil }
        return Set(index.weight_map.values)
    }

    /// Removes from a snapshot folder the entries of the small files of the list that are there but are not the
    /// commit's own: of another size, or an index that does not parse. The library takes any file it finds in the
    /// folder for downloaded, so such a file would never be fetched again and the model would stay incomplete for ever.
    /// The entry alone goes, a link or a real file. What a link led to stays where it is: a wrong link may lead to a
    /// good file, the weights too, and the first form of this, which removed it, could delete them (the second review
    /// of 26 December 2026). Called before the small files are fetched; whole files stay. A file cut short that lies
    /// in `blobs/` under its right name is linked again by the library as it is, and no download gets past it: the
    /// way out is to delete what is left of the model, which its row offers after the download has failed
    /// (`ModelProvider.offersToDeleteLeftovers`).
    public func removeBrokenSmallFiles(in folder: URL) {
        for file in smallFiles where !holds(file, in: folder) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(file.name))
        }
    }
}

extension ModelChoice {
    /// What the snapshot of the model's commit holds (`SnapshotManifest`). The sizes were read on 26 December 2026
    /// from the files of these commits as the library had downloaded them. When a commit changes (`commit`), its list
    /// is read anew from a download of it: `dicteval --model-status` says "ready" only when the files agree.
    public var manifest: SnapshotManifest? {
        guard case .id(let repo, let commit)? = mlxConfiguration?.id else { return nil }
        let files: [SnapshotManifest.File]
        switch self {
        case .gemma4_e4b:
            files = [.init("config.json", 6_628), .init("generation_config.json", 208), .init("tokenizer.json", 32_169_626),
                     .init("tokenizer_config.json", 2_740), .init("chat_template.jinja", 17_336),
                     .init("model.safetensors.index.json", 240_961), .init("model.safetensors", 5_146_800_534)]
        case .gemma4_e2b:
            files = [.init("config.json", 6_395), .init("generation_config.json", 208), .init("tokenizer.json", 32_169_626),
                     .init("tokenizer_config.json", 2_740), .init("chat_template.jinja", 17_336),
                     .init("model.safetensors.index.json", 218_323), .init("model.safetensors", 3_550_670_554)]
        case .qwen3_4b:
            files = [.init("config.json", 937), .init("tokenizer.json", 11_422_654), .init("tokenizer_config.json", 9_706),
                     .init("model.safetensors.index.json", 63_924), .init("model.safetensors", 2_263_022_529)]
        case .qwen35_2b:
            files = [.init("config.json", 3_113), .init("tokenizer.json", 19_989_343), .init("tokenizer_config.json", 1_139),
                     .init("chat_template.jinja", 7_755), .init("model.safetensors.index.json", 81_722),
                     .init("model.safetensors", 1_722_271_785)]
        case .apple, .none:
            return nil
        }
        return SnapshotManifest(repo: repo, commit: commit, files: files)
    }

    /// The list of each open model, by its repository. What the app keeps of a model is held to it: the snapshot that
    /// makes a model ready (`ModelProvider.isStoredInFull`), the copy that stays when two folders of models join
    /// (`ModelStorage`), the downloads that are gone on with (`ModelDownloads`).
    public static let manifests: [String: SnapshotManifest] = allCases.reduce(into: [:]) { lists, choice in
        if let manifest = choice.manifest { lists[manifest.repo] = manifest }
    }
}

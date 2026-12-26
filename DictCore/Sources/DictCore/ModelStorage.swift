import Foundation
import HuggingFace

/// Where the open models live on the phone: in the app's permanent folder, `Library/Application Support/huggingface/
/// hub`, and not in its caches, which iOS empties when the phone runs short of space (the owner agreed, 19 December
/// 2026). The folder is kept out of the iCloud backup: a model takes gigabytes and can be downloaded again.
public enum ModelStorage {
    /// The library's folder of models in the app's permanent folder.
    public static var appFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("huggingface").appendingPathComponent("hub")
    }

    /// Where the library kept the models before: its own choice on the phone.
    static var cachesFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("huggingface").appendingPathComponent("hub")
    }

    /// On the phone, the folder of models the library does not use now. A copy of a model left there would join the
    /// library's folder at the next launch, so deleting a model deletes it there too (`removeStorage`). Nil elsewhere.
    public static var otherFolder: URL? {
        #if os(iOS)
        let active = HuggingFace.HubCache.default.cacheDirectory.standardizedFileURL.path
        return active == appFolder.standardizedFileURL.path ? cachesFolder : appFolder
        #else
        return nil
        #endif
    }

    /// Points the library at the folder `settle` chooses. Called first thing at launch, before anything asks the
    /// library for its folder: the library reads it once (`HubCache.default`), and the app's own downloads place their
    /// files through it too. On the phone only; on the Mac the library keeps its own folder.
    public static func useAppFolder() {
        #if os(iOS)
        setenv("HF_HUB_CACHE", settle(old: cachesFolder, new: appFolder).path, 1)
        #endif
    }

    /// Moves the models from `old` to `new` and returns the folder the library is to use: the one that holds them, so
    /// that a model never looks gone while its files lie in the other one (the review of 19 December 2026).
    /// - `new` holds something already: `new`, and what is still in `old` joins it (`merge`).
    /// - Only `old` holds models: `old` becomes `new` in one rename, which on one volume takes neither room nor time
    ///   and moves all or nothing. While it cannot, or `new` cannot be kept out of the backup, the library stays on
    ///   `old`.
    /// - Neither holds anything: `new`, if it can be kept out of the backup.
    /// A folder that cannot be read is left as it is. Public for the self-check, which also replaces `keepOutOfBackup`.
    public static func settle(old: URL, new: URL, keepOutOfBackup: (URL) -> Bool = keepOutOfBackup) -> URL {
        let present: [String]
        switch list(new) {
        case .unreadable(let error):
            ModelLog.note("models: the app's folder cannot be read now, the library stays in the caches: \(error.localizedDescription)")
            return old
        case .absent: present = []
        case .names(let names): present = names
        }
        // What a gathering that was ended left, before the caches are looked at: they may be gone by now.
        for (name, manifest) in pinnedFolders where present.contains(name) {
            takeUpStaged(manifest, in: new.appendingPathComponent(name))
        }
        let waiting: [String]
        switch list(old) {
        case .unreadable(let error):
            ModelLog.note("models: the caches cannot be read now, nothing moves: \(error.localizedDescription)")
            if present.isEmpty { return old }
            _ = keepOutOfBackup(new.deletingLastPathComponent())
            return new
        case .absent: waiting = []
        case .names(let names): waiting = names
        }
        let kept = keepOutOfBackup(new.deletingLastPathComponent())
        if !present.isEmpty {
            if kept && !waiting.isEmpty {
                let joined = merge(old, into: new)
                ModelLog.note("models: joined the caches to the app's folder" + (joined ? "" : ", but some of it stays there"))
            }
            removeIfEmpty(old)
            removeIfEmpty(old.deletingLastPathComponent())
            return new
        }
        guard kept else { return old }
        if waiting.isEmpty {
            removeIfEmpty(old)
            removeIfEmpty(old.deletingLastPathComponent())
            return new
        }
        do {
            // `new` is not there or is empty.
            if FileManager.default.fileExists(atPath: new.path) { try FileManager.default.removeItem(at: new) }
            try FileManager.default.moveItem(at: old, to: new)
        } catch {
            ModelLog.note("models: could not move them to the app's folder, the library stays in the caches: \(error.localizedDescription)")
            return old
        }
        ModelLog.note("models: moved to the app's folder: \(waiting.sorted())")
        removeIfEmpty(old.deletingLastPathComponent())
        return new
    }

    /// Makes the folder if it is not there and keeps it out of the backup, with what it holds; whether that holds.
    public static func keepOutOfBackup(_ folder: URL) -> Bool {
        var folder = folder
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            folder.removeAllCachedResourceValues()
            if try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true { return true }
            ModelLog.note("models: the app's folder is not kept out of the backup")
        } catch {
            ModelLog.note("models: the app's folder cannot be kept out of the backup: \(error.localizedDescription)")
        }
        return false
    }

    /// Joins `old` to `new` when both hold something. A model only `old` has moves. Of a model both have, `new` keeps
    /// its copy when that is whole (`whole`), and the copy in `old` goes, but only when it has no file that `new`
    /// lacks (`holdsNothingMore`): the files of another commit are not the app's to clear away (the second review of
    /// 26 December 2026). A copy in `new` that is not whole:
    /// - of an open model, stays, and gets links to the files of the model's commit that it lacks and `old` holds
    ///   (`gather`), whether the copy in `old` is whole or not. Until the third review of 26 December 2026 a whole
    ///   copy in `old` took its place, and the folder removed for that could hold another commit in full, or files
    ///   nothing else had;
    /// - of any other model, which has no list to gather by, gives way to a whole copy from `old`; when neither is
    ///   whole, both stay as they are (the second review, 19 December 2026: one revision cut short must not push out
    ///   another that is whole).
    /// Whole is the copy the app can load: for an open model, the one with its commit. The lock files and the
    /// library's notes on each commit (`.metadata`) join the same way one level down: they are named after the model
    /// and the commit they belong to. Anything else both hold stays, and so does what cannot move, for the next
    /// launch. Returns whether `old` is gone.
    static func merge(_ old: URL, into new: URL) -> Bool {
        let fm = FileManager.default
        guard case .names(let names) = list(old) else { return false }
        for name in names {
            let from = old.appendingPathComponent(name)
            let to = new.appendingPathComponent(name)
            if kind(to) == nil {
                try? fm.moveItem(at: from, to: to)
            } else if name.hasPrefix("models--") {
                if whole(to) {
                    if holdsNothingMore(from, than: to) { try? fm.removeItem(at: from) }
                } else if let manifest = pinnedFolders[name] {
                    gather(manifest, from: from, into: to)
                } else if whole(from), (try? fm.removeItem(at: to)) != nil {
                    try? fm.moveItem(at: from, to: to)
                }
            } else if name == ".locks" || name == ".metadata" {
                join(from, into: to)
            }
        }
        removeIfEmpty(old)
        return kind(old) == nil
    }

    /// Gives `new`, the folder the library uses, the files of an open model's commit that it lacks and `old` holds:
    /// a download whose small files lay in one folder while the system delivered its weights into the other ended
    /// with a model split between the two, which no launch could load, though everything was on the phone (the
    /// review of 26 December 2026).
    ///
    /// Each file comes as a hard link to the file in `old`: it takes no room and no time, and `old` is not touched,
    /// so nothing can be lost, whenever the app is ended (the first form moved the files, and an app ended between two
    /// steps left weights that neither folder showed; the second review of that day). The link is made under another
    /// name and then takes the place of the entry in one step, so the entry is the old one or a whole file, never
    /// half of one. Only the entry in the snapshot folder of the commit is replaced, and only one that is not the
    /// commit's file (`SnapshotManifest.holds`): no file in `blobs/` and no other snapshot is looked at. What cannot
    /// be linked stays lacking, and the download fetches it. `old` goes at a later launch, by the rule for a model
    /// that is whole in `new` (`merge`), or when the model is deleted. A link that an app ended here left beside its
    /// place is taken up before this, at every launch (`takeUpStaged`).
    private static func gather(_ manifest: SnapshotManifest, from old: URL, into new: URL) {
        let fm = FileManager.default
        let source = old.appendingPathComponent("snapshots").appendingPathComponent(manifest.commit)
        let target = new.appendingPathComponent("snapshots").appendingPathComponent(manifest.commit)
        var linked: [String] = []
        for file in manifest.files where !manifest.holds(file, in: target) && manifest.holds(file, in: source) {
            let entry = target.appendingPathComponent(file.name)
            let staged = stagedLink(file, in: target)
            do {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                // What a launch that was ended here left.
                try? fm.removeItem(at: staged)
                try fm.linkItem(at: source.appendingPathComponent(file.name).resolvingSymlinksInPath(), to: staged)
                guard rename(staged.path, entry.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
                linked.append(file.name)
            } catch {
                try? fm.removeItem(at: staged)
                ModelLog.note("models: \(file.name) of \(manifest.repo) is not linked from the caches: \(error.localizedDescription)")
            }
        }
        if !linked.isEmpty { ModelLog.note("models: linked from the caches into the app's folder, of \(manifest.repo): \(linked)") }
    }

    /// Where the link to a file is made, beside the file's place in the snapshot folder, before it is put there.
    private static func stagedLink(_ file: SnapshotManifest.File, in snapshot: URL) -> URL {
        snapshot.appendingPathComponent(".\(file.name).gathered")
    }

    /// Ends what a gathering left when the app was ended between its two steps: a link made beside its place
    /// (`gather`). Where the entry is not the commit's file and the link is, the link takes the place; once the entry
    /// is the commit's file, a link left beside it goes. Only the app's folder is looked at: iOS may have emptied the
    /// caches since, and then that link is the last name the file has: without this, weights of gigabytes lie on the
    /// phone and no launch finds them (the third review of 26 December 2026).
    private static func takeUpStaged(_ manifest: SnapshotManifest, in repo: URL) {
        let target = repo.appendingPathComponent("snapshots").appendingPathComponent(manifest.commit)
        for file in manifest.files {
            let staged = stagedLink(file, in: target)
            guard kind(staged) != nil else { continue }
            if manifest.holds(file, in: target) {
                try? FileManager.default.removeItem(at: staged)
            } else if manifest.isFile(file, at: staged), rename(staged.path, target.appendingPathComponent(file.name).path) == 0 {
                ModelLog.note("models: \(file.name) of \(manifest.repo), linked beside its place by a launch that was ended, is in place")
            }
        }
    }

    /// Whether every file in the snapshots of `old`, a model's folder, is in those of `new` too: then nothing is lost
    /// with `old`. A file `new` has as a link that leads nowhere is not there.
    private static func holdsNothingMore(_ old: URL, than new: URL) -> Bool {
        let fm = FileManager.default
        let snapshots = old.appendingPathComponent("snapshots")
        guard let entries = try? fm.subpathsOfDirectory(atPath: snapshots.path) else { return kind(snapshots) == nil }
        return entries.allSatisfy { fm.fileExists(atPath: new.appendingPathComponent("snapshots").appendingPathComponent($0).path) }
    }

    /// Moves into `new` what `old` holds and `new` lacks, a level at a time, and removes from `old` what both hold.
    private static func join(_ old: URL, into new: URL) {
        let fm = FileManager.default
        guard case .names(let names) = list(old) else { return }
        for name in names {
            let from = old.appendingPathComponent(name)
            let to = new.appendingPathComponent(name)
            let mine = kind(from)
            let theirs = kind(to)
            if theirs == nil {
                try? fm.moveItem(at: from, to: to)
            } else if mine == .typeDirectory && theirs == .typeDirectory {
                join(from, into: to)
            } else if mine == theirs {
                try? fm.removeItem(at: from)
            }
        }
        removeIfEmpty(old)
    }

    /// Whether the folder of a model can be loaded as it is (the third review, 19 December 2026). For an open model of
    /// the app, the snapshot of its commit holds every file of its list (`pinnedFolders`, `SnapshotManifest.isWhole`:
    /// the same check that makes the model ready), whether a branch names that commit or not, and no other snapshot
    /// counts: a download by commit writes no `refs/main`, and while that file decided, a whole copy without it gave
    /// way to a copy of another commit that had one, or stayed behind in the caches; and while weights, a
    /// configuration and a tokenizer were enough, a copy without its chat template or with weights cut short could
    /// push out one the app can load (the reviews of 26 December 2026). For any other folder it is the snapshot
    /// `refs/main` names, with its weights, its configuration and its tokenizer.
    static func whole(_ repo: URL) -> Bool {
        if let manifest = pinnedFolders[repo.lastPathComponent] {
            return manifest.isWhole(in: repo.appendingPathComponent("snapshots").appendingPathComponent(manifest.commit))
        }
        guard let data = try? Data(contentsOf: repo.appendingPathComponent("refs").appendingPathComponent("main")),
              let commit = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !commit.isEmpty, commit.allSatisfy(\.isHexDigit) else { return false }
        return ModelProvider.snapshotWhole(repo.appendingPathComponent("snapshots").appendingPathComponent(commit))
    }

    /// The folder of each open model in the library's folder of models, with the list of the model's snapshot
    /// (`ModelChoice.manifests`). The name is the library's and the same under any root. It is not asked of the
    /// library's own folder (`HubCache.default`): the folders are settled before the library is told where it is.
    static let pinnedFolders: [String: SnapshotManifest] = ModelChoice.manifests.values.reduce(into: [:]) { folders, manifest in
        guard let repo = HuggingFace.Repo.ID(rawValue: manifest.repo) else { return }
        let anyRoot = HuggingFace.HubCache(cacheDirectory: URL(fileURLWithPath: "/"))
        folders[anyRoot.repoDirectory(repo: repo, kind: .model).lastPathComponent] = manifest
    }

    private enum Listing {
        case absent
        case names([String])
        case unreadable(Error)
    }

    private static func list(_ folder: URL) -> Listing {
        do {
            return .names(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .absent
        } catch {
            return .unreadable(error)
        }
    }

    /// The kind of the item itself, a link not followed; nil when nothing is there.
    private static func kind(_ url: URL) -> FileAttributeType? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
    }

    private static func removeIfEmpty(_ folder: URL) {
        if case .names(let names) = list(folder), names.isEmpty { try? FileManager.default.removeItem(at: folder) }
    }

    /// For the check in the simulator: where the library keeps the models now, and whether that folder stays out of
    /// the backup.
    public static func checkLines() -> [String] {
        let folder = HuggingFace.HubCache.default.cacheDirectory
        let permanent = folder.standardizedFileURL.path == appFolder.standardizedFileURL.path
        let values = try? folder.deletingLastPathComponent().resourceValues(forKeys: [.isExcludedFromBackupKey])
        return [
            (permanent ? "ok   " : "FAIL ") + "the library keeps the models in the app's permanent folder: …/"
                + folder.pathComponents.suffix(4).joined(separator: "/"),
            (values?.isExcludedFromBackup == true ? "ok   " : "FAIL ") + "that folder stays out of the backup",
        ]
    }
}

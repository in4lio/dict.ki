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

    /// Points the library at the app's permanent folder, keeps that folder out of the backup and moves there the models
    /// downloaded into the caches before. Called first thing at launch, before anything asks the library for its
    /// folder: the library reads it once (`HubCache.default`). On the phone only; on the Mac the library keeps its own
    /// folder.
    public static func useAppFolder() {
        #if os(iOS)
        let fm = FileManager.default
        let hub = appFolder
        try? fm.createDirectory(at: hub, withIntermediateDirectories: true)
        var huggingface = hub.deletingLastPathComponent()
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? huggingface.setResourceValues(values)
        moveModels(from: cachesFolder, to: hub)
        setenv("HF_HUB_CACHE", hub.path, 1)
        #endif
    }

    /// Moves the folder of each model, and the library's lock files, from `old` to `new`, unless `new` has it already.
    /// One volume, so a move takes neither room nor time, and the links inside a model's folder are relative, so they
    /// still lead to its files. `old` goes once it is empty, and the folder around it too when nothing else is there.
    /// Public for the self-check.
    public static func moveModels(from old: URL, to new: URL) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: old.path) else { return }
        var moved: [String] = []
        var left: [String] = []
        for name in names {
            let from = old.appendingPathComponent(name)
            let to = new.appendingPathComponent(name)
            if fm.fileExists(atPath: to.path) {
                // The lock files are empty and only matter while a download runs.
                if name == ".locks" { try? fm.removeItem(at: from) } else { left.append(name) }
                continue
            }
            do {
                try fm.moveItem(at: from, to: to)
                moved.append(name)
            } catch {
                ModelLog.note("models: could not move \(name) to the app's folder, \(error.localizedDescription)")
            }
        }
        if !moved.isEmpty { ModelLog.note("models: moved to the app's folder: \(moved.sorted())") }
        if !left.isEmpty { ModelLog.note("models: left in the caches, the app's folder has them already: \(left.sorted())") }
        guard (try? fm.contentsOfDirectory(atPath: old.path))?.isEmpty == true else { return }
        try? fm.removeItem(at: old)
        let around = old.deletingLastPathComponent()
        if (try? fm.contentsOfDirectory(atPath: around.path))?.isEmpty == true { try? fm.removeItem(at: around) }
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

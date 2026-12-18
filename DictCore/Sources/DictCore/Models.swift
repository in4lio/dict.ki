import Foundation
import os
import FoundationModels
import HuggingFace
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

    var mlxConfiguration: ModelConfiguration? {
        switch self {
        case .qwen35_2b: return LLMRegistry.qwen3_5_2b_4bit
        case .qwen3_4b: return LLMRegistry.qwen3_4b_4bit
        case .gemma4_e2b: return LLMRegistry.gemma4_e2b_it_4bit
        case .gemma4_e4b: return LLMRegistry.gemma4_e4b_it_4bit
        case .apple, .none: return nil
        }
    }
}

public enum ModelStatus: Sendable, Equatable {
    case ready
    case needsDownload
    case downloading(Double)
    case unavailable(String)
    case notNeeded
}

/// Creates and tracks the on-device language models behind one interface.
public final class ModelProvider: @unchecked Sendable {
    public static let shared = ModelProvider()
    private let lock = NSLock()
    private var mlxModels: [ModelChoice: MLXLanguageModel] = [:]

    public static var isSimulator: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    private func mlx(_ choice: ModelChoice) -> MLXLanguageModel? {
        guard let cfg = choice.mlxConfiguration else { return nil }
        lock.lock(); defer { lock.unlock() }
        if let m = mlxModels[choice] { return m }
        let m = #huggingFaceLanguageModel(configuration: cfg, capabilities: [.guidedGeneration, .toolCalling])
        mlxModels[choice] = m
        return m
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
            case .unavailable(.deviceNotEligible): return .unavailable("Устройство не поддерживает Apple Intelligence")
            case .unavailable(.appleIntelligenceNotEnabled): return .unavailable("Apple Intelligence выключен в Настройках")
            case .unavailable(.modelNotReady): return .unavailable("Модель Apple ещё загружается системой")
            case .unavailable: return .unavailable("Модель Apple недоступна")
            }
        default:
            if Self.isSimulator { return .unavailable("Открытые модели не работают в симуляторе") }
            guard let m = mlx(choice) else { return .unavailable("Неизвестная модель") }
            let stored = isStoredInFull(choice)
            switch await m.availability {
            case .available:
                // The library takes a model for present as soon as `config.json` is there, and a download that was cut
                // short leaves that file behind. Loading such a model would quietly download the rest.
                return stored ? .ready : .needsDownload
            case .downloading:
                // The library says "downloading" also while it loads a model that is already on the device.
                return stored ? .ready : .downloading(await downloadFraction(of: choice) ?? 0)
            // A failed download is reported by the app when it fails. Afterwards the model is simply not downloaded,
            // and that status is the one that offers the Download button again.
            case .unavailable(.modelNotDownloaded), .unavailable(.downloadFailed): return .needsDownload
            case .unavailable(.deviceNotCapable): return .unavailable("Устройство не поддерживает эту модель")
            }
        }
    }

    public func downloadFraction(of choice: ModelChoice) async -> Double? {
        guard let m = mlx(choice) else { return nil }
        let id = m.modelID
        return await MainActor.run { MLXDownloadProgress.shared.download(forModelID: id)?.fractionCompleted }
    }

    /// Downloads (if needed) and loads an open model. Needs the network once.
    public func prepare(_ choice: ModelChoice) async throws {
        guard let m = mlx(choice), !Self.isSimulator else { return }
        try Self.checkMemory(for: choice)
        try Self.checkSpace(for: choice, stored: storedBytes(of: choice))
        try await m.preload()
    }

    public struct NotEnoughSpace: LocalizedError {
        public let neededGB: Double
        public let freeGB: Double
        public var errorDescription: String? {
            String(format: "Для загрузки нужно около %.1f ГБ свободного места, на телефоне свободно %.1f ГБ.", neededGB, freeGB)
        }
    }

    /// A download that cannot fit on the phone is refused before it starts, not after gigabytes of it.
    static func checkSpace(for choice: ModelChoice, stored: Int64) throws {
        #if os(iOS)
        guard let gb = choice.downloadGB else { return }
        let missing = gb * 1_000_000_000 - Double(stored)
        guard missing > 0,
              let free = try? URL(fileURLWithPath: NSHomeDirectory())
                .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
              free > 0 else { return }
        if Double(free) < missing { throw NotEnoughSpace(neededGB: missing / 1_000_000_000, freeGB: Double(free) / 1_000_000_000) }
        #endif
    }

    public struct NotEnoughMemory: LocalizedError {
        public let neededGB: Double
        public let availableGB: Double
        public var errorDescription: String? {
            String(format: "Модели нужно около %.1f ГБ памяти, приложению доступно %.1f ГБ. Выберите модель поменьше.", neededGB, availableGB)
        }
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
        let available = Double(os_proc_available_memory()) / 1_073_741_824
        let needed = gb * 1.08 + 0.3
        if available > 0, needed > available { throw NotEnoughMemory(neededGB: needed, availableGB: available) }
        #endif
    }

    /// Frees the memory of all loaded open models; call before switching models.
    public func unloadAll() async {
        await MLXLanguageModel.evictAll()
    }

    // MARK: Downloaded files

    /// Bytes the downloaded files of an open model take on this device; 0 when nothing is stored.
    public func storedBytes(of choice: ModelChoice) -> Int64 {
        guard let m = mlx(choice) else { return 0 }
        return Self.storedBytes(forModelID: m.modelID)
    }

    /// Whether the files of an open model are on the device in full. The library offers no such check, so the size
    /// decides: on 15 December 2026 the four models took 97–99% of `downloadGB` on the Mac.
    public func isStoredInFull(_ choice: ModelChoice) -> Bool {
        guard let gb = choice.downloadGB else { return false }
        return Double(storedBytes(of: choice)) >= gb * 0.9 * 1_000_000_000
    }

    /// Unloads an open model and deletes its downloaded files. The model can be downloaded again later.
    public func delete(_ choice: ModelChoice) async throws {
        guard let m = mlx(choice) else { return }
        await m.evict()
        try Self.removeStorage(forModelID: m.modelID)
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
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey]
        var total: Int64 = 0
        for directory in storageDirectories(forModelID: id, cacheRoot: cacheRoot) {
            guard let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys) else { continue }
            // Each file is stored once and linked from the snapshot folder; links are not regular files, so nothing
            // is counted twice.
            for case let file as URL in files {
                guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
                total += Int64(values.totalFileAllocatedSize ?? 0)
            }
        }
        return total
    }

    /// Deletes the folders of one model and returns the bytes that were freed.
    @discardableResult
    public static func removeStorage(forModelID id: String, cacheRoot: URL? = nil) throws -> Int64 {
        let freed = storedBytes(forModelID: id, cacheRoot: cacheRoot)
        for directory in storageDirectories(forModelID: id, cacheRoot: cacheRoot)
        where FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
        return freed
    }
}

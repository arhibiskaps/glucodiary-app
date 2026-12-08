import Foundation
import Combine

private struct DiaryArchive: Codable {
    let version: Int
    let entries: [DiaryEntry]
}

/// Read before the full archive, so a newer format reports "unsupported
/// version" instead of a confusing decoding error.
private struct ArchiveVersion: Decodable {
    let version: Int
}

enum StorageError: LocalizedError {
    case unsupportedVersion
    case invalidEntry
    case unavailable

    var errorDescription: String? {
        switch self {
        case .unsupportedVersion:
            return String(localized: "Эта версия файла не поддерживается. Исходный файл не изменён.")
        case .invalidEntry:
            return String(localized: "Запись содержит некорректные данные. Файл не изменён.")
        case .unavailable:
            return String(localized: "Хранилище недоступно. Повторите загрузку перед сохранением.")
        }
    }
}

/// Readable after the first unlock since boot, so the file stays accessible
/// if the app is ever woken while the device is locked.
let storageWriteOptions: Data.WritingOptions = {
    #if os(iOS)
    return [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
    #else
    return .atomic
    #endif
}()

@MainActor
final class DiaryStore: ObservableObject {
    /// 1: enum values stored as Russian display text (up to 1.3).
    /// 2: enum values stored as stable keys.
    /// 3: entries may have `carbGrams` (1.1). All three are read; 3 is written.
    nonisolated static let currentVersion = 3

    @Published private(set) var entries: [DiaryEntry] = []
    @Published private(set) var loadError: String?
    private let fileURL: URL

    /// The diary file on disk, e.g. to share a copy when it cannot be read.
    var storageURL: URL { fileURL }
    var storageFileExists: Bool { FileManager.default.fileExists(atPath: fileURL.path) }

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? URL.applicationSupportDirectory
            .appendingPathComponent("GlucoDiary", isDirectory: true)
            .appendingPathComponent("diary-v1.json")
        reload()
    }

    /// Decodes and validates a diary archive (the app's own file or a backup).
    nonisolated static func decode(_ data: Data) throws -> [DiaryEntry] {
        let decoder = JSONDecoder()
        let version = try decoder.decode(ArchiveVersion.self, from: data).version
        guard (1...currentVersion).contains(version) else { throw StorageError.unsupportedVersion }
        let archive = try decoder.decode(DiaryArchive.self, from: data)
        guard archive.entries.allSatisfy(\.isValid),
              Set(archive.entries.map(\.id)).count == archive.entries.count else {
            throw StorageError.invalidEntry
        }
        return archive.entries.sorted { $0.date > $1.date }
    }

    nonisolated static func encode(_ entries: [DiaryEntry]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(DiaryArchive(version: currentVersion,
                                               entries: entries.sorted { $0.date > $1.date }))
    }

    func reload() {
        do {
            entries = storageFileExists ? try Self.decode(Data(contentsOf: fileURL)) : []
            loadError = nil
        } catch {
            // Never silently replace a corrupt/unreadable archive with an empty one.
            loadError = String(localized: "Не удалось прочитать дневник. \(error.localizedDescription)")
        }
    }

    func save(_ entry: DiaryEntry) throws {
        guard entry.isValid else { throw StorageError.invalidEntry }
        var updated = entries.filter { $0.id != entry.id }
        updated.append(entry)
        try commit(updated)
    }

    func delete(_ entry: DiaryEntry) throws {
        try commit(entries.filter { $0.id != entry.id })
    }

    /// The current diary in the on-disk format, for a backup file.
    func backupData() throws -> Data {
        guard loadError == nil else { throw StorageError.unavailable }
        return try Self.encode(entries)
    }

    /// Replaces the diary with a validated backup. Works while the current file
    /// is unreadable (that is the recovery case), but never destroys it: the
    /// existing file is copied aside first, and nothing changes if that fails.
    /// Returns the URL of the copy, if there was a file to copy.
    @discardableResult
    func restore(from data: Data, now: Date = .now) throws -> URL? {
        let restored = try Self.decode(data)
        let manager = FileManager.default
        let folder = fileURL.deletingLastPathComponent()
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        var aside: URL?
        if storageFileExists {
            let stamp = Int(now.timeIntervalSince1970)
            let suffix = UUID().uuidString.prefix(8)
            let copy = folder.appendingPathComponent("diary-before-restore-\(stamp)-\(suffix).json")
            try manager.copyItem(at: fileURL, to: copy)
            aside = copy
        }
        try write(restored)
        loadError = nil
        return aside
    }

    /// «Удалить все данные»: empties the diary (also when the file was
    /// unreadable) and removes the copies kept before restores.
    func deleteAll() throws {
        try write([])
        loadError = nil
        let folder = fileURL.deletingLastPathComponent()
        for file in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        where file.hasPrefix("diary-before-restore-") {
            try FileManager.default.removeItem(at: folder.appendingPathComponent(file))
        }
    }

    private func commit(_ updated: [DiaryEntry]) throws {
        guard loadError == nil else { throw StorageError.unavailable }
        try write(updated)
    }

    private func write(_ updated: [DiaryEntry]) throws {
        let data = try Self.encode(updated)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try data.write(to: fileURL, options: storageWriteOptions)
        // Publish only after successful disk write.
        entries = updated.sorted { $0.date > $1.date }
    }
}

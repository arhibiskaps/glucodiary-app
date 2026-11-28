import Foundation
import Combine

private struct DiaryArchive: Codable {
    let version: Int
    let entries: [DiaryEntry]
}

enum StorageError: LocalizedError {
    case unsupportedVersion
    case invalidEntry
    case unavailable

    var errorDescription: String? {
        switch self {
        case .unsupportedVersion:
            return "Эта версия файла не поддерживается. Исходный файл не изменён."
        case .invalidEntry:
            return "Запись содержит некорректные данные. Файл не изменён."
        case .unavailable:
            return "Хранилище недоступно. Повторите загрузку перед сохранением."
        }
    }
}

@MainActor
final class DiaryStore: ObservableObject {
    @Published private(set) var entries: [DiaryEntry] = []
    @Published private(set) var loadError: String?
    private let fileURL: URL

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? URL.applicationSupportDirectory
            .appendingPathComponent("GlucoDiary", isDirectory: true)
            .appendingPathComponent("diary-v1.json")
        reload()
    }

    func reload() {
        do {
            if FileManager.default.fileExists(atPath: fileURL.path) {
                let data = try Data(contentsOf: fileURL)
                let archive = try JSONDecoder().decode(DiaryArchive.self, from: data)
                guard archive.version == 1 else { throw StorageError.unsupportedVersion }
                guard archive.entries.allSatisfy(\.isValid),
                      Set(archive.entries.map(\.id)).count == archive.entries.count else {
                    throw StorageError.invalidEntry
                }
                entries = archive.entries.sorted { $0.date > $1.date }
            } else {
                entries = []
            }
            loadError = nil
        } catch {
            // Never silently replace a corrupt/unreadable archive with an empty one.
            loadError = "Не удалось прочитать дневник. \(error.localizedDescription)"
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

    private func commit(_ updated: [DiaryEntry]) throws {
        guard loadError == nil else { throw StorageError.unavailable }
        let sorted = updated.sorted { $0.date > $1.date }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(DiaryArchive(version: 1, entries: sorted))
        let folder = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if os(iOS)
        try data.write(to: fileURL, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: fileURL, options: .atomic)
        #endif
        // Publish only after successful disk write.
        entries = sorted
    }
}

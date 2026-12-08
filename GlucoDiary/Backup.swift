import Foundation

/// A backup file: diary entries plus pill slots and marks (since 1.1).
///
/// Versions 1 and 2 are the diary file format itself (entries only, as
/// saved by 1.0). Version 3 adds `medication`. All three are read; 3 is
/// written. The diary file inside the app stays at version 2.
struct DiaryBackup: Equatable {
    static let currentVersion = 3

    var entries: [DiaryEntry]
    /// nil for backups from 1.0: they had no pill marks.
    var medication: MedicationArchive?

    private struct Version: Decodable { let version: Int }
    private struct Archive: Codable {
        let version: Int
        let entries: [DiaryEntry]
        let medication: MedicationArchive
    }

    static func decode(_ data: Data) throws -> DiaryBackup {
        let version = try JSONDecoder().decode(Version.self, from: data).version
        switch version {
        case 1, 2:
            return DiaryBackup(entries: try DiaryStore.decode(data), medication: nil)
        case currentVersion:
            let archive = try JSONDecoder().decode(Archive.self, from: data)
            guard archive.entries.allSatisfy(\.isValid),
                  Set(archive.entries.map(\.id)).count == archive.entries.count else {
                throw StorageError.invalidEntry
            }
            // Same checks and version-1 migration as the app's own pill file.
            let medication = try MedicationArchive.decode(archive.medication.encoded())
            return DiaryBackup(entries: archive.entries.sorted { $0.date > $1.date },
                               medication: medication)
        default:
            throw StorageError.unsupportedVersion
        }
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let medication = medication ?? .empty
        return try encoder.encode(Archive(version: Self.currentVersion,
                                          entries: entries.sorted { $0.date > $1.date },
                                          medication: MedicationArchive(slots: medication.slots,
                                                                        days: medication.days)))
    }

    /// The entries in the diary file's own format, for `DiaryStore.restore`.
    func diaryData() throws -> Data {
        try DiaryStore.encode(entries)
    }

    var pillMarkCount: Int {
        medication?.days.reduce(0) { $0 + $1.marks.count } ?? 0
    }
}

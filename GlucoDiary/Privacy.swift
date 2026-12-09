import SwiftUI
import CryptoKit
import CommonCrypto
import LocalAuthentication
import UniformTypeIdentifiers

// MARK: - Password-protected backup

enum BackupCryptoError: LocalizedError {
    case wrongPassword
    case damaged

    var errorDescription: String? {
        switch self {
        case .wrongPassword:
            String(localized: "Неверный пароль или файл повреждён. Дневник не изменён.")
        case .damaged:
            String(localized: "Файл зашифрованной копии повреждён. Дневник не изменён.")
        }
    }
}

/// An encrypted backup file: "GDENC1", 16-byte salt, PBKDF2 round count
/// (UInt32, big-endian), then AES-256-GCM (nonce + ciphertext + tag) of the
/// normal JSON backup. The header is authenticated too. The key exists only
/// while the file is being written or read; the password is never stored.
enum BackupCrypto {
    static let magic = Data("GDENC1".utf8)
    static let defaultRounds: UInt32 = 600_000
    static let minimumPasswordLength = 6
    static let fileExtension = "gdbackup"
    static let contentType = UTType(filenameExtension: fileExtension, conformingTo: .data) ?? .data

    static func isEncrypted(_ data: Data) -> Bool { data.starts(with: magic) }

    static func encrypt(_ plain: Data, password: String, rounds: UInt32 = defaultRounds) throws -> Data {
        var salt = Data(count: 16)
        let status = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        guard status == errSecSuccess else { throw BackupCryptoError.damaged }
        var header = magic + salt
        withUnsafeBytes(of: rounds.bigEndian) { header.append(contentsOf: $0) }
        let key = try deriveKey(password: password, salt: salt, rounds: rounds)
        let sealed = try AES.GCM.seal(plain, using: key, authenticating: header)
        guard let combined = sealed.combined else { throw BackupCryptoError.damaged }
        return header + combined
    }

    static func decrypt(_ data: Data, password: String) throws -> Data {
        let headerLength = magic.count + 16 + 4
        guard isEncrypted(data), data.count > headerLength + 28 else { throw BackupCryptoError.damaged }
        let bytes = Data(data)
        let header = bytes.prefix(headerLength)
        let salt = bytes.subdata(in: magic.count..<(magic.count + 16))
        let rounds = bytes.subdata(in: (magic.count + 16)..<headerLength)
            .reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        guard (1_000...10_000_000).contains(rounds) else { throw BackupCryptoError.damaged }
        let key = try deriveKey(password: password, salt: salt, rounds: rounds)
        do {
            let box = try AES.GCM.SealedBox(combined: bytes.suffix(from: headerLength))
            return try AES.GCM.open(box, using: key, authenticating: header)
        } catch {
            throw BackupCryptoError.wrongPassword
        }
    }

    private static func deriveKey(password: String, salt: Data, rounds: UInt32) throws -> SymmetricKey {
        let passwordData = Data(password.utf8)
        var key = Data(count: 32)
        let status = key.withUnsafeMutableBytes { keyBytes in
            salt.withUnsafeBytes { saltBytes in
                passwordData.withUnsafeBytes { passwordBytes in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                         passwordBytes.baseAddress?.assumingMemoryBound(to: CChar.self),
                                         passwordData.count,
                                         saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), rounds,
                                         keyBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), 32)
                }
            }
        }
        guard status == kCCSuccess else { throw BackupCryptoError.damaged }
        return SymmetricKey(data: key)
    }
}

// MARK: - Face ID lock

/// Optional lock: the diary is hidden behind Face ID / Touch ID / the iPhone
/// passcode whenever the app goes to the background. Off by default.
@MainActor
final class AppLock: ObservableObject {
    static let key = "appLockEnabled"

    @Published private(set) var isEnabled: Bool
    @Published private(set) var isLocked: Bool
    @Published var error: String?
    private var isAuthenticating = false
    /// One automatic prompt per return to the app; after a cancel the user
    /// taps the button, so the system dialog does not reopen in a loop.
    private var shouldPromptAutomatically: Bool

    init(defaults: UserDefaults = .standard) {
        let enabled = defaults.bool(forKey: Self.key)
        isEnabled = enabled
        isLocked = enabled
        shouldPromptAutomatically = enabled
    }

    /// "Face ID", "Touch ID" or the passcode, for labels.
    static var methodName: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return String(localized: "код-пароль")
        }
    }

    func lockIfEnabled() {
        if isEnabled {
            isLocked = true
            shouldPromptAutomatically = true
        }
    }

    /// Called when the app becomes active.
    func unlockAutomatically() async {
        guard shouldPromptAutomatically else { return }
        shouldPromptAutomatically = false
        await unlock()
    }

    func unlock() async {
        guard isLocked, !isAuthenticating else { return }
        // Passcode turned off in iOS after the lock was on: nothing could
        // ever unlock the diary, so the lock switches itself off.
        var check: NSError?
        if !LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &check),
           check?.domain == LAErrorDomain, check?.code == LAError.passcodeNotSet.rawValue {
            isEnabled = false
            UserDefaults.standard.set(false, forKey: Self.key)
            isLocked = false
            error = String(localized: "На iPhone выключен код-пароль, поэтому блокировка дневника отключена.")
            return
        }
        if await authenticate(reason: String(localized: "Открыть дневник")) { isLocked = false }
    }

    /// Turning the lock on needs one successful check first, so nobody locks
    /// themselves out of a device without a passcode.
    func setEnabled(_ enabled: Bool) async {
        error = nil
        if enabled {
            var authError: NSError?
            guard LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) else {
                error = String(localized: "На iPhone не настроен код-пароль, поэтому блокировку включить нельзя.")
                return
            }
            guard await authenticate(reason: String(localized: "Включить блокировку дневника")) else { return }
        }
        isEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.key)
        if !enabled { isLocked = false }
    }

    private func authenticate(reason: String) async -> Bool {
        isAuthenticating = true
        defer { isAuthenticating = false }
        let context = LAContext()
        context.localizedCancelTitle = String(localized: "Отмена")
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        } catch {
            return false
        }
    }
}

/// "Good morning" and friends, by the iPhone's clock.
enum Greeting {
    static func now(_ date: Date = .now, calendar: Calendar = .current) -> String {
        switch calendar.component(.hour, from: date) {
        case 5..<12: String(localized: "Доброе утро")
        case 12..<17: String(localized: "Добрый день")
        case 17..<23: String(localized: "Добрый вечер")
        default: String(localized: "Доброй ночи")
        }
    }
}

/// Covers the whole app while locked, and in the app switcher.
struct LockScreen: View {
    @EnvironmentObject private var lock: AppLock
    var body: some View {
        VStack(spacing: 20) {
            // Kept in the upper part: the Face ID panel appears mid-screen.
            Spacer().frame(maxHeight: 90)
            Image(systemName: "lock.fill")
                .font(.system(size: 44, weight: .semibold))
                .foregroundStyle(Theme.blue)
            VStack(spacing: 6) {
                Text(Greeting.now()).font(.title.bold())
                Text("Дневник закрыт").font(.headline).foregroundStyle(Theme.secondaryText)
            }
            .multilineTextAlignment(.center)
            Spacer()
            Text("Ваши данные хранятся только на этом iPhone.")
                .font(.body).foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
            Button {
                Task { await lock.unlock() }
            } label: {
                Label("Открыть с \(AppLock.methodName)", systemImage: "faceid")
            }
            .buttonStyle(PrimaryButtonStyle())
            .accessibilityIdentifier("lock.unlock")
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
    }
}

/// Shows the lock screen or the cover in its own window above everything
/// the app presents (sheets, file pickers), so nothing shows through.
@MainActor
final class LockWindowPresenter {
    enum Mode: Equatable { case none, locked, cover }
    static let shared = LockWindowPresenter()
    private var window: UIWindow?
    private var mode = Mode.none

    func show(_ mode: Mode, lock: AppLock) {
        guard mode != self.mode || (mode != .none && window == nil) else { return }
        guard mode != .none else {
            window?.isHidden = true
            window = nil
            self.mode = .none
            return
        }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
        let content: AnyView = mode == .locked
            ? AnyView(LockScreen().environmentObject(lock).tint(Theme.blue))
            : AnyView(PrivacyCover())
        let host = UIHostingController(rootView: content)
        host.view.accessibilityViewIsModal = true
        let window = self.window ?? UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.rootViewController = host
        window.isHidden = false
        self.window = window
        self.mode = mode
    }
}

/// Plain cover for the app switcher snapshot (no values visible).
struct PrivacyCover: View {
    var body: some View {
        ZStack {
            Theme.background
            VStack(spacing: 20) {
                Image(systemName: "lock.fill").font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(Theme.blue)
                Text(Greeting.now()).font(.title.bold())
                Spacer()
            }
            .padding(.top, 150)
        }
        .ignoresSafeArea()
    }
}

// MARK: - «Мои данные»

@MainActor
struct MyDataView: View {
    @EnvironmentObject private var store: DiaryStore
    @EnvironmentObject private var medications: MedicationStore
    @State private var confirmCSV = false
    @State private var csvDocument: CSVDocument?
    @State private var confirmDelete = false
    @State private var confirmDeleteAgain = false
    @State private var message: String?

    private var folder: URL { store.storageURL.deletingLastPathComponent() }
    private var files: [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
    }
    private var asideCopies: Int {
        files.filter { $0.lastPathComponent.contains("-before-restore-") }.count
    }
    private var totalSize: String {
        let bytes = files.compactMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }.reduce(0, +)
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
    private var pillMarks: Int { medications.days.reduce(0) { $0 + $1.marks.count } }

    var body: some View {
        Form {
            Section {
                LabeledContent("Записей", value: String(store.entries.count))
                if let first = store.entries.last?.date, let last = store.entries.first?.date {
                    LabeledContent("Период") {
                        Text("\(first.formatted(date: .abbreviated, time: .omitted)) – \(last.formatted(date: .abbreviated, time: .omitted))")
                    }
                }
                LabeledContent("Отметок таблеток", value: String(pillMarks))
                if asideCopies > 0 {
                    LabeledContent("Копий перед восстановлением", value: String(asideCopies))
                }
                LabeledContent("Объём на iPhone", value: totalSize)
            } header: { Text("Что хранится") }

            Section {
                Label("Только на этом iPhone, в папке приложения, с защитой данных iOS.", systemImage: "iphone")
                Label("Приложение не выходит в интернет: нет сервера, аккаунта, аналитики и рекламы.", systemImage: "wifi.slash")
                Label("Данные покидают iPhone, только когда вы сами сохраняете CSV или резервную копию.", systemImage: "hand.raised")
                Label("Виджеты видят только последний замер, итоги дня и отметки таблеток за сегодня. При включённой блокировке — ничего.", systemImage: "square.grid.2x2")
                Label("Резервная копия iPhone (iCloud или компьютер) может включать дневник. Это настраивается в iOS.", systemImage: "icloud")
                    .foregroundStyle(Theme.secondaryText)
            } header: { Text("Где и кто видит") }

            Section {
                Button("Таблица CSV", systemImage: "tablecells") { confirmCSV = true }
                    .disabled(store.entries.isEmpty && pillMarks == 0)
                BackupExportButton()
                RestoreBackupButton()
            } header: { Text("Забрать данные") } footer: {
                Text("CSV — для врача и таблиц. Резервная копия — чтобы восстановить дневник на этом или другом iPhone; лучше с паролем. Удаление приложения удаляет дневник, поэтому сохраняйте копию вне приложения.")
            }

            Section {
                Button("Удалить все данные", systemImage: "trash", role: .destructive) { confirmDelete = true }
                    .disabled(store.entries.isEmpty && pillMarks == 0 && asideCopies == 0)
            } footer: {
                Text("Удаляет записи, отметки таблеток и копии перед восстановлением с этого iPhone. Настройки остаются.")
            }
        }
        .v2Background()
        .navigationTitle("Мои данные")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Сохранить таблицу CSV?", isPresented: $confirmCSV, titleVisibility: .visible) {
            Button("Выбрать место сохранения") {
                csvDocument = CSVDocument(text: CSVExport.make(store.entries,
                                                               medication: medications.loadError == nil ? medications.archive : nil))
            }
        } message: {
            Text("Файл покинет приложение: в нём все записи, заметки, дозы и отметки таблеток. Он не зашифрован, и любой, у кого он окажется, сможет его прочитать.")
        }
        .fileExporter(isPresented: Binding(get: { csvDocument != nil }, set: { if !$0 { csvDocument = nil } }),
                      document: csvDocument, contentType: .commaSeparatedText,
                      defaultFilename: "GlucoDiary-\(Date.now.formatted(.iso8601.year().month().day().dateSeparator(.dash)))") { result in
            if case .failure(let error) = result, (error as NSError).code != NSUserCancelledError {
                message = error.localizedDescription
            }
        }
        .confirmationDialog("Удалить все данные с этого iPhone?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Удалить", role: .destructive) { confirmDeleteAgain = true }
        } message: {
            Text("Записей: \(store.entries.count), отметок таблеток: \(pillMarks). Если данные могут понадобиться, сначала сохраните резервную копию.")
        }
        .alert("Точно удалить? Отменить будет нельзя.", isPresented: $confirmDeleteAgain) {
            Button("Удалить всё", role: .destructive) { deleteAll() }
            Button("Отмена", role: .cancel) {}
        }
        .alert("Мои данные", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(message ?? "") }
    }

    private func deleteAll() {
        do {
            try store.deleteAll()
            try medications.deleteAll()
            WidgetSync.clearInbox()
            message = String(localized: "Все данные удалены с этого iPhone.")
        } catch {
            message = String(localized: "Не всё удалось удалить. \(error.localizedDescription)")
        }
    }
}

// MARK: - Password sheet

/// Asks for a backup password: twice when saving, once when opening.
struct BackupPasswordSheet: View {
    enum Mode { case create, open }
    let mode: Mode
    let onDone: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var repeated = ""
    @FocusState private var focused: Bool

    private var isValid: Bool {
        mode == .open ? !password.isEmpty
            : password.count >= BackupCrypto.minimumPasswordLength && password == repeated
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Пароль", text: $password)
                        .textContentType(mode == .create ? .newPassword : .password)
                        .focused($focused)
                        .accessibilityIdentifier("backup.password")
                    if mode == .create {
                        SecureField("Повторите пароль", text: $repeated)
                            .textContentType(.newPassword)
                            .accessibilityIdentifier("backup.passwordRepeat")
                    }
                } footer: {
                    if mode == .create {
                        Text("Не меньше \(BackupCrypto.minimumPasswordLength) символов. Пароль нигде не сохраняется: если вы его забудете, открыть копию будет невозможно.")
                    } else {
                        Text("Введите пароль, заданный при сохранении копии.")
                    }
                }
            }
            .v2Background()
            .navigationTitle(mode == .create ? "Пароль для копии" : "Зашифрованная копия")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(mode == .create ? "Сохранить" : "Открыть") {
                        let value = password
                        onDone(value)
                        dismiss()
                    }
                    .disabled(!isValid)
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium])
    }
}

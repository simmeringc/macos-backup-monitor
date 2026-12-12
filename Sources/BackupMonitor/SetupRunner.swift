import Foundation

/// Where setup keeps secrets. The backup scripts read them with /usr/bin/security, so setup
/// saves them with it too: an item that `security` created never asks before `security` reads it.
protocol SecretStore: Sendable {
    func exists(_ service: String) async -> Bool
    func read(_ service: String) async -> String?
    func save(_ secret: String, service: String) async throws
}

struct KeychainStore: SecretStore {
    enum Failure: LocalizedError {
        case notSaved(String, String)
        var errorDescription: String? {
            if case .notSaved(let service, let detail) = self {
                return "Keychain did not save \(service)" + (detail.isEmpty ? "." : ": \(detail)")
            }
            return nil
        }
    }

    func exists(_ service: String) async -> Bool {
        await Shell.run("/usr/bin/security", ["find-generic-password", "-s", service]).status == 0
    }

    func read(_ service: String) async -> String? {
        let result = await Shell.run("/usr/bin/security", ["find-generic-password", "-s", service, "-w"])
        guard result.status == 0 else { return nil }
        return result.output.hasSuffix("\n") ? String(result.output.dropLast()) : result.output
    }

    /// `security -i` reads the command from stdin, so the secret never appears in a process list.
    func save(_ secret: String, service: String) async throws {
        let command = Self.saveCommand(secret, service: service, account: NSUserName())
        let result = await Shell.run("/usr/bin/security", ["-i"], input: Data(command.utf8))
        let output = (result.output + result.errorOutput).trimmingCharacters(in: .whitespacesAndNewlines)
        // security -i exits 0 even when a command fails; it prints "<command>: returned <code>".
        if result.status != 0 || output.contains("returned") { throw Failure.notSaved(service, output) }
        guard await read(service) == secret else { throw Failure.notSaved(service, "it could not be read back") }
    }

    /// The line `security -i` runs. Inside double quotes it treats a backslash as an escape.
    static func saveCommand(_ secret: String, service: String, account: String) -> String {
        "add-generic-password -U -a \(quote(account)) -s \(quote(service)) -w \(quote(secret))\n"
    }

    static func quote(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

/// What setup acts on. `live` is this Mac; tests point it at a temporary home folder.
struct SetupEnvironment: Sendable {
    var home: URL
    var resticBinary: String?
    /// The installer and examples that ship in the app (Contents/Resources/backup).
    var backupFolder: URL?
    var secrets: any SecretStore
    /// Keep the repository password in this file instead of Keychain.
    var passwordFile: URL?
    /// Load the launchd jobs (which starts the first backup). Off in tests.
    var loadJobs = true

    static var live: SetupEnvironment {
        SetupEnvironment(home: Paths.home, resticBinary: findRestic(), backupFolder: Setup.installer?.deletingLastPathComponent(),
                         secrets: KeychainStore())
    }

    /// Homebrew's restic, on Apple silicon or Intel.
    static func findRestic() -> String? {
        ["/opt/homebrew/bin/restic", "/usr/local/bin/restic"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    var configDir: URL { home.appending(path: ".config/backup-monitor") }
    /// The settings already there (or the defaults), for the Keychain item names.
    var existingConfig: BackupConfig { BackupConfig.load(from: configDir.appending(path: "config"), home: home) }
    var homePath: String {
        var path = home.path(percentEncoded: false)
        if path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }
}

/// The tasks setup runs after the last step, in order.
enum SetupTask: Int, CaseIterable, Identifiable, Sendable {
    case restic, repository, secrets, settings, install
    var id: Int { rawValue }

    func title(for choice: SetupAnswers.Choice) -> String {
        switch self {
        case .restic: "Check restic"
        case .repository: choice == .create ? "Create the repository" : "Connect to the repository"
        case .secrets: "Check settings and save any new credentials"
        case .settings: "Write the settings"
        case .install: "Install the backup scripts and jobs"
        }
    }
}

enum SetupTaskState: Equatable, Sendable { case waiting, running, done, failed }

/// A setup task that failed: what to do about it, and restic's or the installer's own words.
struct SetupFailure: LocalizedError, Equatable, Sendable {
    let task: SetupTask
    let message: String
    var detail = ""
    var errorDescription: String? { message }
}

/// Runs setup: checks the repository (creating it if asked), saves the secrets, writes the
/// settings and installs the scripts and jobs. Each task reports through `progress`; the first
/// failure stops the run and nothing after it is changed.
struct SetupRunner: Sendable {
    let answers: SetupAnswers
    let environment: SetupEnvironment

    typealias Progress = @Sendable (SetupTask, SetupTaskState) async -> Void

    func run(progress: Progress) async throws(SetupFailure) {
        let restic = try await step(.restic, progress) { try await checkRestic() }
        var lock: SettingsLock?
        defer { lock?.release() }
        let keys = try await step(.repository, progress) {
            if let problem = answers.problems(for: .folders, home: environment.home).first {
                throw SetupFailure(task: .repository, message: problem)
            }
            // Connecting is read-only and may take a while. Only init needs the lock up front.
            if answers.choice == .create { lock = try SettingsLock.acquire(home: environment.home) }
            let original = environment.existingConfig
            let keys = try await openRepository(restic: restic)
            if lock == nil { lock = try SettingsLock.acquire(home: environment.home) }
            guard environment.existingConfig == original else {
                throw SetupFailure(task: .repository, message: "The settings changed while connecting. Reopen setup to continue.")
            }
            return keys
        }
        let staged = try await step(.secrets, progress) {
            let files = try prepareSettings(restic: restic)
            try await saveSecrets(keys)
            return files
        }
        try await step(.settings, progress) { try staged.apply() }
        try await step(.install, progress) { try await install() }
    }

    private func step<T>(_ task: SetupTask, _ progress: Progress, _ body: () async throws -> T) async throws(SetupFailure) -> T {
        await progress(task, .running)
        do {
            let value = try await body()
            await progress(task, .done)
            return value
        } catch let failure as SetupFailure {
            await progress(task, .failed)
            throw failure
        } catch {
            await progress(task, .failed)
            throw SetupFailure(task: task, message: error.localizedDescription)
        }
    }

    // MARK: - Tasks

    private func checkRestic() async throws -> String {
        guard let restic = environment.resticBinary, FileManager.default.isExecutableFile(atPath: restic) else {
            throw SetupFailure(task: .restic, message: "restic is not installed. Install it with Homebrew (brew install restic), then try again.")
        }
        let result = await Shell.run(restic, ["version"])
        guard result.status == 0 else {
            throw SetupFailure(task: .restic, message: "restic did not start.", detail: result.errorOutput)
        }
        return restic
    }

    struct Keys: Sendable { var keyID: String?; var key: String?; var password: String; var passwordFile: String? }

    /// The secrets to use: what was typed, or what Keychain already holds when a field was left empty.
    private func keys() async throws -> Keys {
        let config = environment.existingConfig
        var keys = Keys(password: answers.password)
        if let file = config.passwordFile {
            guard answers.usesPasswordFile, answers.choice == .connect, answers.password.isEmpty else {
                throw SetupFailure(task: .repository, message: "This repository uses a password file. Reopen setup to connect with that file.")
            }
            keys.passwordFile = file
        } else if answers.usesPasswordFile {
            throw SetupFailure(task: .repository, message: "The password settings changed. Reopen setup to continue.")
        } else if answers.password.isEmpty, answers.passwordSaved {
            guard let saved = await environment.secrets.read(config.keychainRepoPassword) else {
                throw SetupFailure(task: .repository, message: "The saved repository password could not be read from Keychain. Enter it again.")
            }
            keys.password = saved
        }
        if answers.needsStorageKey {
            keys.keyID = answers.keyID.trimmingCharacters(in: .whitespaces)
            keys.key = answers.key
            if keys.keyID?.isEmpty ?? true, answers.keySaved { keys.keyID = await environment.secrets.read(config.keychainKeyID) }
            if keys.key?.isEmpty ?? true, answers.keySaved { keys.key = await environment.secrets.read(config.keychainKey) }
            guard keys.keyID?.isEmpty == false, keys.key?.isEmpty == false else {
                throw SetupFailure(task: .repository, message: "The saved storage key could not be read from Keychain. Enter the key ID and key again.")
            }
        }
        return keys
    }

    /// restic's environment for the repository, with the secrets passed as variables.
    func resticEnvironment(_ keys: Keys) -> [String: String] {
        var env = ["RESTIC_REPOSITORY": answers.repository, "RESTIC_PASSWORD": keys.password,
                   "RESTIC_PASSWORD_FILE": keys.passwordFile ?? "", "RESTIC_PASSWORD_COMMAND": "", "HOME": environment.homePath]
        let repo = answers.repository
        if repo.hasPrefix("s3:") {
            env["AWS_ACCESS_KEY_ID"] = keys.keyID ?? ""
            env["AWS_SECRET_ACCESS_KEY"] = keys.key ?? ""
        } else if repo.hasPrefix("b2:") {
            env["B2_ACCOUNT_ID"] = keys.keyID ?? ""
            env["B2_ACCOUNT_KEY"] = keys.key ?? ""
        }
        return env
    }

    private func openRepository(restic: String) async throws -> Keys {
        let keys = try await keys()
        let env = resticEnvironment(keys)
        let arguments = answers.choice == .create ? ["init"] : ["cat", "config", "--no-lock"]
        let result = await Shell.run(restic, arguments, environment: env)
        guard result.status != 0 else { return keys }
        let detail = (result.errorOutput + result.output).trimmingCharacters(in: .whitespacesAndNewlines)
        throw SetupFailure(task: .repository, message: Self.explain(detail, choice: answers.choice), detail: detail)
    }

    /// restic's error in plain words, with what to do next.
    static func explain(_ output: String, choice: SetupAnswers.Choice) -> String {
        let text = output.lowercased()
        func has(_ words: String...) -> Bool { words.contains { text.contains($0) } }
        if has("config file already exists", "repository master key and config already initialized") {
            return "There is already a backup repository at this location. Go back to Password and choose Connect to an existing repository."
        }
        if has("wrong password", "no key found") { return "The password does not open this repository. Check it and try again." }
        if has("nosuchbucket", "bucket does not exist", "specified bucket does not exist") {
            return "The bucket was not found. Check its name and endpoint on the Storage step."
        }
        if has("accessdenied", "access denied", "invalidaccesskeyid", "signaturedoesnotmatch", "unauthorized", "403") {
            return "The storage refused the key. Check the key ID and key, and that the key is allowed to use this bucket."
        }
        if has("no such host", "dial tcp", "i/o timeout", "network is unreachable", "connection refused") {
            return "The storage could not be reached. Check the endpoint and the internet connection."
        }
        if has("is there a repository", "unable to open config file", "does not exist", "no such file or directory") {
            return choice == .connect
                ? "No backup repository was found at this location. Check the location, or choose Create a new repository."
                : "The repository could not be created at this location. Check that the folder or bucket exists and can be written."
        }
        return choice == .create ? "restic could not create the repository." : "restic could not open the repository."
    }

    private func saveSecrets(_ keys: Keys) async throws {
        let config = environment.existingConfig
        if let file = environment.passwordFile, keys.passwordFile == nil {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((keys.password + "\n").utf8).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path(percentEncoded: false))
        } else if keys.passwordFile == nil, !answers.password.isEmpty {
            try await environment.secrets.save(keys.password, service: config.keychainRepoPassword)
        }
        if answers.needsStorageKey {
            if !answers.keyID.isEmpty, let id = keys.keyID { try await environment.secrets.save(id, service: config.keychainKeyID) }
            if !answers.key.isEmpty, let key = keys.key { try await environment.secrets.save(key, service: config.keychainKey) }
        }
    }

    /// config (from the example, or the file already there), backup-paths and excludes.
    private func prepareSettings(restic: String) throws -> StagedSettings {
        let dir = environment.configDir
        let configURL = dir.appending(path: "config")
        let base = FileManager.default.fileExists(atPath: configURL.path)
            ? try String(contentsOf: configURL, encoding: .utf8)
            : environment.backupFolder.flatMap { try? String(contentsOf: $0.appending(path: "examples/config"), encoding: .utf8) } ?? ""
        let values = answers.configValues(home: environment.homePath, resticBinary: restic,
                                          passwordFile: answers.usesPasswordFile ? nil : environment.passwordFile?.path(percentEncoded: false))
        let text = try ConfigWriter.update(base, with: values, home: environment.homePath)
        return try StagedSettings(directory: dir, config: text, paths: answers.backupPathsText, excludes: answers.excludesText)
    }

    /// The installer's arguments: `--no-load` for tests, `--no-first-run` to load the jobs without
    /// starting a backup at once.
    static func installerArguments(loadJobs: Bool, runFirstBackup: Bool) -> [String] {
        var arguments = ["install"]
        if !loadJobs { arguments.append("--no-load") }
        if loadJobs && !runFirstBackup { arguments.append("--no-first-run") }
        return arguments
    }

    private func install() async throws {
        guard let installer = environment.backupFolder?.appending(path: "install.sh") else {
            throw SetupFailure(task: .install, message: "The installer is missing from the app. Download Restic Pilot again.")
        }
        let arguments = Self.installerArguments(loadJobs: environment.loadJobs, runFirstBackup: answers.runFirstBackup)
        let result = await Shell.run(installer.path(percentEncoded: false), arguments, environment: ["HOME": environment.homePath])
        guard result.status == 0 else {
            let detail = (result.output + "\n" + result.errorOutput).trimmingCharacters(in: .whitespacesAndNewlines)
            let firstError = result.errorOutput.split(separator: "\n").first { $0.contains("error:") }
                .map { $0.replacingOccurrences(of: "error:", with: "").trimmingCharacters(in: .whitespaces) }
            throw SetupFailure(task: .install, message: firstError.map { "The installer stopped: \($0)." } ?? "The installer stopped.", detail: detail)
        }
        if Setup.reloadDeferred(result.output) {
            throw SetupFailure(task: .install, message: Setup.pendingMessage)
        }
    }
}

/// Prepare every change on the same volume before replacing any live settings.
/// The caller holds SettingsLock, so the backup cannot see a partial update.
final class StagedSettings {
    private struct Change {
        let target: URL, staged: URL, previous: URL?
    }
    private let staging: URL
    private var changes: [Change] = []
    private var keepRecoveryCopy = false

    init(directory: URL, config: String?, paths: String?, excludes: String?) throws {
        let fm = FileManager.default
        staging = directory.appending(path: ".settings-\(UUID().uuidString)")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do {
            // Install exclusions before any wider folder selection, then switch the destination last.
            for (name, text) in [("excludes", excludes), ("backup-paths", paths), ("config", config)] {
                guard let text else { continue }
                let target = directory.appending(path: name)
                let staged = staging.appending(path: name)
                let backup = staging.appending(path: name + ".previous")
                let existed = fm.fileExists(atPath: target.path)
                if existed {
                    let attributes = try fm.attributesOfItem(atPath: target.path)
                    guard attributes[.type] as? FileAttributeType == .typeRegular, fm.isWritableFile(atPath: target.path) else {
                        throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: target.path])
                    }
                    try fm.copyItem(at: target, to: backup)
                }
                try Data(text.utf8).write(to: staged, options: .withoutOverwriting)
                try fm.setAttributes([.posixPermissions: name == "config" ? 0o600 : 0o644], ofItemAtPath: staged.path)
                changes.append(Change(target: target, staged: staged, previous: existed ? backup : nil))
            }
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    func apply() throws {
        func replace(_ file: URL, _ target: URL) throws {
            if rename(file.path, target.path) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        var applied: [Change] = []
        do {
            for change in changes {
                try replace(change.staged, change.target)
                applied.append(change)
            }
        } catch {
            for change in applied.reversed() {
                do {
                    if let previous = change.previous { try replace(previous, change.target) }
                    else { try FileManager.default.removeItem(at: change.target) }
                } catch { keepRecoveryCopy = true }
            }
            if keepRecoveryCopy {
                throw NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileWriteUnknown.rawValue,
                              userInfo: [NSLocalizedDescriptionKey: "Could not restore all settings. Recovery copies remain in \(staging.path)."])
            }
            throw error
        }
    }

    deinit {
        if !keepRecoveryCopy { try? FileManager.default.removeItem(at: staging) }
    }
}

import Foundation
import Testing
@testable import BackupMonitor

/// Secrets kept in memory, so no test reads or writes the real Keychain.
actor MemorySecrets: SecretStore {
    var items: [String: String] = [:]
    func exists(_ service: String) async -> Bool { items[service] != nil }
    func read(_ service: String) async -> String? { items[service] }
    func save(_ secret: String, service: String) async throws { items[service] = secret }
}

actor TaskLog {
    var events: [String] = []
    func add(_ task: SetupTask, _ state: SetupTaskState) { events.append("\(task) \(state)") }
}

/// Setup from start to finish against a throwaway local restic repository, in a temporary home
/// folder. The installer runs with HOME pointed there and --no-load, so the real settings,
/// scripts, launchd jobs and Keychain are never touched. Skipped when restic is not installed.
@Suite(.serialized) struct SetupEndToEnd {
    static let repoRoot = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    struct Sandbox {
        let root: URL
        var home: URL { root.appending(path: "home") }
        var repository: URL { root.appending(path: "repository") }
        var bin: URL { home.appending(path: ".local/bin") }
        var env: [String: String] { ["HOME": home.path(percentEncoded: false), "BACKUP_MONITOR_CONFIG_DIR": ""] }

        init() throws {
            root = FileManager.default.temporaryDirectory.appending(path: "bm-setup-\(UUID().uuidString)")
            let fm = FileManager.default
            try fm.createDirectory(at: home.appending(path: "Documents"), withIntermediateDirectories: true)
            try fm.createDirectory(at: home.appending(path: ".config"), withIntermediateDirectories: true)
            try "hello\n".write(to: home.appending(path: "Documents/note.txt"), atomically: true, encoding: .utf8)
            try "skip me\n".write(to: home.appending(path: "Documents/scratch.tmp"), atomically: true, encoding: .utf8)
            // The monthly restore test, which runs after the first backup, compares files of 1 KB or
            // more that are older than the snapshot.
            for index in 1...3 {
                let settings = home.appending(path: ".config/app-\(index).conf")
                try String(repeating: "setting=\(index)\n", count: 400).write(to: settings, atomically: true, encoding: .utf8)
                try fm.setAttributes([.modificationDate: Date.now.addingTimeInterval(-86_400)], ofItemAtPath: settings.path(percentEncoded: false))
            }
        }

        func environment(secrets: MemorySecrets, restic: String) -> SetupEnvironment {
            SetupEnvironment(home: home, resticBinary: restic, backupFolder: SetupEndToEnd.repoRoot.appending(path: "backup"),
                             secrets: secrets, passwordFile: home.appending(path: ".config/backup-monitor/repository-password"),
                             loadJobs: false)
        }

        func answers(_ choice: SetupAnswers.Choice, password: String) -> SetupAnswers {
            var answers = SetupAnswers(host: "test-mac", excludes: "# test rules\n*.tmp\n")
            answers.storage = .other
            answers.otherRepository = repository.path(percentEncoded: false)
            answers.choice = choice
            answers.password = password
            answers.confirmation = password
            return answers
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    @Test func setsUpInstallsAndBacksUp() async throws {
        guard let restic = SetupEnvironment.findRestic() else { return }
        let box = try Sandbox()
        defer { box.remove() }
        let secrets = MemorySecrets()
        let log = TaskLog()
        let password = "correct horse battery staple"

        try await SetupRunner(answers: box.answers(.create, password: password), environment: box.environment(secrets: secrets, restic: restic))
            .run { task, state in await log.add(task, state) }
        #expect(await log.events == SetupTask.allCases.flatMap { ["\($0) running", "\($0) done"] })

        // The settings, written from the example config.
        let configDir = box.home.appending(path: ".config/backup-monitor")
        let config = BackupConfig.load(from: configDir.appending(path: "config"), home: box.home)
        #expect(config.repository == box.repository.path(percentEncoded: false))
        #expect(config.host == "test-mac")
        #expect(config.passwordFile == configDir.appending(path: "repository-password").path(percentEncoded: false))
        let configText = try String(contentsOf: configDir.appending(path: "config"), encoding: .utf8)
        #expect(configText.contains("# Retention:"), "the example's comments should be kept")
        #expect(try String(contentsOf: configDir.appending(path: "excludes"), encoding: .utf8) == "# test rules\n*.tmp\n")
        let mode = try FileManager.default.attributesOfItem(atPath: configDir.appending(path: "config").path(percentEncoded: false))[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(await secrets.items.isEmpty, "a password file setup saves nothing in Keychain")

        // The scripts and jobs, installed into the temporary home.
        for name in ["restic-data", "restic-data-backup", "restic-data-config", "restic-data-watchdog"] {
            #expect(FileManager.default.isExecutableFile(atPath: box.bin.appending(path: name).path(percentEncoded: false)))
        }
        let plist = box.home.appending(path: "Library/LaunchAgents/com.simmeringc.restic-data-backup.plist")
        let job = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any]
        #expect(job?["StartInterval"] as? Int == 3600)

        // A real backup through the installed script, with alerts kept out of the real app.
        let notify = box.bin.appending(path: "restic-data-notify")
        try "#!/bin/zsh\nprint -r -- \"$*\" >> \"$HOME/alerts\"\n".write(to: notify, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: notify.path(percentEncoded: false))
        let backup = await Shell.run(box.bin.appending(path: "restic-data-backup").path(percentEncoded: false), [], environment: box.env)
        let status = try String(contentsOf: box.home.appending(path: "Library/Logs/restic-data/\(config.scope)/status.log"), encoding: .utf8)
        #expect(backup.status == 0, "\(status)\n\(backup.errorOutput)")
        #expect(status.contains("START backup home"))
        #expect(status.contains("OK   snapshot "))
        #expect(status.contains("OK   restore test  3 files matched"), "\(status)")
        let alerts = try? String(contentsOf: box.home.appending(path: "alerts"), encoding: .utf8)
        #expect(alerts == nil, "no alert should go out: \(alerts ?? "")")

        let snapshots = await Shell.run(box.bin.appending(path: "restic-data").path(percentEncoded: false),
                                        ["snapshots", "--json", "--no-lock"], environment: box.env)
        #expect(snapshots.status == 0)
        let archive = LocalArchive(folder: box.repository, passwordFile: configDir.appending(path: "repository-password"), binary: restic)
        let history = try await Restic.snapshots(source: archive)
        let newest = try #require(history.first)
        #expect(newest.source == archive)
        let root = newest.browserRoot(home: box.home.path(percentEncoded: false))
        let listing = try await Restic.list(newest, directory: root)
        #expect(listing.exists)
        #expect(!listing.children.isEmpty)
        let found = try await Restic.find("backup-paths", in: newest)
        #expect(found.contains { $0.hasSuffix("/backup-paths") })
        #expect(try await Restic.find("no-such-test-file-112358", in: newest).isEmpty)
        #expect(snapshots.output.contains("\"hostname\":\"test-mac\""))
        let files = await Shell.run(box.bin.appending(path: "restic-data").path(percentEncoded: false),
                                    ["ls", "latest", "--no-lock"], environment: box.env)
        #expect(files.output.contains("Documents/note.txt"))
        #expect(!files.output.contains("scratch.tmp"), "the skip rules should apply")
    }

    @Test func refusesTheWrongPasswordAndChangesNothing() async throws {
        guard let restic = SetupEnvironment.findRestic() else { return }
        let box = try Sandbox()
        defer { box.remove() }
        let init_ = await Shell.run(restic, ["init"], environment: ["RESTIC_REPOSITORY": box.repository.path(percentEncoded: false),
                                                                    "RESTIC_PASSWORD": "the real password", "HOME": box.home.path(percentEncoded: false)])
        #expect(init_.status == 0)
        let environment = box.environment(secrets: MemorySecrets(), restic: restic)

        do {
            try await SetupRunner(answers: box.answers(.connect, password: "not the password"), environment: environment).run { _, _ in }
            Issue.record("the wrong password was accepted")
        } catch {
            #expect(error.task == .repository)
            #expect(error.message.contains("password does not open"))
        }
        do {
            try await SetupRunner(answers: box.answers(.create, password: "another long password"), environment: environment).run { _, _ in }
            Issue.record("a second repository was created over the first")
        } catch {
            #expect(error.task == .repository)
            #expect(error.message.contains("already a backup repository"))
        }
        #expect(!FileManager.default.fileExists(atPath: box.home.appending(path: ".config/backup-monitor").path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: box.bin.path(percentEncoded: false)))

        try await SetupRunner(answers: box.answers(.connect, password: "the real password"), environment: environment).run { _, _ in }
        #expect(FileManager.default.fileExists(atPath: box.bin.appending(path: "restic-data-backup").path(percentEncoded: false)))
    }

    @Test func keychainSetupSavesTheSecretsInTheStore() async throws {
        guard let restic = SetupEnvironment.findRestic() else { return }
        let box = try Sandbox()
        defer { box.remove() }
        let secrets = MemorySecrets()
        var environment = box.environment(secrets: secrets, restic: restic)
        environment.passwordFile = nil
        // The real installer checks Keychain item presence for this mode, even with --no-load.
        let installer = box.root.appending(path: "install.sh")
        try "#!/bin/zsh\nexit 0\n".write(to: installer, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: installer.path)
        environment.backupFolder = box.root
        try await SetupRunner(answers: box.answers(.create, password: "a keychain password"), environment: environment).run { _, _ in }
        #expect(await secrets.items == ["restic-data-repo": "a keychain password"])
        let config = BackupConfig.load(from: box.home.appending(path: ".config/backup-monitor/config"), home: box.home)
        #expect(config.passwordFile == nil)
    }

    @Test func reportsAMissingRestic() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        var environment = box.environment(secrets: MemorySecrets(), restic: "/nonexistent/restic")
        environment.resticBinary = nil
        do {
            try await SetupRunner(answers: box.answers(.create, password: "long enough password"), environment: environment).run { _, _ in }
            Issue.record("setup ran without restic")
        } catch {
            #expect(error.task == .restic)
            #expect(error.message.contains("brew install restic"))
        }
    }

    @Test func setupLockStopsChangesBeforeOpeningARepository() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let secrets = MemorySecrets()
        let environment = box.environment(secrets: secrets, restic: "/usr/bin/true")
        let lock = try SettingsLock.acquire(home: box.home)
        defer { lock.release() }
        do {
            try await SetupRunner(answers: box.answers(.create, password: "test password"), environment: environment).run { _, _ in }
            Issue.record("setup continued despite the busy settings lock")
        } catch {
            #expect(error.task == .repository)
            #expect(error.message == SettingsLock.Failure.busy.localizedDescription)
        }
        #expect(await secrets.items.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: environment.configDir.path))
    }

    @Test func aFailedConfigWriteRollsBackPathsAndExcludes() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let dir = box.home.appending(path: ".config")
        let paths = dir.appending(path: "backup-paths")
        let excludes = dir.appending(path: "excludes")
        try "Documents\n".write(to: paths, atomically: true, encoding: .utf8)
        try "original\n".write(to: excludes, atomically: true, encoding: .utf8)
        let staged = try StagedSettings(directory: dir, config: "new", paths: ".\n", excludes: "changed\n")
        // A directory in place of the final file makes the third rename fail.
        try FileManager.default.createDirectory(at: dir.appending(path: "config"), withIntermediateDirectories: false)
        #expect(throws: (any Error).self) { try staged.apply() }
        #expect(try String(contentsOf: paths, encoding: .utf8) == "Documents\n")
        #expect(try String(contentsOf: excludes, encoding: .utf8) == "original\n")
    }

    @Test func aReadOnlyConnectionCannotCommitOverNewSettings() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let secrets = MemorySecrets()
        let restic = box.root.appending(path: "restic")
        try """
            #!/bin/zsh
            [[ $1 == version ]] && exit 0
            print 'RESTIC_HOST=changed' > "$HOME/.config/backup-monitor/config"
            """.write(to: restic, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: restic.path)
        let environment = box.environment(secrets: secrets, restic: restic.path)
        try FileManager.default.createDirectory(at: environment.configDir, withIntermediateDirectories: true)
        do {
            try await SetupRunner(answers: box.answers(.connect, password: "test password"), environment: environment).run { _, _ in }
            Issue.record("setup overwrote the changed configuration")
        } catch {
            #expect(error.task == .repository)
            #expect(error.message.contains("changed while connecting"))
        }
        #expect(environment.existingConfig.host == "changed")
        #expect(await secrets.items.isEmpty)
    }

    @Test func setupReusesAConfiguredPasswordFileAndReportsDeferredInstall() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let secrets = MemorySecrets()
        // Stub both executables. No keychain, launchd or real repository is involved.
        let restic = box.root.appending(path: "restic")
        let installer = box.root.appending(path: "install.sh")
        try """
            #!/bin/zsh
            [[ $1 == version ]] && exit 0
            [[ $1 == cat && $RESTIC_PASSWORD_FILE == "$HOME/test-file" && -z $RESTIC_PASSWORD ]]
            """.write(to: restic, atomically: true, encoding: .utf8)
        try "#!/bin/zsh\nprint '  waiting  backup: a backup is running'\n".write(to: installer, atomically: true, encoding: .utf8)
        for tool in [restic, installer] {
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        }
        let environment = SetupEnvironment(home: box.home, resticBinary: restic.path, backupFolder: box.root,
                                           secrets: secrets, loadJobs: false)
        try FileManager.default.createDirectory(at: environment.configDir, withIntermediateDirectories: true)
        let file = box.home.appending(path: "test-file")
        try "test fixture".write(to: file, atomically: true, encoding: .utf8)
        let config = "RESTIC_PASSWORD_FILE=\"$HOME/test-file\"\nRESTIC_REPOSITORY=\"/Volumes/Test\"\n"
        try config.write(to: environment.configDir.appending(path: "config"), atomically: true, encoding: .utf8)
        var answers = SetupAnswers.from(config: environment.existingConfig, paths: ".\n", excludes: "")
        #expect(answers.problems(for: .password, home: box.home).isEmpty)
        answers.password = "different test value"
        #expect(!answers.problems(for: .password, home: box.home).isEmpty)
        answers.password = ""
        do {
            try await SetupRunner(answers: answers, environment: environment).run { _, _ in }
            Issue.record("the deferred installation claimed success")
        } catch {
            #expect(error.task == .install)
            #expect(error.message == Setup.pendingMessage)
        }
        #expect(await secrets.items.isEmpty)
        #expect(try String(contentsOf: file, encoding: .utf8) == "test fixture")
        #expect(environment.existingConfig.passwordFile == file.path)
        try SettingsLock.acquire(home: box.home).release()
    }
}

/// "Run the first backup now": on by default, and only a load-time choice, never a setting on disk.
@Suite struct FirstBackupChoice {
    @Test func onByDefault() {
        #expect(SetupAnswers(host: "mac").runFirstBackup)
    }

    @Test func installerArgumentsFollowTheChoice() {
        #expect(SetupRunner.installerArguments(loadJobs: true, runFirstBackup: true) == ["install"])
        #expect(SetupRunner.installerArguments(loadJobs: true, runFirstBackup: false) == ["install", "--no-first-run"])
        // Tests and the screenshot renderer load nothing, so the choice has nothing to skip.
        #expect(SetupRunner.installerArguments(loadJobs: false, runFirstBackup: true) == ["install", "--no-load"])
        #expect(SetupRunner.installerArguments(loadJobs: false, runFirstBackup: false) == ["install", "--no-load"])
    }

    @Test func notWrittenToTheConfig() {
        var answers = SetupAnswers(host: "mac")
        answers.runFirstBackup = false
        let keys = answers.configValues(home: "/Users/alex", resticBinary: "/opt/homebrew/bin/restic", passwordFile: nil).map(\.0)
        #expect(!keys.contains { $0.localizedCaseInsensitiveContains("FIRST") })
    }
}

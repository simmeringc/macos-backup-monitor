import SwiftUI

/// Edit Settings: the choices from setup that can change without a new connection test. The
/// storage and password are changed by running setup again, which tests them first.
struct SettingsEditor: View {
    @Environment(BackupModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var answers: SetupAnswers
    @State private var original: SetupAnswers
    @State private var checkSubset: String
    @State private var restoreFiles: Int
    @State private var saving = false
    @State private var failure: String?
    @State private var showProblems = false
    let recommended: String
    /// Open with the skip rules unfolded (the Exclusions section's "Edit…").
    let expandSkipRules: Bool

    init(expandSkipRules: Bool = false) {
        self.expandSkipRules = expandSkipRules
        let config = Paths.config
        let loaded = SetupAnswers.from(config: config,
                                       paths: try? String(contentsOf: Paths.backupPathsFile, encoding: .utf8),
                                       excludes: try? String(contentsOf: Paths.excludesFile, encoding: .utf8))
        _answers = State(initialValue: loaded)
        _original = State(initialValue: loaded)
        _checkSubset = State(initialValue: config.checkSubset)
        _restoreFiles = State(initialValue: config.restoreTestFiles)
        recommended = Setup.installer.flatMap {
            try? String(contentsOf: $0.deletingLastPathComponent().appending(path: "examples/excludes"), encoding: .utf8)
        } ?? ""
    }

    private var problems: [String] {
        var list = [SetupStep.mac, .folders, .schedule].flatMap { answers.problems(for: $0) }
        if checkSubset.range(of: "^[0-9]+(\\.[0-9]+)?%$", options: .regularExpression) == nil {
            list.append("The monthly check takes a percentage, such as 5%.")
        }
        return list
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Edit Settings").font(.title2.weight(.semibold))
                Text("Changes apply from the next backup.").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 18)
            Form {
                Section {
                    LabeledContent("Storage", value: Paths.config.destination)
                    LabeledContent("restic location") {
                        Text(Paths.config.repository).font(.callout.monospaced()).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                    }
                    Button("Change Storage or Password…") {
                        dismiss()
                        model.setupActive = true
                    }
                    .buttonStyle(.link)
                } header: {
                    Text("Repository")
                } footer: {
                    SectionNote("Moving to other storage or a new password runs setup again, which tests the connection before anything is saved.")
                }
                HostFields(answers: $answers)
                if answers.host != original.host {
                    Section {
                        Label("Snapshots made under \(original.host) stay in the repository, but cleanup and the restore test will only look at snapshots named \(answers.host).",
                              systemImage: "exclamationmark.triangle.fill")
                            .symbolRenderingMode(.multicolor).fixedSize(horizontal: false, vertical: true)
                    }
                }
                FolderFields(answers: $answers, home: Paths.home, recommended: recommended, expandSkipRules: expandSkipRules)
                ScheduleFields(answers: $answers)
                Section {
                    TextField("Data check", text: $checkSubset, prompt: Text("5%"))
                    Stepper(value: $restoreFiles, in: 1...100) {
                        LabeledContent("Restore test", value: "\(restoreFiles) random file\(restoreFiles == 1 ? "" : "s")")
                    }
                } header: {
                    Text("Monthly checks")
                } footer: {
                    SectionNote("Once a month restic downloads this share of the backup and verifies it, then restores a few files and compares them with the originals. Downloads can cost money, so keep the share small.")
                }
                if showProblems && !problems.isEmpty || failure != nil {
                    Section {
                        ProblemList(problems: showProblems ? problems : [])
                        if let failure { Label(failure, systemImage: "xmark.octagon.fill").foregroundStyle(.red) }
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if saving { ProgressView().controlSize(.small); Text("Saving and updating the jobs…").foregroundStyle(.secondary) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { Task { await save() } }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(saving)
            }
            .controlSize(.large)
            .padding(16)
        }
        .frame(width: 620, height: 720)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func save() async {
        guard problems.isEmpty else { showProblems = true; return }
        saving = true
        failure = nil
        defer { saving = false }
        do {
            let home = Paths.home.path(percentEncoded: false).replacingOccurrences(of: "/$", with: "", options: .regularExpression)
            let text = try String(contentsOf: Paths.configFile, encoding: .utf8)
            var values: [(String, String)] = [("RESTIC_HOST", answers.host.trimmingCharacters(in: .whitespaces)),
                                              ("BACKUP_INTERVAL_MINUTES", "\(answers.intervalMinutes)"),
                                              ("WATCHDOG_HOURS", "\(answers.watchdogHours)"),
                                              ("CHECK_SUBSET", checkSubset),
                                              ("RESTORE_TEST_FILES", "\(restoreFiles)")]
            // Retention is written only when changed, so a value such as 1y6m is not rewritten in days.
            if answers.keepAllDays != original.keepAllDays { values.append(("KEEP_HOURLY", "\(answers.keepAllDays)d")) }
            if answers.keepDailyDays != original.keepDailyDays { values.append(("KEEP_DAILY", "\(answers.keepDailyDays)d")) }
            let updated = try ConfigWriter.update(text, with: values, home: home)
            if updated != text { try Self.write(updated, to: Paths.configFile, mode: 0o600) }
            if answers.wholeHome != original.wholeHome || answers.folders != original.folders {
                try Self.write(answers.backupPathsText, to: Paths.backupPathsFile, mode: 0o644)
            }
            if answers.excludes != original.excludes {
                try Self.write(answers.excludesText, to: Paths.excludesFile, mode: 0o644)
            }
        } catch {
            failure = "The settings could not be saved: \(error.localizedDescription)"
            return
        }
        // The schedule lives in the backup job's plist, so the installer rewrites and reloads it.
        if let result = await Setup.install(), result.status != 0 {
            let reason = result.errorOutput.split(separator: "\n").first.map(String.init) ?? "exit \(result.status)"
            failure = "The settings were saved, but the jobs were not updated: \(reason)"
            return
        }
        await model.refresh()
        dismiss()
    }

    private static func write(_ text: String, to url: URL, mode: Int) throws {
        try Data(text.utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path(percentEncoded: false))
    }
}

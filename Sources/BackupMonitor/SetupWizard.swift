import AppKit
import SwiftUI

/// The state of the setup window: the answers, the step shown, and the run at the end.
@MainActor @Observable
final class SetupFlow {
    var answers: SetupAnswers
    var step: SetupStep = .welcome
    /// The furthest step reached; the sidebar can go back to any step up to it.
    private(set) var reached: SetupStep = .welcome
    /// Problems show only after Continue was pressed once on the step.
    var showProblems = false
    private(set) var resticPath: String?
    private(set) var tasks: [SetupTask: SetupTaskState] = [:]
    private(set) var failure: SetupFailure?
    private(set) var running = false
    private(set) var finished = false
    /// True when setup runs again over existing settings.
    let rerun: Bool
    let environment: SetupEnvironment

    init(environment: SetupEnvironment = .live, rerun: Bool = false) {
        self.environment = environment
        self.rerun = rerun
        let recommended = environment.backupFolder
            .flatMap { try? String(contentsOf: $0.appending(path: "examples/excludes"), encoding: .utf8) } ?? ""
        if rerun {
            let config = environment.existingConfig
            let dir = environment.configDir
            answers = SetupAnswers.from(config: config,
                                        paths: try? String(contentsOf: dir.appending(path: "backup-paths"), encoding: .utf8),
                                        excludes: try? String(contentsOf: dir.appending(path: "excludes"), encoding: .utf8))
        } else {
            answers = SetupAnswers(excludes: recommended)
        }
        resticPath = environment.resticBinary
        self.recommendedExcludes = recommended
        Task { await checkSaved() }
    }

    let recommendedExcludes: String

    /// Whether Keychain already holds a password or key, so the fields can be left empty.
    func checkSaved() async {
        let config = environment.existingConfig
        let keyID = await environment.secrets.exists(config.keychainKeyID)
        let key = await environment.secrets.exists(config.keychainKey)
        answers.keySaved = keyID && key
        if !answers.usesPasswordFile {
            answers.passwordSaved = await environment.secrets.exists(config.keychainRepoPassword)
        }
    }

    func recheckRestic() { resticPath = SetupEnvironment.findRestic() }

    var problems: [String] { answers.problems(for: step, home: environment.home) }

    func goForward() {
        if step == .welcome, resticPath == nil { showProblems = true; return }
        guard problems.isEmpty else { showProblems = true; return }
        showProblems = false
        if let next = SetupStep(rawValue: step.rawValue + 1) {
            step = next
            if next.rawValue > reached.rawValue { reached = next }
        }
    }

    func goBack() {
        showProblems = false
        if let previous = SetupStep(rawValue: step.rawValue - 1) { step = previous }
    }

    func canOpen(_ target: SetupStep) -> Bool { target.rawValue <= reached.rawValue && !running }

    func state(of task: SetupTask) -> SetupTaskState { tasks[task] ?? .waiting }

    /// For the screenshot renderer: show the last step part-way through, failed or finished.
    func show(step: SetupStep, tasks: [SetupTask: SetupTaskState] = [:], failure: SetupFailure? = nil,
              finished: Bool = false, problems: Bool = false) {
        self.step = step
        reached = step
        self.tasks = tasks
        self.failure = failure
        self.finished = finished
        running = tasks.values.contains(.running)
        showProblems = problems
    }

    func run(model: BackupModel) async {
        guard !running, !model.settingsBusy else { return }
        running = true
        failure = nil
        tasks = [:]
        var environment = self.environment
        environment.resticBinary = resticPath
        let runner = SetupRunner(answers: answers, environment: environment)
        do {
            try await runner.run { task, state in await MainActor.run { self.tasks[task] = state } }
            finished = true
            await model.refresh()
        } catch {
            failure = error
            // A later failure does not undo "restic init". Retry against the new repository.
            if tasks[.repository] == .done, answers.choice == .create { answers.choice = .connect }
        }
        running = false
    }
}

/// The window's content until setup is done: a sidebar of steps and the current step.
struct SetupWizard: View {
    @Environment(BackupModel.self) private var model
    @State private var flow: SetupFlow
    var onClose: () -> Void

    init(flow: SetupFlow? = nil, onClose: @escaping () -> Void) {
        _flow = State(initialValue: flow ?? SetupFlow(rerun: Paths.config.found))
        self.onClose = onClose
    }

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { flow.step }, set: { if let step = $0, flow.canOpen(step) { flow.step = step } })) {
                ForEach(SetupStep.allCases) { step in
                    StepRow(step: step, current: flow.step, reached: flow.reached, finished: flow.finished)
                        .tag(step)
                        .selectionDisabled(!flow.canOpen(step))
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200)
        } detail: {
            VStack(spacing: 0) {
                page
                Divider()
                footer
            }
            .navigationTitle(flow.rerun ? "Run Setup Again" : "Set Up Restic Pilot")
        }
        .groupBoxStyle(CardGroupBoxStyle())
    }

    @ViewBuilder private var page: some View {
        switch flow.step {
        case .welcome: WelcomePage(flow: flow)
        case .storage: StoragePage(answers: $flow.answers, flow: flow)
        case .password: PasswordPage(answers: $flow.answers, flow: flow)
        case .mac: MacPage(answers: $flow.answers, flow: flow)
        case .folders: FoldersPage(answers: $flow.answers, flow: flow)
        case .schedule: SchedulePage(answers: $flow.answers, flow: flow)
        case .access: AccessPage(flow: flow)
        case .finish: FinishPage(flow: flow, onClose: onClose)
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if flow.rerun && !flow.finished {
                Button("Cancel", role: .cancel) { onClose() }.disabled(flow.running)
            }
            if flow.step == .finish, model.settingsBusy, !flow.running, !flow.finished {
                Text(Setup.busyMessage).foregroundStyle(.secondary)
            }
            // The step's problems sit by the button that found them, so they are never scrolled away.
            if flow.showProblems && flow.step != .finish {
                ProblemList(problems: flow.step == .welcome && flow.resticPath == nil
                            ? ["Install restic first, then click Check Again."] : Array(flow.problems.prefix(2)))
                    .lineLimit(2)
            }
            Spacer()
            if flow.step != .welcome && !flow.finished {
                Button("Back") { flow.goBack() }.disabled(flow.running)
            }
            switch flow.step {
            case .finish:
                if flow.finished {
                    Button("Done") { onClose() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                } else {
                    Button(flow.failure == nil ? "Set Up" : "Try Again") { Task { await flow.run(model: model) } }
                        .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                        .disabled(flow.running || model.settingsBusy || !flow.answers.allProblems(home: flow.environment.home).isEmpty)
                }
            case .welcome:
                Button("Get Started") { flow.goForward() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            default:
                Button("Continue") { flow.goForward() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }
}

private struct StepRow: View {
    let step: SetupStep
    let current: SetupStep
    let reached: SetupStep
    let finished: Bool

    var body: some View {
        let done = finished || step.rawValue < reached.rawValue && step != current
        Label {
            Text(step.title).foregroundStyle(step.rawValue <= reached.rawValue ? .primary : .tertiary)
        } icon: {
            Image(systemName: done ? "checkmark.circle.fill" : step.symbol)
                .foregroundStyle(done ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
        }
    }
}

// MARK: - Shared pieces

/// The title and subtitle above each step's form.
private struct PageHeader: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.title2.weight(.semibold))
            // No fixedSize here: outside a scroll view it would size the window to the text
            // wrapped at its narrowest.
            Text(subtitle).foregroundStyle(.secondary).lineLimit(3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 18)
    }
}

/// The step's problems, shown once Continue was pressed.
struct ProblemList: View {
    let problems: [String]

    var body: some View {
        if !problems.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(problems, id: \.self) { problem in
                    Label(problem, systemImage: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                }
            }
            .font(.callout)
        }
    }
}

/// A footer for a form section, wrapped the way the rest of the app wraps them.
struct SectionNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption).foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct StepPage<Content: View>: View {
    let title: String
    let subtitle: String
    let problems: [String]
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(title: title, subtitle: subtitle)
            Form {
                content
                if !problems.isEmpty {
                    Section { ProblemList(problems: problems) }
                }
            }
            .formStyle(.grouped)
        }
    }
}

// MARK: - Steps

private struct WelcomePage: View {
    let flow: SetupFlow

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 16) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(flow.rerun ? "Set up again" : "Welcome to Restic Pilot").font(.largeTitle.weight(.semibold))
                        Text("Encrypted backups of your Mac, in storage you own.").font(.title3).foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 14) {
                    Feature(symbol: "lock.icloud", title: "Encrypted before it leaves your Mac",
                            text: "restic encrypts every file with your password. Your storage provider only ever sees scrambled data.")
                    Feature(symbol: "clock.arrow.circlepath", title: "Every hour, on its own",
                            text: "Backups run in the background, only send what changed, and keep a history you can restore from.")
                    Feature(symbol: "bell.badge", title: "Tells you when something is wrong",
                            text: "A menu bar icon shows the state at a glance, and an alert goes out if backups stop.")
                }
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("You will need").font(.headline)
                        Label("A Backblaze B2 bucket and an application key for it, or another place restic can store a repository.", systemImage: "externaldrive.badge.icloud")
                        resticRow
                        Label("About five minutes. The first backup then runs in the background.", systemImage: "timer")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(28)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private var resticRow: some View {
        if let path = flow.resticPath {
            Label("restic is installed at \(path).", systemImage: "checkmark.circle.fill")
                .symbolRenderingMode(.multicolor)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Label("restic, the backup engine. Install it with Homebrew:", systemImage: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor)
                HStack {
                    Text("brew install restic").font(.callout.monospaced()).textSelection(.enabled)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.background.secondary, in: .rect(cornerRadius: 5))
                    Button("Copy") { copyToPasteboard("brew install restic") }
                    Button("Check Again") { flow.recheckRestic() }
                }
                .padding(.leading, 28)
            }
        }
    }
}

private struct Feature: View {
    let symbol: String, title: String, text: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.title2).foregroundStyle(.tint).frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct StoragePage: View {
    @Binding var answers: SetupAnswers
    let flow: SetupFlow

    var body: some View {
        StepPage(title: "Where should backups go?",
                 subtitle: "Restic Pilot keeps the backup in a restic repository. Backblaze B2 is cheap and reliable; any place restic supports works too.",
                 problems: []) {
            StorageFields(answers: $answers)
        }
    }
}

/// The storage fields, shared by setup and Edit Settings.
struct StorageFields: View {
    @Binding var answers: SetupAnswers

    var body: some View {
        Section {
            Picker("Storage", selection: $answers.storage) {
                ForEach(SetupAnswers.Storage.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            if answers.storage == .b2 {
                TextField("Endpoint", text: $answers.endpoint, prompt: Text("s3.us-west-004.backblazeb2.com"))
                TextField("Bucket", text: $answers.bucket, prompt: Text("my-mac-backup"))
                TextField("Folder in the bucket", text: $answers.bucketFolder, prompt: Text("Optional"))
            } else {
                TextField("Repository", text: $answers.otherRepository, prompt: Text("/Volumes/Backup/restic"))
            }
            if answers.storage == .b2 ? !answers.bucket.isEmpty : !answers.otherRepository.isEmpty {
                LabeledContent("restic location") {
                    Text(answers.repository).font(.callout.monospaced()).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                }
            }
        } header: {
            Text("Repository")
        } footer: {
            SectionNote(answers.storage == .b2
                ? "In Backblaze, open Buckets and copy the bucket's name and its endpoint. A private bucket with default encryption is all restic needs."
                : "A folder on a drive (/Volumes/Backup/restic), an SFTP server (sftp:user@host:/srv/restic) or a REST server (rest:https://host:8000/). See restic's documentation for every option.")
        }
        if answers.needsStorageKey {
            Section {
                TextField("Key ID", text: $answers.keyID, prompt: Text(answers.keySaved ? "Saved in Keychain" : "keyID"))
                SecureField("Application key", text: $answers.key, prompt: Text(answers.keySaved ? "Saved in Keychain" : "applicationKey"))
            } header: {
                Text("Application key")
            } footer: {
                SectionNote(answers.keySaved
                    ? "A key is already saved in Keychain. Leave these empty to keep using it."
                    : "In Backblaze, open Application Keys and add a key for this bucket only. A key that cannot delete files is safest; Security checks it. The key is saved in your login keychain, never in a file.")
            }
        }
    }
}

private struct PasswordPage: View {
    @Binding var answers: SetupAnswers
    let flow: SetupFlow
    @State private var suggested: String?

    var body: some View {
        StepPage(title: "Choose the repository password",
                 subtitle: "restic encrypts the backup with this password. Without it, nobody can read the backup, and that includes you.",
                 problems: []) {
            Section {
                Picker("Repository", selection: $answers.choice) {
                    ForEach(SetupAnswers.Choice.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.radioGroup)
                .disabled(answers.usesPasswordFile)
            } footer: {
                SectionNote(answers.choice == .create
                    ? "Setup creates a new, empty repository at the location you chose."
                    : "Use this to move to a new Mac or to set up again. Setup checks the password before it saves anything.")
            }
            Section {
                if answers.usesPasswordFile {
                    LabeledContent("Password", value: "Configured password file")
                } else {
                    SecureField("Password", text: $answers.password,
                                prompt: Text(answers.choice == .connect && answers.passwordSaved ? "Saved in Keychain" : "Required"))
                }
                if answers.choice == .create {
                    SecureField("Confirm password", text: $answers.confirmation)
                    HStack {
                        Button("Suggest Password") {
                            let password = SetupAnswers.suggestedPassword()
                            answers.password = password
                            answers.confirmation = password
                            suggested = password
                        }
                        if let suggested, suggested == answers.password {
                            Text(suggested).font(.callout.monospaced()).textSelection(.enabled)
                            Button("Copy") { copyToPasteboard(suggested) }
                        }
                    }
                }
                TextField("Second copy kept in", text: $answers.passwordManager, prompt: Text("Optional, such as a password manager"))
            } header: {
                Text("Password")
            } footer: {
                SectionNote(answers.usesPasswordFile
                    ? "Setup uses the same password file as scheduled backups and leaves it unchanged. To use another source, change RESTIC_PASSWORD_FILE in the config file and reopen setup."
                    : "Saved in your login keychain so backups run on their own. Keep a second copy somewhere safe. Security shows the location as a reminder.")
            }
            if answers.choice == .create {
                Section {
                    Label("If this Mac is lost, the password is the only way to restore. Write it down before you go on.",
                          systemImage: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                }
            }
        }
    }
}

private struct MacPage: View {
    @Binding var answers: SetupAnswers
    let flow: SetupFlow

    var body: some View {
        StepPage(title: "Name this Mac",
                 subtitle: "restic records this name with every snapshot, so one repository can hold backups from several Macs.",
                 problems: []) {
            HostFields(answers: $answers)
        }
    }
}

struct HostFields: View {
    @Binding var answers: SetupAnswers

    var body: some View {
        Section {
            TextField("Name", text: $answers.host, prompt: Text(SetupAnswers.defaultHost))
            if answers.host != SetupAnswers.defaultHost {
                Button("Use This Mac's Name (\(SetupAnswers.defaultHost))") { answers.host = SetupAnswers.defaultHost }
                    .buttonStyle(.link)
            }
        } header: {
            Text("This Mac")
        } footer: {
            SectionNote("Cleanup and the monthly restore test only look at snapshots with this name. Keep it the same for as long as you use this repository; when you move to a new Mac, give it the old name to carry on the same history.")
        }
    }
}

private struct FoldersPage: View {
    @Binding var answers: SetupAnswers
    let flow: SetupFlow

    var body: some View {
        StepPage(title: "Choose what to back up",
                 subtitle: "The whole home folder is the safe choice: new folders are included without you having to remember them.",
                 problems: []) {
            FolderFields(answers: $answers, home: flow.environment.home, recommended: flow.recommendedExcludes)
        }
    }
}

/// Folders and skip rules, shared by setup and Edit Settings.
struct FolderFields: View {
    @Binding var answers: SetupAnswers
    let home: URL
    let recommended: String
    @State private var showRules: Bool
    @State private var pickError: String?

    init(answers: Binding<SetupAnswers>, home: URL, recommended: String, expandSkipRules: Bool = false) {
        _answers = answers
        self.home = home
        self.recommended = recommended
        _showRules = State(initialValue: expandSkipRules)
    }

    var body: some View {
        Section {
            Picker("Back up", selection: $answers.wholeHome) {
                Text("My whole home folder (recommended)").tag(true)
                Text("Only the folders I choose").tag(false)
            }
            .pickerStyle(.radioGroup)
            if !answers.wholeHome {
                ForEach(answers.folders, id: \.self) { folder in
                    HStack {
                        Label("~/\(folder)", systemImage: "folder.fill").symbolRenderingMode(.multicolor)
                        Spacer()
                        Button { answers.folders.removeAll { $0 == folder } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).help("Remove \(folder)")
                    }
                }
                Button("Add Folder…") { addFolders() }
                if let pickError { Text(pickError).font(.callout).foregroundStyle(.red) }
            }
        } header: {
            Text("Folders")
        } footer: {
            SectionNote("Files that live only in iCloud and have not been downloaded are always skipped, so the backup never fills your disk.")
        }
        Section {
            DisclosureGroup(isExpanded: $showRules) {
                TextEditor(text: $answers.excludes)
                    .font(.callout.monospaced())
                    .frame(minHeight: 180)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(.background.secondary, in: .rect(cornerRadius: 6))
                HStack {
                    Button("Use Recommended Rules") { answers.excludes = recommended }.disabled(answers.excludes == recommended)
                    Spacer()
                }
                .buttonStyle(.link)
            } label: {
                LabeledContent("Skip rules", value: ruleSummary)
            }
        } footer: {
            SectionNote("One restic pattern per line; lines that start with # are notes. The recommended rules skip caches, the Trash, and app data that is downloaded again anyway.")
        }
    }

    private var ruleSummary: String {
        let count = answers.excludes.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !$0.hasPrefix("#") }.count
        if answers.excludes == recommended { return "Recommended, \(count) rules" }
        return count == 0 ? "Nothing skipped" : "\(count) rule\(count == 1 ? "" : "s")"
    }

    private func addFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.directoryURL = home
        panel.prompt = "Add"
        panel.message = "Choose folders in your home folder to back up."
        guard panel.runModal() == .OK else { return }
        let base = home.standardizedFileURL.path(percentEncoded: false)
        let prefix = base.hasSuffix("/") ? base : base + "/"
        pickError = nil
        for url in panel.urls {
            let path = url.standardizedFileURL.path(percentEncoded: false)
            guard path.hasPrefix(prefix) else { pickError = "\(url.lastPathComponent) is outside your home folder, so it was not added."; continue }
            var relative = String(path.dropFirst(prefix.count))
            while relative.hasSuffix("/") { relative.removeLast() }
            if !relative.isEmpty, !answers.folders.contains(relative) { answers.folders.append(relative) }
        }
    }
}

private struct SchedulePage: View {
    @Binding var answers: SetupAnswers
    let flow: SetupFlow

    var body: some View {
        StepPage(title: "Set the schedule",
                 subtitle: "Backups only send what changed, so running them often is cheap. Old backups are thinned out once a day.",
                 problems: []) {
            ScheduleFields(answers: $answers)
        }
    }
}

/// Schedule, retention and the watchdog, shared by setup and Edit Settings.
struct ScheduleFields: View {
    @Binding var answers: SetupAnswers

    var body: some View {
        Section {
            Picker("Back up", selection: $answers.intervalMinutes) {
                ForEach(SetupAnswers.intervals, id: \.self) { minutes in
                    Text(BackupConfig.describeInterval(minutes).capitalizedFirst).tag(minutes)
                }
                if !SetupAnswers.intervals.contains(answers.intervalMinutes) {
                    Text(BackupConfig.describeInterval(answers.intervalMinutes).capitalizedFirst).tag(answers.intervalMinutes)
                }
            }
        } header: {
            Text("Schedule")
        } footer: {
            SectionNote("Counted from when the last backup finished. A backup also runs when you log in, so one missed while the Mac was off catches up.")
        }
        Section {
            LabeledContent("Keep one backup per hour for") {
                Stepper(value: $answers.keepAllDays, in: 1...365) {
                    Text(BackupConfig.describe(answers.hourlyRetention)).monospacedDigit()
                }
            }
            LabeledContent("Keep one backup per day for") {
                Stepper(value: $answers.keepDailyDays, in: 1...3650,
                        step: answers.keepDailyDays >= 60 ? 30 : (answers.keepDailyDays >= 7 ? 7 : 1)) {
                    Text(BackupConfig.describe(answers.dailyRetention)).monospacedDigit()
                }
            }
        } header: {
            Text("History")
        } footer: {
            SectionNote("Daily cleanup keeps the last backup in each hour and day within these periods. If you back up more often, earlier versions from the same hour may be removed.")
        }
        Section {
            LabeledContent("Alert after") {
                Stepper(value: $answers.watchdogHours, in: 1...720) {
                    Text("\(answers.watchdogHours) hour\(answers.watchdogHours == 1 ? "" : "s") without a backup").monospacedDigit()
                }
            }
        } header: {
            Text("Watchdog")
        } footer: {
            SectionNote("A separate job checks every hour and sends a notification if no backup has succeeded for this long.")
        }
    }

}

private struct AccessPage: View {
    let flow: SetupFlow

    /// The real file Homebrew's link points to: that is what Full Disk Access needs.
    private var resticFile: String? {
        flow.resticPath.map { URL(filePath: $0).resolvingSymlinksInPath().path(percentEncoded: false) }
    }

    var body: some View {
        StepPage(title: "Give restic Full Disk Access",
                 subtitle: "macOS keeps Mail, Messages, Safari and some app data private. restic needs your permission to back them up.",
                 problems: []) {
            Section {
                StepLine(number: 1, text: "Click Open Privacy Settings.")
                StepLine(number: 2, text: "Click +, press Command-Shift-G, paste the path below, and click Open.")
                StepLine(number: 3, text: "Make sure the switch next to restic is on.")
                if let resticFile {
                    LabeledContent("restic") {
                        HStack {
                            Text(resticFile).font(.callout.monospaced()).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                            Button("Copy") { copyToPasteboard(resticFile) }
                        }
                    }
                }
                HStack {
                    Button("Open Privacy Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    if let resticFile {
                        Button("Show restic in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: resticFile)]) }
                    }
                }
            } footer: {
                SectionNote("You can do this later; until then, backups skip the protected folders and Activity says which files were left out. Homebrew installs each restic version in a new folder, so after brew upgrade restic, add the new one the same way.")
            }
        }
    }
}

private struct StepLine: View {
    let number: Int, text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)").font(.callout.weight(.semibold).monospacedDigit())
                .frame(width: 22, height: 22).background(.tint.opacity(0.15), in: .circle)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct FinishPage: View {
    @Environment(BackupModel.self) private var model
    @Bindable var flow: SetupFlow
    var onClose: () -> Void
    @State private var showDetail = false

    var body: some View {
        let answers = flow.answers
        let started = flow.running || flow.failure != nil || flow.finished
        StepPage(title: flow.finished ? "You are all set" : "Review and set up",
                 subtitle: flow.finished
                    ? (answers.runFirstBackup || flow.rerun
                        ? "Backups now run \(BackupConfig.describeInterval(answers.intervalMinutes)). The first one is the big one; it runs in the background, so you can close this window."
                        : "Backups now run \(BackupConfig.describeInterval(answers.intervalMinutes)). The first one starts on schedule, in about \(BackupConfig.intervalLength(answers.intervalMinutes)).")
                    : "Check your choices. Set Up tests the connection first and changes nothing if it fails.",
                 problems: answers.allProblems(home: flow.environment.home)) {
            if let failure = flow.failure {
                Section {
                    Label(failure.message, systemImage: "xmark.octagon.fill")
                        .foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    if !failure.detail.isEmpty {
                        DisclosureGroup("Details", isExpanded: $showDetail) {
                            Text(failure.detail).font(.caption.monospaced()).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                } footer: {
                    SectionNote("Nothing after the failed step was changed. Fix it, then click Try Again.")
                }
            }
            if started {
                Section("Setting up") {
                    ForEach(SetupTask.allCases) { task in
                        TaskRow(title: task.title(for: answers.choice), state: flow.state(of: task))
                    }
                    if flow.finished {
                        if answers.runFirstBackup || flow.rerun {
                            FirstBackupRow(first: !flow.rerun)
                        } else {
                            Label("First backup starts on schedule, in about \(BackupConfig.intervalLength(answers.intervalMinutes))", systemImage: "clock")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if !flow.finished {
                Section("Summary") {
                    LabeledContent("Storage", value: BackupConfig(values: ["RESTIC_REPOSITORY": answers.repository], home: "").destination)
                    LabeledContent("Repository", value: answers.choice == .create ? "New" : "Existing")
                    LabeledContent("This Mac", value: answers.host)
                    LabeledContent("Back up", value: answers.wholeHome ? "Whole home folder" : answers.folders.map { "~/\($0)" }.joined(separator: ", "))
                    LabeledContent("Schedule", value: BackupConfig.describeInterval(answers.intervalMinutes).capitalizedFirst)
                    LabeledContent("History", value: "Hourly for \(BackupConfig.describe(answers.hourlyRetention)), daily for \(BackupConfig.describe(answers.dailyRetention))")
                }
                if !flow.rerun && !started {
                    Section {
                        Toggle("Run the first backup now", isOn: $flow.answers.runFirstBackup)
                    } footer: {
                        SectionNote("The first backup uploads everything, so it takes the longest. Turn this off to let it start on schedule, in about \(BackupConfig.intervalLength(answers.intervalMinutes)).")
                    }
                }
            }
        }
    }
}

private struct TaskRow: View {
    let title: String
    let state: SetupTaskState

    var body: some View {
        HStack(spacing: 10) {
            Group {
                switch state {
                case .waiting: Image(systemName: "circle").foregroundStyle(.tertiary)
                case .running: ProgressView().controlSize(.small)
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                }
            }
            .frame(width: 18)
            Text(title).foregroundStyle(state == .waiting ? .secondary : .primary)
        }
    }
}

/// The first backup, from the same progress the menu bar shows.
private struct FirstBackupRow: View {
    @Environment(BackupModel.self) private var model
    /// "First backup" on a new setup; "Backup" when setup ran again over a working one.
    let first: Bool
    private var name: String { first ? "First backup" : "Backup" }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.lastSuccess != nil && !model.isBackingUp {
                TaskRow(title: "\(name) finished", state: .done)
            } else if let progress = model.progress {
                TaskRow(title: "\(name) running", state: .running)
                ProgressSummary(progress: progress)
            } else {
                TaskRow(title: model.isBackingUp ? "\(name) starting" : "\(name) starts in a moment", state: .running)
            }
        }
    }
}

func copyToPasteboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

import AppKit
import SwiftUI

/// Developer tool: `BackupMonitor --snapshot <dir>` renders every screen in light and dark
/// appearance to PNG files and quits. An app can always capture its own windows, so this
/// needs no Screen Recording permission.
@MainActor
enum SnapshotRunner {
    static var outputDirectory: URL? {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--snapshot"), index + 1 < args.count else { return nil }
        return URL(filePath: args[index + 1])
    }

    static func run(model: BackupModel, into directory: URL) async {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if CommandLine.arguments.contains("--scale-test") {
            let seconds = model.loadSyntheticHistory()
            try? "parsed \(model.runs.count) records in \(String(format: "%.2f", seconds)) s\n"
                .write(to: directory.appending(path: "scale-test.txt"), atomically: true, encoding: .utf8)
            for (name, appearance) in [("light", NSAppearance.Name.aqua)] {
                for section in [SidebarItem.storage, .activity, .overview] {
                    await capture(MainWindow(initialSection: section).environment(model), size: CGSize(width: 980, height: 1100),
                                  titled: true, appearance: appearance, to: directory.appending(path: "scale-\(section.slug)-\(name).png"))
                }
            }
            for range in StorageHistory.Range.allCases {
                await capture(StorageHistory(range: range).padding(20).environment(model), size: CGSize(width: 760, height: 520),
                              titled: false, appearance: .aqua, to: directory.appending(path: "scale-history-\(range.days ?? 0).png"))
            }
            exit(0)
        }
        await model.refresh()
        await model.loadRepository()
        await model.runAudit()
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            for section in SidebarItem.allCases {
                let view = MainWindow(initialSection: section).environment(model)
                await capture(view, size: CGSize(width: 980, height: 660), titled: true,
                              appearance: appearance, to: directory.appending(path: "\(section.slug)-\(name).png"))
            }
            // Full-height pages, for sections below the fold.
            for (section, height) in [(SidebarItem.schedule, 2600.0), (.storage, 1700.0), (.security, 1300.0)] {
                await capture(MainWindow(initialSection: section).environment(model), size: CGSize(width: 980, height: height),
                              titled: true, appearance: appearance, to: directory.appending(path: "\(section.slug)-full-\(name).png"))
            }
            await capture(NavigationStack { ScheduleView(expanded: ["backup", "watchdog"]) }.environment(model),
                          size: CGSize(width: 900, height: 2400), titled: true, appearance: appearance,
                          to: directory.appending(path: "schedule-expanded-\(name).png"))
            let coverage = NavigationStack {
                CoverageView(initialExpanded: ["home", "home/data", "home/Library"])
            }.environment(model)
            await capture(coverage, size: CGSize(width: 900, height: 1400), titled: true, appearance: appearance,
                          to: directory.appending(path: "coverage-expanded-\(name).png"))
            let hidden = NavigationStack {
                CoverageView(initialExpanded: ["home", "home/.hidden", "home/.hidden/.claude", "home/.hidden/.local"])
            }.environment(model)
            await capture(hidden, size: CGSize(width: 900, height: 1600), titled: true, appearance: appearance,
                          to: directory.appending(path: "coverage-hidden-\(name).png"), wait: .seconds(3))
            if let latest = model.snapshots.first {
                let detail = MainWindow(initialSection: .snapshots, initialSnapshot: latest.id).environment(model)
                await capture(detail, size: CGSize(width: 1180, height: 660), titled: true, appearance: appearance,
                              to: directory.appending(path: "snapshot-detail-\(name).png"))
            }
            if let latest = model.snapshots.first, let sample = await restoreSample(in: latest) {
                let browser = MainWindow(initialSection: .restore).environment(model)
                    .environment(\.restoreStart, RestoreView.Start(directory: sample.directory, selection: sample.file.id))
                await capture(browser, size: CGSize(width: 1180, height: 660), titled: true, appearance: appearance,
                              to: directory.appending(path: "restore-folder-\(name).png"), wait: .seconds(5))
                for (label, items) in [("file", [sample.file]), ("folder", [sample.folder])] {
                    let job = RestoreJob(snapshot: latest, directory: (items[0].path as NSString).deletingLastPathComponent, items: items)
                    job.measure()
                    await capture(RestoreSheet(job: job).environment(model), size: CGSize(width: 480, height: 10), titled: false,
                                  appearance: appearance, to: directory.appending(path: "restore-sheet-\(label)-\(name).png"), wait: .seconds(6))
                }
            }
            let states: [BackupModel.Health] = [.healthy, .running, .warning, .late, .failing, .unknown]
            let icons = HStack(spacing: 18) {
                ForEach(states, id: \.self) { state in
                    Image(nsImage: MenuBarIcon.image(for: state)).resizable().interpolation(.high).aspectRatio(contentMode: .fit).frame(height: 64)
                }
            }
            .padding(14)
            .background(Color(nsColor: .windowBackgroundColor))
            await capture(icons, size: CGSize(width: 10, height: 10), titled: false, appearance: appearance,
                          to: directory.appending(path: "menubar-icons-\(name).png"))
            let panel = MenuPanel().environment(model).background(Color(nsColor: .windowBackgroundColor))
            await capture(panel, size: CGSize(width: 320, height: 10), titled: false,
                          appearance: appearance, to: directory.appending(path: "menu-\(name).png"))
        }
        // A developer run: exit outright rather than wait on the normal quit path.
        exit(0)
    }

    /// A real folder and a file inside it from the latest snapshot, found by walking down from
    /// home, so no personal path is written into the source.
    private static func restoreSample(in snapshot: Snapshot) async -> (directory: String, folder: SnapshotNode, file: SnapshotNode)? {
        var directory = RestoreView.home
        for _ in 0..<6 {
            guard let nodes = try? await Restic.list(snapshot.id, directory: directory).children else { return nil }
            let folders = nodes.filter { $0.isDirectory && !$0.name.hasPrefix(".") }
            if let file = nodes.first(where: { !$0.isDirectory && !$0.name.hasPrefix(".") }), let folder = folders.first {
                return (directory, folder, file)
            }
            guard let next = folders.first else { return nil }
            directory = next.path
        }
        return nil
    }

    private static func capture<V: View>(_ view: V, size: CGSize, titled: Bool,
                                         appearance: NSAppearance.Name, to url: URL, wait: Duration = .milliseconds(1200)) async {
        let host = NSHostingView(rootView: view)
        let style: NSWindow.StyleMask = titled ? [.titled, .closable, .resizable, .fullSizeContentView] : [.borderless]
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: style, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        if !titled { window.setContentSize(host.fittingSize) }
        window.setFrameOrigin(CGPoint(x: 40, y: 40))
        window.orderFrontRegardless()
        try? await Task.sleep(for: wait)
        let target = titled ? (window.contentView?.superview ?? host) : host
        if let rep = target.bitmapImageRepForCachingDisplay(in: target.bounds) {
            target.cacheDisplay(in: target.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
        window.orderOut(nil)
    }
}

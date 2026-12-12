import SwiftUI

@main
struct BackupMonitorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = BackupModel()

    init() {
        if let directory = SnapshotRunner.outputDirectory {
            let model = self.model
            Task { @MainActor in await SnapshotRunner.run(model: model, into: directory) }
        }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuPanel().environment(model)
        } label: {
            MenuBarLabel(health: model.health)
        }
        .menuBarExtraStyle(.window)

        Settings { MonitorSettings() }

        Window("Backup Monitor", id: "main") {
            MainWindow().environment(model)
                .frame(minWidth: 760, minHeight: 480)
        }
        .defaultSize(width: 980, height: 660)
    }
}

/// The menu bar icon. It is always alive, so it also opens the window when a notification is clicked.
private struct MenuBarLabel: View {
    let health: BackupModel.Health
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(nsImage: MenuBarIcon.image(for: health))
            .accessibilityLabel(health.title)
            .onReceive(NotificationCenter.default.publisher(for: .openMainWindow)) { _ in
                openWindow(id: "main")
                NSApp.activate()
            }
    }
}

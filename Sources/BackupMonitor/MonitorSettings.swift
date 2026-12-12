import SwiftUI
import ServiceManagement

struct MonitorSettings: View {
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    private let heartbeat = Paths.configDir.appending(path: "enable-heartbeat-" + Paths.config.scope)
    @State private var enabled = false
    @State private var error: String?
    @AppStorage("quietAlerts") private var quiet = false

    var body: some View {
        Form {
            Section("Backup Monitor") {
                Toggle("Open at login", isOn: Binding(
                    get: { openAtLogin },
                    set: { enabled in
                        do { enabled ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() }
                        catch { loginError = error.localizedDescription }
                        openAtLogin = SMAppService.mainApp.status == .enabled
                    }))
                if let loginError { Text(loginError).font(.caption).foregroundStyle(.red) }
            }
            Section("Alerts") {
                Toggle("Deliver notifications without sound", isOn: $quiet)
                Link("Notification settings", destination: URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
            }
            Section("External monitoring") {
                Text("Optional. After a clean backup the job can send an empty HTTPS request to your own monitor. It sees the time and your IP address. Configure missed check-ins with your provider.")
                Text("To enable, save the HTTPS check-in URL in Keychain under the service name shown below. Then enable check-ins below.").foregroundStyle(.secondary)
                Toggle("Send check-ins", isOn: Binding(get: { enabled }, set: { value in
                    do {
                        if value { try Data().write(to: heartbeat, options: .withoutOverwriting) }
                        else { try FileManager.default.removeItem(at: heartbeat) }
                        enabled = value
                        error = nil
                    } catch { self.error = error.localizedDescription }
                })).onAppear { enabled = FileManager.default.fileExists(atPath: heartbeat.path) }
                if let error { Text(error).foregroundStyle(.red) }
                Text("backup-monitor-ping-" + Paths.config.scope).font(.caption.monospaced()).textSelection(.enabled)
            }
        }.formStyle(.grouped).frame(width: 490, height: 420)
    }
}

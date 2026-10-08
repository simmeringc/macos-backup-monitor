import Testing
import UserNotifications
@testable import BackupMonitor

/// Backup alerts are notifications: Security must say when macOS would drop them.
@Suite struct NotificationPermission {
    @Test func allowedPasses() {
        #expect(Audit.notificationItem(.authorized).status == .pass)
        #expect(Audit.notificationItem(.provisional).status == .pass)
    }

    @Test func deniedFailsWithTheFix() {
        let item = Audit.notificationItem(.denied)
        #expect(item.status == .fail)
        #expect(item.detail.contains("System Settings > Notifications > Backup Monitor"))
    }

    @Test func notAskedYetWarns() {
        #expect(Audit.notificationItem(.notDetermined).status == .warn)
        #expect(Audit.notificationItem(nil).status == .warn)
    }
}

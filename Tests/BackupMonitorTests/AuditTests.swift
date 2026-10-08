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

/// Full Disk Access is proven by a snapshot that had to read Desktop: one listing Desktop itself
/// (folder-list backup) or the whole home folder.
@Suite struct ProtectedFolderProof {
    private let home = URL(filePath: "/Users/me")

    @Test func folderListOrWholeHome() {
        #expect(Audit.readsProtectedFolders(["/Users/me/data", "/Users/me/Desktop"], home: home))
        #expect(Audit.readsProtectedFolders(["/Users/me"], home: URL(filePath: "/Users/me/")))
        #expect(!Audit.readsProtectedFolders(["/Users/me/data"], home: home))
    }
}

/// Alerts only come from this Mac, so Security always warns that nothing off the Mac watches it.
@Suite struct OffMacAlerts {
    @Test func staticWarningWithAFix() {
        let item = Audit.offMacAlerts
        #expect(item.status == .warn && item.title == "No off-Mac alerts")
        #expect(item.detail.contains("asleep") && item.detail.contains("Fix:"))
    }
}

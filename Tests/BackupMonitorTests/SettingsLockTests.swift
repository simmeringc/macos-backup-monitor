import Foundation
import Testing
@testable import BackupMonitor

@Suite struct SettingsLockTests {
    @Test func settingsAndScheduledJobsExcludeEachOther() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let path = home.appending(path: "Library/Logs/restic-data/.settings-lock").path
        let probe = ["-f", "-c", #"zmodload zsh/system && zsystem flock -t 0 "$1""#, "_", path]
        let editor = try SettingsLock.acquire(home: home)
        defer { editor.release() }
        #expect(throws: SettingsLock.Failure.self) { try SettingsLock.acquire(home: home) }
        // Even after a duplicate attempt, a separate job must still see the lock.
        let blocked = await Shell.run("/bin/zsh", probe)
        #expect(blocked.status != 0)
        editor.release()
        let admitted = await Shell.run("/bin/zsh", probe)
        #expect(admitted.status == 0, "\(admitted.errorOutput)")
        let next = try SettingsLock.acquire(home: home)
        next.release()
    }
}

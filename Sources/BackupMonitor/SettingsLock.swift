import Darwin
import Foundation
import Synchronization

/// An editor and a scheduled backup must never use different settings during one run.
/// zsystem flock uses POSIX record locks. They belong to the process, so also guard
/// against a second window in this app opening and closing the same file.
final class SettingsLock {
    private static let held = Mutex<Set<String>>([])
    private let path: String
    private var descriptor: Int32

    private init(path: String, descriptor: Int32) {
        self.path = path
        self.descriptor = descriptor
    }

    enum Failure: LocalizedError {
        case busy, unavailable
        var errorDescription: String? {
            switch self {
            case .busy: "A backup or settings change is in progress. Wait for it to finish, then try again."
            case .unavailable: "Could not lock the backup settings. Check access to the backup log folder."
            }
        }
    }

    static func acquire(home: URL) throws -> SettingsLock {
        let directory = home.appending(path: "Library/Logs/restic-data")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.resolvingSymlinksInPath().appending(path: ".settings-lock").path(percentEncoded: false)
        guard held.withLock({ $0.insert(path).inserted }) else { throw Failure.busy }
        let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0, lockf(fd, F_TLOCK, 0) == 0 else {
            let busy = fd >= 0 && (errno == EAGAIN || errno == EACCES)
            if fd >= 0 { close(fd) }
            _ = held.withLock { $0.remove(path) }
            throw busy ? Failure.busy : Failure.unavailable
        }
        return SettingsLock(path: path, descriptor: fd)
    }

    func release() {
        guard descriptor >= 0 else { return }
        close(descriptor)
        descriptor = -1
        _ = Self.held.withLock { $0.remove(path) }
    }

    deinit { release() }
}

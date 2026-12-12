import Foundation
import UserNotifications

/// One line of the Security audit: a claim about the setup and whether it held when checked.
struct AuditItem: Identifiable {
    enum Status { case pass, fail, warn }
    let id: String
    let title: String
    let status: Status
    let detail: String
}

/// Live checks of the protections around the backups.
/// Nothing here changes anything; secrets are read only to ask B2 what the key may do.
enum Audit {
    static func run(lastBackup: RunRecord?, latestSnapshot: Snapshot?) async -> [AuditItem] {
        async let key = b2Checks()
        // Homebrew's brew sits next to the restic it installed.
        let brew = URL(filePath: Paths.config.resticBinary).deletingLastPathComponent().appending(path: "brew").path(percentEncoded: false)
        async let pinned = Shell.run(brew, ["list", "--pinned"])
        async let version = Restic.version()
        async let keychain = keychainCheck()
        async let notifications = notificationCheck()
        var items = await key
        items.append(fullDiskAccess(lastBackup: lastBackup, latestSnapshot: latestSnapshot))
        let pinnedList = await pinned.output.split(separator: "\n").map(String.init)
        let resticVersion = await version
        items.append(AuditItem(id: "pinned", title: "restic is pinned in Homebrew",
                               status: pinnedList.contains("restic") ? .pass : .warn,
                               detail: pinnedList.contains("restic")
                                   ? "restic \(resticVersion). Upgrades are deliberate: wait 14 days, re-grant Full Disk Access."
                                   : "restic \(resticVersion) can be upgraded by a plain `brew upgrade`. Run `brew pin restic`."))
        if let rules = toolAccessRules() { items.append(rules) }
        items.append(await keychain)
        items.append(await notifications)
        if FileManager.default.fileExists(atPath: Paths.configDir.appending(path: "enable-heartbeat-" + Paths.config.scope).path) {
            items.append(AuditItem(id: "offmac", title: "External check-ins enabled", status: .warn,
                                   detail: "Confirm delivery in Activity and verify the missed check-in policy with your provider."))
        } else { items.append(offMacAlerts) }
        return items
    }

    // MARK: B2 key and bucket

    private struct Authorization: Decodable {
        struct API: Decodable { let storageApi: Storage }
        struct Storage: Decodable { let apiUrl: String; let allowed: Allowed }
        struct Allowed: Decodable { let capabilities: [String]; let buckets: [Bucket]? }
        struct Bucket: Decodable { let id: String; let name: String? }
        let accountId: String
        let authorizationToken: String
        let apiInfo: API
    }

    private struct BucketList: Decodable {
        struct Bucket: Decodable { let bucketName: String; let bucketType: String; let lifecycleRules: [Rule] }
        struct Rule: Decodable { let daysFromHidingToDeleting: Int?; let fileNamePrefix: String }
        let buckets: [Bucket]
    }

    private static func b2Checks() async -> [AuditItem] {
        let config = Paths.config
        // The B2 API is only for Backblaze repositories. For any other storage the key in Keychain
        // belongs to another provider and must never be sent to Backblaze.
        guard config.isBackblaze else { return [] }
        guard let keyID = await keychainSecret(config.keychainKeyID),
              let key = await keychainSecret(config.keychainKey) else {
            return [AuditItem(id: "b2", title: "Backup key", status: .fail, detail: "Could not read the B2 key from Keychain.")]
        }
        do {
            var request = URLRequest(url: URL(string: "https://api.backblazeb2.com/b2api/v4/b2_authorize_account")!)
            request.setValue("Basic " + Data("\(keyID):\(key)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
            let (data, _) = try await URLSession.shared.data(for: request)
            let auth = try JSONDecoder().decode(Authorization.self, from: data)
            let caps = Set(auth.apiInfo.storageApi.allowed.capabilities)
            let buckets = auth.apiInfo.storageApi.allowed.buckets?.compactMap(\.name) ?? []
            var items = [
                AuditItem(id: "nodelete", title: "The backup key cannot delete",
                          status: caps.contains("deleteFiles") ? .fail : .pass,
                          detail: "Allowed: \(caps.sorted().joined(separator: ", ")). Deletes become 'hide', which B2 keeps for the lifecycle period."),
                AuditItem(id: "scope", title: "The backup key is limited to one bucket",
                          status: config.bucket.map { buckets == [$0] } == true ? .pass : .fail,
                          detail: buckets.isEmpty ? "The key works on every bucket." : "Only: \(buckets.joined(separator: ", ")).")
            ]
            items.append(await lifecycleCheck(auth: auth))
            return items
        } catch {
            return [AuditItem(id: "b2", title: "Backup key", status: .warn, detail: "Could not reach B2: \(error.localizedDescription)")]
        }
    }

    private static func lifecycleCheck(auth: Authorization) async -> AuditItem {
        do {
            var request = URLRequest(url: URL(string: auth.apiInfo.storageApi.apiUrl + "/b2api/v4/b2_list_buckets")!)
            request.httpMethod = "POST"
            request.setValue(auth.authorizationToken, forHTTPHeaderField: "Authorization")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["accountId": auth.accountId, "bucketName": Paths.bucket])
            let (data, _) = try await URLSession.shared.data(for: request)
            let list = try JSONDecoder().decode(BucketList.self, from: data)
            guard let bucket = list.buckets.first else {
                return AuditItem(id: "lifecycle", title: "Hidden data kept 90 days", status: .warn, detail: "Bucket not found.")
            }
            let days = bucket.lifecycleRules.first { $0.fileNamePrefix.isEmpty }?.daysFromHidingToDeleting
            let privateBucket = bucket.bucketType == "allPrivate"
            return AuditItem(id: "lifecycle", title: "Hidden data kept \(days.map { "\($0)" } ?? "?") days, bucket private",
                             status: (days ?? 0) >= 90 && privateBucket ? .pass : .warn,
                             detail: "Lifecycle: \(days.map { "\($0) days from hide to delete" } ?? "no whole-bucket rule"). Bucket type: \(bucket.bucketType).")
        } catch {
            return AuditItem(id: "lifecycle", title: "Hidden data retention", status: .warn, detail: "Could not read bucket settings: \(error.localizedDescription)")
        }
    }

    // MARK: Local checks

    private static func fullDiskAccess(lastBackup: RunRecord?, latestSnapshot: Snapshot?) -> AuditItem {
        let title = "restic can read protected folders"
        if lastBackup.map(blockedByPrivacy) == true || lastBackup?.detail.contains("exit 3") == true {
            return AuditItem(id: "fda", title: title, status: .fail,
                             detail: "The last backup couldn't read some files. Re-grant Full Disk Access to restic's current Homebrew path.")
        }
        guard let latestSnapshot, readsProtectedFolders(latestSnapshot.paths) else {
            return AuditItem(id: "fda", title: title, status: .warn,
                             detail: "Not verified yet: no finished snapshot includes Desktop, Documents, Downloads or Photos.")
        }
        return AuditItem(id: "fda", title: title, status: .pass,
                         detail: "Snapshot \(latestSnapshot.shortID) read Desktop, Documents, Downloads and Photos without macOS privacy errors.")
    }

    /// Every alert comes from this Mac: if it is off, dead or asleep, or the app has quit, nothing
    /// says that backups stopped. Nothing is set up off the Mac yet, so this stays a warning.
    static let offMacAlerts = AuditItem(
        id: "offmac", title: "No off-Mac alerts", status: .warn,
        detail: "If this Mac is off, dead or asleep, or Backup Monitor has quit, nobody is told that backups stopped. "
            + "Fix: have the backup ping an external heartbeat (e.g. Healthchecks.io) after each run, which emails you when pings stop.")

    /// A saved-but-incomplete backup that Full Disk Access might explain: a macOS privacy block
    /// ("operation not permitted") or no logged reason. The backup script logs a privacy error as
    /// the first reason whenever the run had one, so any other named reason (a mode-000 "permission
    /// denied", an I/O error, files that vanished mid-read) rules Full Disk Access out.
    static func blockedByPrivacy(_ run: RunRecord) -> Bool {
        guard run.outcome == .warn, !run.onlyVanishedFiles else { return false }
        let detail = run.detail.lowercased()
        if detail.contains("operation not permitted") { return true }
        guard let named = detail.range(of: "unreadable: ") else { return true }
        return detail[named.upperBound...].hasPrefix("see ")   // "see <log>": no reason was captured
    }

    /// Whether a snapshot of these paths had to read Desktop (and the other protected folders):
    /// it lists Desktop itself or the whole home folder.
    static func readsProtectedFolders(_ paths: [String], home: URL = Paths.home) -> Bool {
        var root = home.path(percentEncoded: false)
        if root.count > 1, root.hasSuffix("/") { root.removeLast() }
        return paths.contains(root) || paths.contains(root + "/Desktop")
    }

    /// The deny rules that keep a coding tool from pruning the backups or reading the backup
    /// credentials. The check appears only when the tool's settings file exists; a Mac without
    /// one has nothing to check, so it is not shown as a failure.
    static func toolAccessRules(settings: URL = Paths.home.appending(path: ".claude/settings.json")) -> AuditItem? {
        guard let data = try? Data(contentsOf: settings) else { return nil }
        let deny = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])
            .flatMap { $0["permissions"] as? [String: Any] }
            .flatMap { $0["deny"] as? [String] } ?? []
        let required = ["Bash(restic-data forget*)", "Bash(restic-data prune*)", "Bash(security find-generic-password*)"]
        let missing = required.filter { !deny.contains($0) }
        return AuditItem(id: "tool-rules", title: "Tool access rules",
                         status: missing.isEmpty ? .pass : .fail,
                         detail: missing.isEmpty
                            ? "Deny rules in ~/.claude/settings.json keep coding tools from pruning the backups or reading the backup credentials."
                            : "~/.claude/settings.json is missing deny rules that keep coding tools from pruning the backups or reading the backup credentials: \(missing.joined(separator: ", ")).")
    }

    private static func keychainCheck() async -> AuditItem {
        let config = Paths.config
        var missing: [String] = []
        if let file = config.passwordFile, !FileManager.default.isReadableFile(atPath: file) { missing.append(file) }
        for name in config.requiredKeychainItems {
            // Without -w, `security` reports whether the item exists but not its value.
            if await Shell.run("/usr/bin/security", ["find-generic-password", "-s", name]).status != 0 { missing.append(name) }
        }
        return AuditItem(id: "keychain", title: "Backup secrets are in Keychain",
                         status: missing.isEmpty ? .pass : .fail,
                         detail: missing.isEmpty ? (config.passwordFile == nil
                                                    ? "The backup password and backup key are in the login keychain, never in plain files."
                                                    : "The backup key is in the login keychain; the backup password is in its own file.")
                                                 : "Missing: \(missing.joined(separator: ", ")).")
    }

    /// Every backup alert is a macOS notification: if Backup Monitor may not post them, a failing
    /// backup goes unnoticed.
    private static func notificationCheck() async -> AuditItem {
        // Outside an app bundle (swift run, test runners) asking the notification center raises.
        guard Bundle.main.bundleURL.pathExtension == "app" else { return notificationItem(nil) }
        let status = await withCheckedContinuation { (done: CheckedContinuation<UNAuthorizationStatus, Never>) in
            UNUserNotificationCenter.current().getNotificationSettings { done.resume(returning: $0.authorizationStatus) }
        }
        return notificationItem(status)
    }

    static func notificationItem(_ status: UNAuthorizationStatus?) -> AuditItem {
        let title = "Backup alerts can reach you"
        let settings = "System Settings > Notifications > Backup Monitor"
        switch status {
        case .authorized:
            return AuditItem(id: "notifications", title: title, status: .pass,
                             detail: "Notifications are allowed, so failed, late or incomplete backups show an alert.")
        case .provisional:
            return AuditItem(id: "notifications", title: title, status: .pass,
                             detail: "Alerts are delivered quietly to Notification Center. For banners, turn on Allow Notifications in \(settings).")
        case .denied:
            return AuditItem(id: "notifications", title: title, status: .fail,
                             detail: "Notifications are turned off, so backup alerts are dropped silently. Turn on Allow Notifications in \(settings).")
        case .notDetermined:
            return AuditItem(id: "notifications", title: title, status: .warn,
                             detail: "macOS hasn't asked yet. Quit and reopen Backup Monitor to get the prompt, or allow it in \(settings).")
        default:
            return AuditItem(id: "notifications", title: title, status: .warn,
                             detail: "Could not read the notification setting. Check \(settings).")
        }
    }

    private static func keychainSecret(_ name: String) async -> String? {
        let result = await Shell.run("/usr/bin/security", ["find-generic-password", "-s", name, "-w"])
        guard result.status == 0 else { return nil }
        let value = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}

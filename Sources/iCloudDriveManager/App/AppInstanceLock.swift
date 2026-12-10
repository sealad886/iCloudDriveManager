import AppKit
import Darwin
import DrivePersistence

@MainActor
enum AppInstanceLock {
    // The kernel releases the lock when the process exits, including after a crash.
    static let descriptor: Int32 = {
        guard let store = try? BookmarkStore.applicationStore() else { return -1 }
        let directory = store.fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
        } catch {
            return -1
        }
        let file = directory.appendingPathComponent("instance.lock")
        let descriptor = open(file.path, O_RDWR | O_CREAT | O_EXLOCK | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW, 0o600)
        let lockedByPeer = descriptor < 0 && errno == EWOULDBLOCK
        if lockedByPeer {
            if let bundleID = Bundle.main.bundleIdentifier {
                NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                    .first { $0.processIdentifier != getpid() }?.activate()
            }
            exit(EXIT_SUCCESS)
        }
        guard descriptor >= 0 else { return -1 }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid() else {
            close(descriptor)
            return -1
        }
        return descriptor
    }()
}

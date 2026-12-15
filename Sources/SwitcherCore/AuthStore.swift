import Darwin
import Foundation

public enum AuthStoreError: Error, Equatable, Sendable {
    case unsafeHome
    case unsafeFile
    case unsupportedCredentialStore
    case invalidConfiguration
    case unavailable
    case lockFailed
    case changed
    case preservationFailed
    case writeFailed
    case verificationFailed
    case recoveryFailed
}

public struct AuthStore: Sendable {
    private let home: URL
    private static let auth = "auth.json"
    private static let lock = "auth.lock"
    private static let config = "config.toml"

    public init(home: URL) {
        self.home = home
    }

    public func read() throws -> Session? {
        guard let directory = try openHomeIfPresent() else { return nil }
        defer { close(directory) }
        try checkConfiguration(in: directory)
        return try readFile(Self.auth, in: directory, privateFile: true).map(Session.init(data:))
    }

    public func replace(expected: Session?, with target: Session, preservingIn vault: any SessionVault) throws {
        try withLock { directory, lock in
            let previous = try current(matching: expected?.data, in: directory)
            if let previous {
                do {
                    try vault.save(try Session(data: previous))
                } catch {
                    throw AuthStoreError.preservationFailed
                }
            }
            try commit(previous: previous, next: target.data, in: directory, lock: lock)
        }
    }

    public func restore(expected: Session, previous: Session?) throws {
        try withLock { directory, lock in
            let current = try current(matching: expected.data, in: directory)
            try commit(previous: current, next: previous?.data, in: directory, lock: lock)
        }
    }

    private func openHomeIfPresent() throws -> Int32? {
        var path = home.path
        guard home.isFileURL, path.hasPrefix("/"), !path.utf8.contains(0),
              !path.split(separator: "/").contains("..") else { throw AuthStoreError.unsafeHome }
        // Darwin's standard temporary-directory paths can start with one of these OS aliases.
        if path.hasPrefix("/var/") || path.hasPrefix("/tmp/") { path = "/private" + path }
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        if fd == -1, errno == ENOENT { return nil }
        guard fd >= 0 else { throw AuthStoreError.unsafeHome }
        do {
            let info = try metadata(fd)
            guard info.st_uid == geteuid(), info.st_mode & 0o022 == 0,
                  hasNoExtendedAccess(fd) else { throw AuthStoreError.unsafeHome }
            return fd
        } catch {
            close(fd)
            throw error
        }
    }

    private func withLock(_ body: (Int32, Int32) throws -> Void) throws {
        guard let directory = try openHomeIfPresent() else { throw AuthStoreError.unavailable }
        defer { close(directory) }
        try checkConfiguration(in: directory)
        let lock = openat(directory, Self.lock, O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard lock >= 0 else {
            throw errno == ELOOP ? AuthStoreError.unsafeFile : AuthStoreError.lockFailed
        }
        defer { close(lock) }
        _ = try checkFile(lock, privateFile: false)
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while flock(lock, LOCK_EX | LOCK_NB) != 0 {
            guard (errno == EWOULDBLOCK || errno == EINTR), ContinuousClock.now < deadline else {
                throw AuthStoreError.lockFailed
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        try checkAnchors(directory: directory, lock: lock)
        try checkConfiguration(in: directory)
        try body(directory, lock)
    }

    private func checkAnchors(directory: Int32, lock: Int32) throws {
        guard let namedDirectory = try openHomeIfPresent() else { throw AuthStoreError.changed }
        defer { close(namedDirectory) }
        let lockInfo = try checkFile(lock, privateFile: false)
        var namedLock = stat()
        guard fstatat(directory, Self.lock, &namedLock, AT_SYMLINK_NOFOLLOW) == 0,
              sameFile(lockInfo, namedLock),
              try sameFile(metadata(directory), metadata(namedDirectory)) else {
            throw AuthStoreError.changed
        }
    }

    private func checkConfiguration(in directory: Int32) throws {
        if let config = try readFile(Self.config, in: directory, privateFile: false) {
            try AuthConfiguration.check(config)
        }
    }

    private func current(matching expected: Data?, in directory: Int32) throws -> Data? {
        let bytes = try readFile(Self.auth, in: directory, privateFile: true)
        guard bytes == expected else { throw AuthStoreError.changed }
        return bytes
    }

    private func commit(previous: Data?, next: Data?, in directory: Int32, lock: Int32) throws {
        try install(next, replacing: previous, in: directory, lock: lock)
        do {
            try synchronize(directory)
            try checkAnchors(directory: directory, lock: lock)
            _ = try current(matching: next, in: directory)
        } catch {
            do {
                try install(previous, replacing: next, in: directory, lock: lock)
                try synchronize(directory)
                _ = try current(matching: previous, in: directory)
            } catch {
                throw AuthStoreError.recoveryFailed
            }
            throw AuthStoreError.verificationFailed
        }
    }

    private func install(_ next: Data?, replacing previous: Data?, in directory: Int32, lock: Int32) throws {
        let temporaryName = ".auth-switcher-" + UUID().uuidString
        if let next { try write(next, to: temporaryName, in: directory) }
        defer { if next != nil { _ = unlinkat(directory, temporaryName, 0) } }

        try checkAnchors(directory: directory, lock: lock)
        try checkConfiguration(in: directory)
        _ = try current(matching: previous, in: directory)
        if previous != nil {
            let fd = openat(directory, Self.auth, O_WRONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw AuthStoreError.writeFailed }
            defer { close(fd) }
            _ = try checkFile(fd, privateFile: true)
        }
        if next == nil {
            guard unlinkat(directory, Self.auth, 0) == 0 else { throw AuthStoreError.writeFailed }
        } else if previous == nil {
            guard renameatx_np(directory, temporaryName, directory, Self.auth, UInt32(RENAME_EXCL)) == 0
            else { throw errno == EEXIST ? AuthStoreError.changed : AuthStoreError.writeFailed }
        } else {
            guard renameat(directory, temporaryName, directory, Self.auth) == 0 else {
                throw AuthStoreError.writeFailed
            }
        }
    }

    private func readFile(_ name: String, in directory: Int32, privateFile: Bool) throws -> Data? {
        let fd = openat(directory, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        if fd == -1, errno == ENOENT { return nil }
        guard fd >= 0 else {
            throw errno == ELOOP ? AuthStoreError.unsafeFile : AuthStoreError.unavailable
        }
        defer { close(fd) }
        let info = try checkFile(fd, privateFile: privateFile)
        guard info.st_size <= Session.maximumDocumentSize else { throw AuthStoreError.unsafeFile }

        var bytes = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count == 0 { break }
            if count == -1, errno == EINTR { continue }
            guard count > 0 else { throw AuthStoreError.unavailable }
            guard bytes.count + count <= Session.maximumDocumentSize else { throw AuthStoreError.unsafeFile }
            bytes.append(contentsOf: buffer.prefix(count))
        }
        return bytes
    }

    private func write(_ data: Data, to name: String, in directory: Int32) throws {
        let fd = openat(directory, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw AuthStoreError.writeFailed }
        defer { close(fd) }
        do {
            guard fchmod(fd, 0o600) == 0 else { throw AuthStoreError.writeFailed }
            _ = try checkFile(fd, privateFile: true)
            try data.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    let count = Darwin.write(fd, bytes.baseAddress?.advanced(by: offset), bytes.count - offset)
                    if count == -1, errno == EINTR { continue }
                    guard count > 0 else { throw AuthStoreError.writeFailed }
                    offset += count
                }
            }
            try synchronize(fd)
        } catch {
            _ = unlinkat(directory, name, 0)
            throw error
        }
    }

    private func synchronize(_ fd: Int32) throws {
        while fsync(fd) != 0 {
            guard errno == EINTR else { throw AuthStoreError.writeFailed }
        }
    }

    private func checkFile(_ fd: Int32, privateFile: Bool) throws -> stat {
        let info = try metadata(fd)
        let disallowed: mode_t = privateFile ? 0o7177 : 0o7022
        guard info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1, info.st_mode & disallowed == 0,
              hasNoExtendedAccess(fd) else { throw AuthStoreError.unsafeFile }
        return info
    }

    private func metadata(_ fd: Int32) throws -> stat {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw AuthStoreError.unavailable }
        return info
    }

    private func sameFile(_ first: stat, _ second: stat) -> Bool {
        first.st_dev == second.st_dev && first.st_ino == second.st_ino
    }

    private func hasNoExtendedAccess(_ fd: Int32) -> Bool {
        guard let list = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) else { return errno == ENOENT }
        defer { acl_free(UnsafeMutableRawPointer(list)) }
        var entry: acl_entry_t?
        return acl_get_entry(list, Int32(ACL_FIRST_ENTRY.rawValue), &entry) == -1 && errno == EINVAL
    }
}

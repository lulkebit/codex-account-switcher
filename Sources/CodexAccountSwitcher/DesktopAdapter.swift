import AppKit
import Foundation
import SwitcherCore

private enum InstallationError: Error {
    case unavailable
    case invalidSignature
}

struct Installation: Sendable {
    let app: URL
    let cli: URL

    private static let bundleID = "com.openai.codex"
    private static let cliPath = "Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"

    static func verified() async throws -> Installation {
        try await Task.detached(priority: .userInitiated) {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let candidates = [
                URL(fileURLWithPath: "/Applications/ChatGPT.app", isDirectory: true),
                home.appendingPathComponent("Applications/ChatGPT.app", isDirectory: true),
            ]
            guard let found = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
                throw InstallationError.unavailable
            }
            let app = found.resolvingSymlinksInPath()
            let cli = app.appendingPathComponent(cliPath).resolvingSymlinksInPath()
            let installation = Installation(app: app, cli: cli)
            try installation.verifySynchronously(deep: true)
            return installation
        }.value
    }

    func recheck() async throws {
        try await Task.detached(priority: .userInitiated) {
            try verifySynchronously(deep: false)
        }.value
    }

    private func verifySynchronously(deep: Bool) throws {
        guard Bundle(url: app)?.bundleIdentifier == Self.bundleID,
              cli.path.hasPrefix(app.path + "/"),
              FileManager.default.isExecutableFile(atPath: cli.path) else {
            throw InstallationError.unavailable
        }
        let requirement = "-R=anchor apple generic and certificate leaf[subject.OU] = \"2DC432GLL2\""
        var processes: [Process] = []
        defer { for process in processes where process.isRunning { process.waitUntilExit() } }
        for path in [app.path, cli.path] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            process.arguments = ["--verify", "--strict"] + (deep ? ["--deep"] : []) + [requirement, path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                processes.append(process)
            } catch {
                throw InstallationError.invalidSignature
            }
        }
        for process in processes {
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw InstallationError.invalidSignature }
        }
    }

    static var runningApplications: [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
    }
}

@MainActor
final class DesktopAdapter: Desktop {
    private let installation: Installation

    init(installation: Installation) {
        self.installation = installation
    }

    var isRunning: Bool { !Installation.runningApplications.isEmpty }

    func quit() async throws {
        let applications = Installation.runningApplications
        guard applications.count == 1, let app = applications.first,
              app.bundleURL?.resolvingSymlinksInPath().path == installation.app.path,
              app.terminate() else {
            throw SwitchError.quitFailed
        }
        for _ in 0..<150 {
            if app.isTerminated && !isRunning { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw SwitchError.quitFailed
    }

    func launch() async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        do {
            _ = try await NSWorkspace.shared.openApplication(at: installation.app, configuration: configuration)
        } catch {
            throw SwitchError.launchFailed
        }
    }
}

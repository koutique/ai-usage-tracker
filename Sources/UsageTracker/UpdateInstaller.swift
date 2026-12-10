import AppKit
import Darwin
import Foundation
import Security
import UsageCore

struct UpdateInstaller {
    static let bundleName = "AI Usage Tracker.app"
    static let bundleIdentifier = "local.aiusagetracker.menubar"
    private static let stagingPrefix = ".ai-usage-tracker-update-"
    private static let helperFlag = "--finish-app-update"

    let bundle: URL

    var canReplaceBundle: Bool {
        bundle.pathExtension == "app" && !bundle.pathComponents.contains("AppTranslocation")
            && FileManager.default.isWritableFile(atPath: bundle.deletingLastPathComponent().path)
    }

    func prepare(_ download: URL, asset: GitHubRelease.Asset, version: ReleaseVersion) throws -> URL {
        try asset.verify(file: download)
        let parent = bundle.deletingLastPathComponent()
        let staging = parent.appendingPathComponent(Self.stagingPrefix + UUID().uuidString, isDirectory: true)
        let files = FileManager.default
        try files.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let contents = try Self.run("/usr/bin/zipinfo", ["-1", download.path], capture: true)
            let names = contents.split(separator: "\n")
            guard !names.isEmpty, names.allSatisfy({ name in
                let components = name.split(separator: "/")
                return components.first == Substring(Self.bundleName) && !components.contains("..")
                    && !components.contains(".") && !name.hasPrefix("/")
            }) else { throw ReleaseError.invalidApplication }
            _ = try Self.run("/usr/bin/ditto", ["-x", "-k", download.path, staging.path])
            let replacement = staging.appendingPathComponent(Self.bundleName, isDirectory: true)
            guard let staged = Bundle(url: replacement), staged.bundleIdentifier == Self.bundleIdentifier,
                  staged.infoDictionary?["CFBundleShortVersionString"] as? String == version.description,
                  let executable = staged.executableURL, files.isExecutableFile(atPath: executable.path),
                  replacement.resolvingSymlinksInPath() == replacement.standardizedFileURL else {
                throw ReleaseError.invalidApplication
            }
            _ = try Self.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", replacement.path])
            if let team = Self.signingTeam(for: bundle), Self.signingTeam(for: replacement) != team {
                throw ReleaseError.invalidApplication
            }
            return replacement
        } catch {
            try? files.removeItem(at: staging)
            throw error
        }
    }

    func install(_ replacement: URL) throws {
        let staging = replacement.deletingLastPathComponent()
        let helper = staging.appendingPathComponent("finish-update")
        do {
            guard let executable = Bundle.main.executableURL else { throw ReleaseError.invalidApplication }
            try FileManager.default.copyItem(at: executable, to: helper)
            let process = Process()
            process.executableURL = helper
            process.arguments = [Self.helperFlag, String(getpid()), bundle.path, replacement.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw ReleaseError.install("The tracker couldn’t schedule its update and restart.")
        }
    }

    static func finishUpdateIfRequested() -> Int32? {
        let arguments = CommandLine.arguments
        guard arguments.dropFirst().first == helperFlag else { return nil }
        guard arguments.count == 5, let oldPID = Int32(arguments[2]), oldPID > 1 else { return 1 }
        let installed = URL(fileURLWithPath: arguments[3], isDirectory: true)
        let staged = URL(fileURLWithPath: arguments[4], isDirectory: true)
        let staging = staged.deletingLastPathComponent()
        guard installed.pathExtension == "app", staged.lastPathComponent == bundleName,
              staging.lastPathComponent.hasPrefix(stagingPrefix),
              staging.deletingLastPathComponent() == installed.deletingLastPathComponent() else { return 1 }

        let files = FileManager.default
        let deadline = ProcessInfo.processInfo.systemUptime + 20
        while kill(oldPID, 0) == 0 && ProcessInfo.processInfo.systemUptime < deadline { usleep(100_000) }
        guard kill(oldPID, 0) != 0,
              let oldBundle = Bundle(url: installed), oldBundle.bundleIdentifier == bundleIdentifier,
              let newBundle = Bundle(url: staged), newBundle.bundleIdentifier == bundleIdentifier,
              let oldVersion = (oldBundle.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap(ReleaseVersion.init),
              let newVersion = (newBundle.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap(ReleaseVersion.init),
              oldVersion < newVersion else {
            try? files.removeItem(at: staging)
            return 1
        }

        do {
            try swap(installed, staged)
        } catch {
            _ = try? run("/usr/bin/open", ["-n", installed.path])
            try? files.removeItem(at: staging)
            return 1
        }

        do {
            _ = try run("/usr/bin/open", ["-n", installed.path])
        } catch {
            guard (try? swap(installed, staged)) != nil else { return 1 }
            _ = try? run("/usr/bin/open", ["-n", installed.path])
            try? files.removeItem(at: staging)
            return 1
        }
        // The displaced bundle stays available until Launch Services accepts the new one.
        try? files.removeItem(at: staging)
        return 0
    }

    private static func swap(_ first: URL, _ second: URL) throws {
        let result = renameatx_np(AT_FDCWD, first.path, AT_FDCWD, second.path, UInt32(RENAME_SWAP))
        guard result == 0 else { throw ReleaseError.install("macOS couldn’t replace the tracker. Use the release installer instead.") }
    }

    private static func signingTeam(for url: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }

    private static func run(_ executable: String, _ arguments: [String], capture: Bool = false) throws -> String {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = capture ? output : FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = capture ? output.fileHandleForReading.readDataToEndOfFile() : Data()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw ReleaseError.invalidApplication }
        return String(decoding: data, as: UTF8.self)
    }
}

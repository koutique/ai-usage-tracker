import CryptoKit
import Foundation

public struct ReleaseVersion: Comparable, CustomStringConvertible, Sendable {
    private let tenths: Int

    public init?(_ value: String) {
        let fields = value.split(separator: ".", omittingEmptySubsequences: false)
        guard fields.count == 2 || (fields.count == 3 && fields[2] == "0"),
              (1...3).contains(fields[0].count), fields[0].first != "0",
              fields[0].utf8.allSatisfy({ (48...57).contains($0) }),
              fields[1].count == 1, let major = Int(fields[0]), major > 0,
              let minor = Int(fields[1]), minor >= 0 else { return nil }
        tenths = major * 10 + minor
    }

    public var description: String { "\(tenths / 10).\(tenths % 10)" }

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.tenths < rhs.tenths }
}

public struct GitHubRelease: Equatable, Sendable {
    public struct Asset: Equatable, Sendable {
        public let url: URL
        public let size: Int64
        public let sha256: String

        public func verify(file: URL) throws {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            var bytes: Int64 = 0
            var digest = SHA256()
            while let chunk = try handle.read(upToCount: 65_536), !chunk.isEmpty {
                bytes += Int64(chunk.count)
                guard bytes <= size else { throw ReleaseError.integrity }
                digest.update(data: chunk)
            }
            let hex = digest.finalize().map { String(format: "%02x", $0) }.joined()
            guard bytes == size, hex == sha256 else { throw ReleaseError.integrity }
        }
    }

    public static let repository = "koutique/ai-usage-tracker"
    public static let releasesURL = URL(string: "https://github.com/\(repository)/releases")!
    public static let latestURL = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    public let version: ReleaseVersion
    public let notes: String
    public let page: URL
    public let archive: Asset
    public let installer: Asset?

    public static func newerRelease(in data: Data, current: ReleaseVersion) throws -> Self? {
        let release = try JSONDecoder().decode(Response.self, from: data)
        let tag = release.tag_name
        guard !release.draft, !release.prerelease, tag.hasPrefix("v"),
              let version = ReleaseVersion(String(tag.dropFirst())), tag == "v\(version)", version > current else { return nil }
        func asset(extension suffix: String) -> Asset? {
            let name = "AI-Usage-Tracker-\(version).\(suffix)"
            let url = releasesURL.appendingPathComponent("download").appendingPathComponent(tag).appendingPathComponent(name)
            guard let item = release.assets.first(where: { $0.name == name && $0.state == "uploaded" }),
                  item.browser_download_url == url, (1...100_000_000).contains(item.size),
                  let digest = item.digest?.lowercased(), digest.hasPrefix("sha256:") else { return nil }
            let hex = String(digest.dropFirst(7))
            guard hex.utf8.count == 64, hex.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
            return Asset(url: url, size: item.size, sha256: hex)
        }
        guard let archive = asset(extension: "zip") else { throw ReleaseError.invalidRelease }
        return Self(version: version, notes: String((release.body ?? "").prefix(32_000)),
                    page: releasesURL.appendingPathComponent("tag").appendingPathComponent(tag),
                    archive: archive, installer: asset(extension: "pkg"))
    }

    private struct Response: Decodable {
        let tag_name: String
        let body: String?
        let draft: Bool
        let prerelease: Bool
        let assets: [ReleaseAsset]
    }

    private struct ReleaseAsset: Decodable {
        let name: String
        let state: String
        let size: Int64
        let digest: String?
        let browser_download_url: URL
    }
}

public enum ReleaseError: LocalizedError {
    case unavailable, invalidRelease, integrity, download, invalidApplication, install(String)

    public var errorDescription: String? {
        switch self {
        case .unavailable: return "GitHub did not return a published release for this repository."
        case .invalidRelease: return "The release is missing a verifiable app archive."
        case .integrity: return "The download did not match the release’s SHA-256 checksum."
        case .download: return "The release download was interrupted. Try again."
        case .invalidApplication: return "The downloaded app did not pass bundle and signature verification."
        case .install(let message): return message
        }
    }
}

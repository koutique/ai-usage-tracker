import Foundation
import Testing
@testable import UsageCore

struct GitHubReleaseTests {
    private let sha256 = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"

    @Test func decimalVersionsCarryAndReadThePreviousBundleFormat() throws {
        let earlier = try #require(ReleaseVersion("1.9"))
        let later = try #require(ReleaseVersion("2.0"))
        #expect(earlier < later)
        #expect(ReleaseVersion("1.1.0") == ReleaseVersion("1.1"))
        #expect(ReleaseVersion("1.10") == nil)
        #expect(ReleaseVersion("+1.0") == nil)
    }

    @Test func onlyNewerPublishedReleasesOfferUpdates() throws {
        let current = try #require(ReleaseVersion("1.0"))
        let published = try GitHubRelease.newerRelease(in: makeRelease(), current: current)
        let release = try #require(published)
        #expect(release.version.description == "1.1")
        #expect(release.notes == "- A release change")
        #expect(try GitHubRelease.newerRelease(in: makeRelease(), current: release.version) == nil)
        #expect(try GitHubRelease.newerRelease(in: makeRelease(prerelease: true), current: current) == nil)
    }

    @Test func rejectsReleaseAssetsFromAnotherOriginOrWithoutDigest() throws {
        let current = try #require(ReleaseVersion("1.0"))
        #expect(throws: ReleaseError.self) {
            try GitHubRelease.newerRelease(in: makeRelease(host: "example.test"), current: current)
        }
        #expect(throws: ReleaseError.self) {
            try GitHubRelease.newerRelease(in: makeRelease(digest: "sha256:invalid"), current: current)
        }
    }

    @Test func checksBothDigestAndSizeOfDownloadedArchive() throws {
        let current = try #require(ReleaseVersion("1.0"))
        let published = try GitHubRelease.newerRelease(in: makeRelease(), current: current)
        let release = try #require(published)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("abc".utf8).write(to: file)
        try release.archive.verify(file: file)
        try Data("xyz".utf8).write(to: file)
        #expect(throws: ReleaseError.self) { try release.archive.verify(file: file) }
        try Data("abcd".utf8).write(to: file)
        #expect(throws: ReleaseError.self) { try release.archive.verify(file: file) }
    }

    private func makeRelease(host: String = "github.com", digest: String? = nil, prerelease: Bool = false) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "tag_name": "v1.1", "draft": false, "prerelease": prerelease, "body": "- A release change",
            "assets": [[
                "name": "AI-Usage-Tracker-1.1.zip", "state": "uploaded", "size": 3, "digest": digest ?? "sha256:\(sha256)",
                "browser_download_url": "https://\(host)/\(GitHubRelease.repository)/releases/download/v1.1/AI-Usage-Tracker-1.1.zip"
            ]]
        ])
    }
}

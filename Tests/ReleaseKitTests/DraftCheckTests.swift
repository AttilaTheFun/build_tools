import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import ProofKit
@testable import ReleaseKit

// `release check`'s rules (moved from overcast's tools/check_draft with them), its files as they're read, and what it
// does to the draft on GitHub.

/// A draft and the files it's checked against.
struct Findings: Sendable {
    var draft: DraftCheck.Draft
    var files: DraftCheck.Files
}

private func problems(_ found: Findings, expected: DraftCheck.Expected, proposed: Bool) -> [String] {
    DraftCheck.problems(found.draft, found.files, expected: expected, proposed: proposed)
}

private let commit = "a405353d57ac7f859b90fc1ab27654a85eb96c0b"

/// The web build's name.
private let site = "Overcast-0.41.1-web.zip"

private func expected(_ kind: DraftCheck.Expected.Kind = .release) -> DraftCheck.Expected {
    try! DraftCheck.Expected(app: "Overcast", bundleID: "com.example.Overcast", version: "0.41.1", commit: commit, kind: kind,
                  packages: ["ios.ipa", "macos.zip", "macos.dmg"])
}

/// A draft as the run makes it, with nothing wrong.
private func complete(_ kind: DraftCheck.Expected.Kind = .release) -> Findings {
    let expected = expected(kind)
    var files: [String: DraftCheck.FileFacts] = [:]
    for (index, name) in expected.files.union(expected.optionalFiles).sorted().enumerated() {
        files[name] = DraftCheck.FileFacts(size: 100 + index, sha256: String(repeating: "0", count: 62) + String(10 + index))
    }
    let bot = DraftCheck.Draft.Asset.Uploader(login: "github-actions[bot]")
    let signed = files.filter { expected.signed.contains($0.key) || $0.key == "SHA256SUMS" }
    return Findings(
        draft: DraftCheck.Draft(id: 7, tag: "v0.41.1", commit: commit, draft: true, prerelease: true, body: "Notes", assets: files.map {
            DraftCheck.Draft.Asset(name: $0.key, size: $0.value.size, state: "uploaded", digest: "sha256:\($0.value.sha256)", uploader: bot)
        }),
        files: DraftCheck.Files(downloaded: files, signed: signed,
        builds: expected.packages.map { package in
            DraftCheck.Build(file: package.file, bundleID: expected.bundleID, platform: package.platform, version: expected.version,
                  variant: "Production", commit: commit, size: files[package.file]!.size, sha256: files[package.file]!.sha256,
                  executableUUID: "uuid", devices: package.file.hasSuffix(".ipa") ? ["device"] : nil,
                  icon: package.file.hasSuffix(".zip") ? expected.icon : nil)
        },
        checksums: signed.filter { $0.key != "SHA256SUMS" }.mapValues(\.sha256),
        proof: kind == .release
            ? DraftCheck.Proof(app: "Overcast", version: "0.41.1", commit: commit,
                    items: [.init(id: "icon/default", result: nil), .init(id: "tests/linux", result: "passed")])
            : nil))
}

@Suite("A release's draft")
struct DraftCheckTests {
    @Test("A complete draft passes, before and after it's proposed", arguments: [DraftCheck.Expected.Kind.prerelease, .release])
    func passes(kind: DraftCheck.Expected.Kind) {
        var found = complete(kind)
        #expect(problems(found, expected: expected(kind), proposed: false) == [])
        found.draft.prerelease = false
        #expect(problems(found, expected: expected(kind), proposed: true) == [])
    }

    @Test("What a release holds, and what a pre-release does")
    func files() {
        #expect(expected().files == [
            "Overcast-0.41.1-ios.ipa", "Overcast-0.41.1-macos.zip", "Overcast-0.41.1-macos.dmg",
            "Overcast-0.41.1-icon.png", "builds.json", "SHA256SUMS", "proof.zip",
        ])
        #expect(expected(.prerelease).files == [
            "Overcast-0.41.1-ios.ipa", "Overcast-0.41.1-macos.zip", "Overcast-0.41.1-macos.dmg",
            "Overcast-0.41.1-icon.png", "builds.json", "SHA256SUMS",
        ])
    }

    @Test("Any expected file missing fails", arguments: expected().files.sorted())
    func missing(name: String) {
        var found = complete()
        found.draft.assets.removeAll { $0.name == name }
        found.files.downloaded[name] = nil
        #expect(problems(found, expected: expected(), proposed: false).contains("\(name) is missing"))
    }

    @Test("Any signed file that changed on its way fails", arguments: expected().signed.sorted())
    func changed(name: String) {
        // GitHub and the download agree with each other, but not with what was signed.
        var found = complete()
        let other = DraftCheck.FileFacts(size: 1, sha256: String(repeating: "f", count: 64))
        found.files.downloaded[name] = other
        let index = found.draft.assets.firstIndex { $0.name == name }!
        found.draft.assets[index].size = other.size
        found.draft.assets[index].digest = "sha256:\(other.sha256)"
        let said = problems(found, expected: expected(), proposed: false)
        #expect(said.contains("\(name) on the draft isn't the file the job signed"))
        #expect(said.contains("\(name)'s checksum in SHA256SUMS is wrong"))
    }

    @Test("The proof's comparison may be missing")
    func comparison() {
        var found = complete()
        found.draft.assets.removeAll { $0.name == "proof-diff.json" }
        found.files.downloaded["proof-diff.json"] = nil
        #expect(problems(found, expected: expected(), proposed: false) == [])
    }

    /// One thing wrong at a time: what's changed, and what the check must say.
    struct Fault: CustomTestStringConvertible, Sendable {
        var says: String
        var proposed = false
        var change: @Sendable (inout Findings) -> Void
        var testDescription: String { says }
    }

    @Test("One thing wrong is one thing said", arguments: [
        Fault(says: "the release is already published") { $0.draft.draft = false },
        Fault(says: "its tag is v0.41.0, not v0.41.1") { $0.draft.tag = "v0.41.0" },
        Fault(says: "it's of commit main, not \(commit)") { $0.draft.commit = "main" },
        Fault(says: "it's marked a full release before it was checked") { $0.draft.prerelease = false },
        Fault(says: "it's still marked a pre-release", proposed: true) { _ in },
        Fault(says: "Overcast-0.41.1-ios.ipa didn't finish uploading (starter)") { $0.asset("Overcast-0.41.1-ios.ipa") { $0.state = "starter" } },
        Fault(says: "builds.json wasn't uploaded by CI (someone)") { $0.asset("builds.json") { $0.uploader?.login = "someone" } },
        Fault(says: "builds.json wasn't uploaded by CI (nobody named)") { $0.asset("builds.json") { $0.uploader = nil } },
        Fault(says: "proof.zip isn't what GitHub says it stores") { $0.asset("proof.zip") { $0.digest = nil } },
        Fault(says: "proof.zip couldn't be downloaded") { $0.files.downloaded["proof.zip"] = nil },
        Fault(says: "SHA256SUMS lists ") { $0.files.checksums = [:] },
        Fault(says: "builds.json lists Overcast-0.41.1-ios.ipa, Overcast-0.41.1-macos.dmg") {
            $0.files.builds.removeAll { $0.file == "Overcast-0.41.1-macos.zip" }
        },
        Fault(says: "builds.json, Overcast-0.41.1-ios.ipa: variant Alpha, not Production") { $0.build("Overcast-0.41.1-ios.ipa") { $0.variant = "Alpha" } },
        Fault(says: "builds.json, Overcast-0.41.1-macos.dmg: commit main") { $0.build("Overcast-0.41.1-macos.dmg") { $0.commit = "main" } },
        Fault(says: "builds.json, Overcast-0.41.1-macos.zip: version 0.41.0") { $0.build("Overcast-0.41.1-macos.zip") { $0.version = "0.41.0" } },
        Fault(says: "builds.json, Overcast-0.41.1-macos.zip: its checksum or size isn't the file's") { $0.build("Overcast-0.41.1-macos.zip") { $0.sha256 = "0" } },
        Fault(says: "builds.json, Overcast-0.41.1-macos.zip: icon none") { $0.build("Overcast-0.41.1-macos.zip") { $0.icon = nil } },
        Fault(says: "builds.json, Overcast-0.41.1-ios.ipa: no devices, so no iPhone is offered it") { $0.build("Overcast-0.41.1-ios.ipa") { $0.devices = [] } },
        Fault(says: "the proof is of commit main") { $0.files.proof?.commit = "main" },
        Fault(says: "the proof is of version 0.41.0") { $0.files.proof?.version = "0.41.0" },
        Fault(says: "the proof says its tests failed") { $0.files.proof?.items[1].result = "failed" },
        Fault(says: "the proof has no tests' results") { $0.files.proof?.items.removeLast() },
        Fault(says: "proof.zip has no proof.json that can be read") { $0.files.proof = nil },
    ])
    func faults(fault: Fault) {
        var found = complete()
        fault.change(&found)
        #expect(problems(found, expected: expected(), proposed: fault.proposed) == [fault.says])
    }

    @Test("A file nobody expected fails, a second build of a platform among them")
    func extra() {
        var found = complete(.prerelease)
        let file = DraftCheck.FileFacts(size: 1, sha256: "0")
        found.files.downloaded["Overcast-0.41.1-ios-alpha.ipa"] = file
        found.draft.assets.append(.init(name: "Overcast-0.41.1-ios-alpha.ipa", size: 1, state: "uploaded", digest: "sha256:0",
                                        uploader: .init(login: "github-actions[bot]")))
        #expect(problems(found, expected: expected(.prerelease), proposed: false) == ["Overcast-0.41.1-ios-alpha.ipa isn't expected"])
    }

    @Test("A web build passes where the job made one, listed with the rest", arguments: [DraftCheck.Expected.Kind.prerelease, .release])
    func web(kind: DraftCheck.Expected.Kind) async throws {
        let found = complete(kind).withWeb(site)
        #expect(problems(found, expected: expected(kind), proposed: false) == [])
        let said = try await OneRelease(found.draft).check(found, kind: kind, propose: kind == .release)
        #expect(said.contains("  \(site) (9 bytes)"))
    }

    @Test("One thing wrong with a web build is one thing said", arguments: [
        Fault(says: "\(site) has no index.html at its top") { $0.files.sites = [] },
        Fault(says: "\(site) is missing") { found in
            found.draft.assets.removeAll { $0.name == site }
            found.files.downloaded[site] = nil
        },
        Fault(says: "\(site) on the draft isn't the file the job signed") { $0.files.signed[site]!.size = 1 },
        Fault(says: "\(site)'s checksum in SHA256SUMS is wrong") { $0.files.checksums[site] = "0" },
        Fault(says: "\(site) wasn't uploaded by CI (someone)") { $0.asset(site) { $0.uploader?.login = "someone" } },
        Fault(says: "builds.json lists Overcast-0.41.1-ios.ipa, Overcast-0.41.1-macos.dmg, Overcast-0.41.1-macos.zip, \(site)") {
            var line = $0.files.builds[0]
            line.file = site
            $0.files.builds.append(line)
        },
    ])
    func webFaults(fault: Fault) {
        var found = complete().withWeb(site)
        fault.change(&found)
        #expect(problems(found, expected: expected(), proposed: false) == [fault.says])
    }

    @Test("A web build the job didn't make fails")
    func webFromElsewhere() {
        var found = complete().withWeb(site)
        found.files.signed[site] = nil
        found.files.checksums[site] = nil
        let said = problems(found, expected: expected(), proposed: false)
        #expect(said.count == 2 && said[0].hasPrefix("the job signed ") && said[1].hasPrefix("SHA256SUMS lists "))
    }

    @Test("A file it doesn't know fails still, beside a web build", arguments: [
        "Overcast-0.41.0-web.zip", "Other-0.41.1-web.zip", "Overcast-0.41.1-web-alpha.zip", "Overcast-0.41.1-web.tar.gz", "notes.txt",
    ])
    func unknown(name: String) {
        let found = complete().withWeb(site).with(name)
        #expect(problems(found, expected: expected(), proposed: false).contains("\(name) isn't expected"))
    }

    @Test("sha256sum's lines are read")
    func sums() {
        #expect(DraftCheck.checksums("ab  one.zip\ncd *two.ipa\n\nbad\n") == ["one.zip": "ab", "two.ipa": "cd"])
    }
}

private extension Findings {
    /// With one more file that the job made and the draft has.
    func with(_ name: String) -> Findings {
        var found = self
        let file = DraftCheck.FileFacts(size: 9, sha256: String(repeating: "9", count: 64))
        found.files.downloaded[name] = file
        found.files.signed[name] = file
        found.files.checksums[name] = file.sha256
        found.draft.assets.append(.init(name: name, size: file.size, state: "uploaded", digest: "sha256:\(file.sha256)",
                                        uploader: .init(login: "github-actions[bot]")))
        return found
    }

    func withWeb(_ name: String) -> Findings {
        var found = with(name)
        found.files.sites = [name]
        return found
    }

    mutating func asset(_ name: String, _ change: (inout DraftCheck.Draft.Asset) -> Void) {
        change(&draft.assets[draft.assets.firstIndex { $0.name == name }!])
    }

    mutating func build(_ file: String, _ change: (inout DraftCheck.Build) -> Void) {
        change(&files.builds[files.builds.firstIndex { $0.file == file }!])
    }
}

@Test func aSpacedNameAndOneZip() throws {
    let expected = try DraftCheck.Expected(app: "Safari Migrator", bundleID: "b", version: "0.2.1", commit: "c", kind: .prerelease, packages: ["macos.zip"])
    #expect(expected.files == ["Safari-Migrator-0.2.1-macos.zip", "Safari-Migrator-0.2.1-icon.png", "builds.json", "SHA256SUMS"])
    // The icon is written beside a Mac app's .zip alone.
    let phone = try DraftCheck.Expected(app: "A", bundleID: "b", version: "1.0.1", commit: "c", kind: .prerelease, packages: ["ios.ipa", "android.apk"])
    #expect(phone.files == ["A-1.0.1-ios.ipa", "A-1.0.1-android.apk", "builds.json", "SHA256SUMS"])
}

@Test(arguments: [[], ["macos.pkg"], ["ios.ipa", "ios.ipa"]])
func packagesItDoesntKnowAreRefused(_ packages: [String]) {
    #expect(throws: ReleaseError.self) { try DraftCheck.Expected(app: "A", bundleID: "b", version: "1.0.1", commit: "c", kind: .release, packages: packages) }
}

@Test func theFilesAreReadFromTheirFolders() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("draft-check-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let downloaded = root.appendingPathComponent("draft"), signed = root.appendingPathComponent("assets"), proof = root.appendingPathComponent("proof")
    for folder in [downloaded, signed, proof] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    try Data("abc".utf8).write(to: signed.appendingPathComponent("a"))
    try Data(#"[{"file":"a","bundleID":"b","platform":"ios","version":"1","variant":"Production","commit":"c","size":3,"sha256":"x","more":1}]"#.utf8)
        .write(to: downloaded.appendingPathComponent("builds.json"))
    try Data("ab  a\n".utf8).write(to: downloaded.appendingPathComponent("SHA256SUMS"))
    try Data(#"{"app":"A","version":"1","commit":"c","items":[{"id":"unit","result":"passed"}]}"#.utf8).write(to: proof.appendingPathComponent("proof.json"))
    try ZipWriter.zip(folder: proof.path).write(to: downloaded.appendingPathComponent("proof.zip"))
    let files = try DraftCheck.Files(downloaded: downloaded, signed: signed)
    #expect(files.signed == ["a": DraftCheck.FileFacts(size: 3, sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")])
    #expect(Set(files.downloaded.keys) == ["builds.json", "SHA256SUMS", "proof.zip"])
    #expect(files.builds.map(\.file) == ["a"])
    #expect(files.checksums == ["a": "ab"])
    #expect(files.proof?.items.first?.result == "passed")
}

@Test func aWebBuildsIndexIsLookedForAtItsTop() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("draft-check-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let downloaded = root.appendingPathComponent("draft"), top = root.appendingPathComponent("top"), inside = root.appendingPathComponent("inside")
    for folder in [downloaded, top, inside.appendingPathComponent("site")] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    try Data("<html>".utf8).write(to: top.appendingPathComponent("index.html"))
    try Data("<html>".utf8).write(to: inside.appendingPathComponent("site/index.html"))
    try ZipWriter.zip(folder: top.path).write(to: downloaded.appendingPathComponent("A-1.0.1-web.zip"))
    try ZipWriter.zip(folder: inside.path).write(to: downloaded.appendingPathComponent("B-1.0.1-web.zip"))
    try Data("not a zip".utf8).write(to: downloaded.appendingPathComponent("C-1.0.1-web.zip"))
    #expect(try DraftCheck.Files(downloaded: downloaded, signed: top).sites == ["A-1.0.1-web.zip"])
}

/// One release on GitHub: what a PATCH says changes it, and the answers a test asks for go wrong.
private final class OneRelease: GitHubTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var release: [String: Any]
    private(set) var marks: [Bool] = []
    /// How many of the next lists still show the release as it was before the last change.
    var lag = 0
    /// Done to the release right after it's marked a full release.
    var afterProposal: ((inout [String: Any]) -> Void)?
    private var before: [String: Any]

    init(_ draft: DraftCheck.Draft) {
        release = [
            "id": draft.id, "tag_name": draft.tag, "target_commitish": draft.commit, "draft": draft.draft, "prerelease": draft.prerelease,
            "body": draft.body ?? "", "assets": draft.assets.map {
                ["name": $0.name, "size": $0.size, "state": $0.state, "digest": $0.digest ?? "", "uploader": ["login": $0.uploader?.login ?? ""]] as [String: Any]
            },
        ]
        before = release
    }

    var prerelease: Bool { lock.withLock { release["prerelease"] as! Bool } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock {
            func reply(_ object: Any) -> (Data, HTTPURLResponse) {
                (try! JSONSerialization.data(withJSONObject: object), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: [:])!)
            }
            guard request.httpMethod == "PATCH" else {
                if lag > 0, !marks.isEmpty { lag -= 1; return reply([before]) }
                return reply([release])
            }
            let body = try! JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            #expect(body["body"] as? String == "Notes" && body["tag_name"] as? String == "v0.41.1" && body["target_commitish"] as? String == commit)
            before = release
            release["prerelease"] = body["prerelease"]
            marks.append(body["prerelease"] as! Bool)
            if marks == [false] { afterProposal?(&release) }
            return reply(release)
        }
    }

    func check(_ found: Findings, kind: DraftCheck.Expected.Kind = .release, propose: Bool = true) async throws -> String {
        try await Releasing(github: GitHub(repository: "o/r", token: "token", transport: self, pause: { _ in }))
            .check(expected(kind), files: found.files, propose: propose, sleep: { _ in })
    }
}

@Suite("A draft's check on GitHub")
struct DraftProposalTests {
    @Test func aCompleteDraftIsProposed() async throws {
        let found = complete(), gitHub = OneRelease(found.draft)
        #expect(try await gitHub.check(found).hasPrefix("v0.41.1's draft is complete and proposed: 8 files"))
        #expect(gitHub.marks == [false])
        #expect(!gitHub.prerelease)
    }

    @Test func aPrereleaseIsLeftOne() async throws {
        let found = complete(.prerelease), gitHub = OneRelease(found.draft)
        _ = try await gitHub.check(found, kind: .prerelease, propose: false)
        #expect(gitHub.marks == [])
        await #expect(throws: ReleaseError.self) { try await gitHub.check(found, kind: .prerelease) }
        #expect(gitHub.marks == [])
    }

    @Test func anIncompleteDraftIsNeverProposed() async {
        var found = complete()
        found.draft.assets.removeAll { $0.name == "proof.zip" }
        let gitHub = OneRelease(found.draft)
        await #expect(throws: DraftCheck.Refused.self) { try await gitHub.check(found) }
        #expect(gitHub.marks == [])
    }

    @Test func aListThatLagsIsReadAgain() async throws {
        let found = complete(), gitHub = OneRelease(found.draft)
        gitHub.lag = 2
        _ = try await gitHub.check(found)
        #expect(gitHub.marks == [false])
    }

    @Test func aDraftThatChangedOnceProposedIsAPrereleaseAgain() async {
        let found = complete(), gitHub = OneRelease(found.draft)
        gitHub.afterProposal = { $0["assets"] = [] }
        await #expect(throws: DraftCheck.Refused.self) { try await gitHub.check(found) }
        #expect(gitHub.marks == [false, true])
        #expect(gitHub.prerelease)
    }

    @Test func oneThatWasPublishedMeanwhileIsLeftAlone() async {
        let found = complete(), gitHub = OneRelease(found.draft)
        gitHub.afterProposal = { $0["draft"] = false }
        await #expect(throws: DraftCheck.Refused.self) { try await gitHub.check(found) }
        #expect(gitHub.marks == [false])
    }
}

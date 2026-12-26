import Crypto
import Foundation
import ProofKit

/// Whether a draft holds exactly what its job made (`release check`), moved here from the copies overcast and
/// safari_migrator kept as tools/check_draft: what an owner publishes is what the draft holds, and nothing runs after.
/// The rules read no network and no files, so each is tested as it is.
public enum DraftCheck {
    /// How a web build's file name ends, after `<App>-<version>`.
    static let webSuffix = "-web.zip"

    /// What the run drafted.
    public struct Expected: Sendable {
        public enum Kind: String, Sendable {
            /// The builds alone.
            case prerelease
            /// What the owner publishes: the same builds, with the proof.
            case release
        }

        struct Package {
            var file: String
            /// As it was asked for: `macos.zip`.
            var kind: String
            var platform: String
            var ext: String
        }

        /// The packages a release can have, named by what follows `<App>-<version>-` in their files' names.
        public static let kinds = ["ios.ipa", "macos.zip", "macos.dmg", "android.apk"]

        public var app: String
        public var bundleID: String
        public var version: String
        public var commit: String
        public var kind: Kind
        let packages: [Package]

        /// `packages`: some of `kinds`, one builds.json line each.
        public init(app: String, bundleID: String, version: String, commit: String, kind: Kind, packages: [String]) throws {
            guard !packages.isEmpty, Set(packages).count == packages.count, Set(packages).isSubset(of: Self.kinds) else {
                throw ReleaseError("the packages are some of \(Self.kinds.joined(separator: ", ")), each once, not \(packages.joined(separator: ", "))")
            }
            self.app = app
            self.bundleID = bundleID
            self.version = version
            self.commit = commit
            self.kind = kind
            let base = Self.base(app: app, version: version)
            self.packages = packages.map { kind in
                let parts = kind.split(separator: ".").map(String.init)
                return Package(file: "\(base)-\(kind)", kind: kind, platform: parts[0], ext: parts[1])
            }
        }

        /// How `sign` starts each file's name (SignKit's BuildDescription.assetName).
        static func base(app: String, version: String) -> String {
            "\(app.replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: "/", with: "-"))-\(version)"
        }

        /// A Mac app's icon, which `sign` writes beside its .zip.
        var icon: String? { packages.contains { $0.kind == "macos.zip" } ? "\(Self.base(app: app, version: version))-icon.png" : nil }

        /// What the signing step makes, all listed in SHA256SUMS but itself.
        var signed: Set<String> { Set(packages.map(\.file) + [icon, "builds.json"].compactMap { $0 }) }

        /// A web build, which has no builds.json line (it's a site to deploy, not an app to install): checked like the
        /// signed files where the job made one, and never asked for where it didn't.
        var web: String { "\(Self.base(app: app, version: version))\(DraftCheck.webSuffix)" }

        /// Every file the draft must have.
        public var files: Set<String> { signed.union(["SHA256SUMS"]).union(kind == .release ? ["proof.zip"] : []) }

        /// Files it may have: the proof's comparison isn't made when GitHub or the last proof can't be read.
        public var optionalFiles: Set<String> { kind == .release ? ["proof-diff.json"] : [] }
    }

    /// A draft release as GitHub's API describes it: the fields the check reads.
    public struct Draft: Decodable, Sendable {
        public struct Asset: Decodable, Sendable {
            public struct Uploader: Decodable, Sendable {
                public var login: String
            }

            public var name: String
            public var size: Int
            public var state: String
            /// "sha256:<hex>", as GitHub computed it on upload.
            public var digest: String?
            public var uploader: Uploader?
        }

        public var id: Int
        public var tag: String
        public var commit: String
        public var draft: Bool
        public var prerelease: Bool
        public var body: String?
        public var assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case id, tag = "tag_name", commit = "target_commitish", draft, prerelease, body, assets
        }
    }

    /// One file's line in builds.json (shireworks' docs/RELEASE_ASSETS.md).
    public struct Build: Decodable, Sendable {
        public var file: String
        public var bundleID: String
        public var platform: String
        public var version: String
        public var variant: String
        public var commit: String
        public var size: Int
        public var sha256: String
        public var executableUUID: String?
        public var devices: [String]?
        public var icon: String?
    }

    /// proof.zip's proof.json: whose proof it is, and its tests' results.
    public struct Proof: Decodable, Sendable {
        public struct Item: Decodable, Sendable {
            public var id: String
            public var result: String?
        }

        public var app: String
        public var version: String
        public var commit: String
        public var items: [Item]
    }

    /// A file's bytes, as this job read them.
    public struct FileFacts: Equatable, Sendable {
        public var size: Int
        public var sha256: String

        public init(size: Int, sha256: String) {
            self.size = size
            self.sha256 = sha256
        }
    }

    /// The files the check compares, beside the draft itself.
    public struct Files: Sendable {
        /// The draft's files, downloaded from it.
        public var downloaded: [String: FileFacts]
        /// The files the job signed, before they were attached.
        public var signed: [String: FileFacts]
        /// The downloaded builds.json's lines.
        public var builds: [Build]
        /// The downloaded SHA256SUMS' lines: a file's name to its checksum.
        public var checksums: [String: String]
        public var proof: Proof?
        /// The downloaded web builds with an index.html at their top, by name.
        var sites: Set<String>

        init(downloaded: [String: FileFacts], signed: [String: FileFacts], builds: [Build], checksums: [String: String], proof: Proof?,
             sites: Set<String> = []) {
            self.downloaded = downloaded
            self.signed = signed
            self.builds = builds
            self.checksums = checksums
            self.proof = proof
            self.sites = sites
        }

        /// Read from the folder the draft was just downloaded into and the folder the job signed into. What can't be read
        /// is left out, and the check says so.
        public init(downloaded: URL, signed: URL) throws {
            func read(_ name: String) -> Data? { try? Data(contentsOf: downloaded.appendingPathComponent(name)) }
            let facts = try DraftCheck.facts(downloaded)
            self.init(downloaded: facts, signed: try DraftCheck.facts(signed),
                      builds: read("builds.json").flatMap { try? JSONDecoder().decode([Build].self, from: $0) } ?? [],
                      checksums: DraftCheck.checksums(read("SHA256SUMS").map { String(decoding: $0, as: UTF8.self) } ?? ""),
                      proof: read("proof.zip").flatMap { try? zipEntry("proof.json", in: $0) }.flatMap { try? JSONDecoder().decode(Proof.self, from: $0) },
                      sites: Set(facts.keys.filter { name in
                          name.hasSuffix(DraftCheck.webSuffix)
                              && read(name).flatMap { try? zipEntry("index.html", in: $0) }?.isEmpty == false
                      }))
        }
    }

    /// Everything wrong with a draft, each a line of its own.
    public struct Refused: Error {
        public let problems: [String]
    }

    /// Every way the draft isn't what was expected, all of them rather than the first; empty when it may go on.
    /// `proposed`: it's already marked a full release, not a pre-release still being filled.
    public static func problems(_ draft: Draft, _ found: Files, expected: Expected, proposed: Bool) -> [String] {
        var problems: [String] = []
        func require(_ condition: Bool, _ problem: @autoclosure () -> String) {
            if !condition { problems.append(problem()) }
        }

        require(draft.draft, "the release is already published")
        require(draft.tag == "v\(expected.version)", "its tag is \(draft.tag), not v\(expected.version)")
        require(draft.commit == expected.commit, "it's of commit \(draft.commit), not \(expected.commit)")
        require(draft.prerelease == !proposed, proposed ? "it's still marked a pre-release" : "it's marked a full release before it was checked")

        let names = draft.assets.map(\.name)
        require(Set(names).count == names.count, "two of its files share a name")
        // A web build, where the job made one or the draft has one: then both must.
        let web = found.signed[expected.web] != nil || names.contains(expected.web) ? [expected.web] : []
        let signed = expected.signed.union(web), files = expected.files.union(web)
        for name in files.subtracting(names).sorted() { problems.append("\(name) is missing") }
        for name in Set(names).subtracting(files).subtracting(expected.optionalFiles).sorted() {
            problems.append("\(name) isn't expected")
        }

        for asset in draft.assets {
            require(asset.state == "uploaded", "\(asset.name) didn't finish uploading (\(asset.state))")
            require(asset.uploader?.login == "github-actions[bot]", "\(asset.name) wasn't uploaded by CI (\(asset.uploader?.login ?? "nobody named"))")
            guard let file = found.downloaded[asset.name] else {
                problems.append("\(asset.name) couldn't be downloaded")
                continue
            }
            require(asset.digest == "sha256:\(file.sha256)" && asset.size == file.size, "\(asset.name) isn't what GitHub says it stores")
        }

        // Byte for byte what the job signed.
        require(Set(found.signed.keys) == signed.union(["SHA256SUMS"]),
                "the job signed \(found.signed.keys.sorted().joined(separator: ", ")), not what was expected")
        for (name, file) in found.signed.sorted(by: { $0.key < $1.key }) {
            if let downloaded = found.downloaded[name] { require(downloaded == file, "\(name) on the draft isn't the file the job signed") }
        }

        require(Set(found.checksums.keys) == signed, "SHA256SUMS lists \(found.checksums.keys.sorted().joined(separator: ", "))")
        for (name, checksum) in found.checksums.sorted(by: { $0.key < $1.key }) {
            if let file = found.downloaded[name] { require(checksum == file.sha256, "\(name)'s checksum in SHA256SUMS is wrong") }
        }

        for name in web where found.downloaded[name] != nil {
            require(found.sites.contains(name), "\(name) has no index.html at its top")
        }

        problems += buildProblems(found, expected: expected)

        if expected.kind == .release {
            if let proof = found.proof {
                require(proof.app == expected.app, "the proof is of \(proof.app)")
                require(proof.version == expected.version, "the proof is of version \(proof.version)")
                require(proof.commit == expected.commit, "the proof is of commit \(proof.commit)")
                let results = proof.items.compactMap(\.result)
                require(!results.isEmpty, "the proof has no tests' results")
                require(results.allSatisfy { $0 == "passed" }, "the proof says its tests failed")
            } else {
                problems.append("proof.zip has no proof.json that can be read")
            }
        }
        return problems
    }

    /// builds.json: one line for each package, each true of its file.
    private static func buildProblems(_ found: Files, expected: Expected) -> [String] {
        var problems: [String] = []
        let packages = expected.packages
        let listed = found.builds.map(\.file)
        if listed.sorted() != packages.map(\.file).sorted() {
            problems.append("builds.json lists \(listed.sorted().joined(separator: ", "))")
        }
        for package in packages {
            guard let build = found.builds.first(where: { $0.file == package.file }) else { continue }
            func require(_ condition: Bool, _ problem: String) {
                if !condition { problems.append("builds.json, \(package.file): \(problem)") }
            }
            require(build.platform == package.platform, "platform \(build.platform)")
            require(build.variant == "Production", "variant \(build.variant), not Production")
            require(build.version == expected.version, "version \(build.version)")
            require(build.commit == expected.commit, "commit \(build.commit)")
            require(build.bundleID == expected.bundleID, "bundle id \(build.bundleID)")
            if let file = found.downloaded[package.file] {
                require(build.sha256 == file.sha256 && build.size == file.size, "its checksum or size isn't the file's")
            }
            if package.platform != "android" { require(build.executableUUID?.isEmpty == false, "no executableUUID") }
            if package.ext == "ipa" { require(build.devices?.isEmpty == false, "no devices, so no iPhone is offered it") }
            if package.kind == "macos.zip" { require(build.icon == expected.icon, "icon \(build.icon ?? "none")") }
        }
        return problems
    }

    /// SHA256SUMS' lines, as sha256sum writes them ("<hex>  <name>").
    static func checksums(_ text: String) -> [String: String] {
        var sums: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let words = line.split(separator: " ", maxSplits: 1)
            guard words.count == 2 else { continue }
            sums[words[1].trimmingCharacters(in: ["*", " "])] = String(words[0])
        }
        return sums
    }

    /// Each file at a folder's top, by name, read a piece at a time (a build can be hundreds of megabytes).
    static func facts(_ folder: URL) throws -> [String: FileFacts] {
        var facts: [String: FileFacts] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            var isFolder: ObjCBool = false
            let file = folder.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isFolder), !isFolder.boolValue else { continue }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            var hash = SHA256(), size = 0
            while let piece = try handle.read(upToCount: 1 << 20), !piece.isEmpty {
                hash.update(data: piece)
                size += piece.count
            }
            facts[name] = FileFacts(size: size, sha256: hash.finalize().map { String(format: "%02x", $0) }.joined())
        }
        return facts
    }
}

extension Releasing {
    /// Throws `DraftCheck.Refused` unless `expected.version`'s draft holds exactly what the job signed, complete and for
    /// its commit; else says what it holds.
    ///
    /// The draft is a pre-release until then, so an unfinished one can't be published as the latest. `propose` (a
    /// release's): a complete one is marked a full release and looked at once more as the owner will see it. If that
    /// can't be done, or it isn't right any more, it's made a pre-release again and refused.
    ///
    /// GitHub's list can lag a moment behind a change, so a draft that isn't right is looked at again after each of
    /// `waits`' seconds.
    public func check(_ expected: DraftCheck.Expected, files: DraftCheck.Files, propose: Bool, waits: [Int] = [5, 15],
                      sleep: (Int) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) async throws -> String {
        let tag = "v\(expected.version)"
        func look(proposed: Bool) async throws -> DraftCheck.Draft {
            var waiting = waits[...]
            while true {
                guard let draft = try await github.draft(tag: tag) else { throw ReleaseError("no release \(tag) in \(github.repository)") }
                let problems = DraftCheck.problems(draft, files, expected: expected, proposed: proposed)
                if problems.isEmpty { return draft }
                guard let wait = waiting.popFirst() else { throw DraftCheck.Refused(problems: problems) }
                try await sleep(wait)
            }
        }
        var draft = try await look(proposed: false)
        if propose {
            guard expected.kind == .release else { throw ReleaseError("a pre-release isn't proposed") }
            func mark(prerelease: Bool) async throws {
                try await github.updateRelease(id: draft.id, tag: tag, commit: expected.commit, prerelease: prerelease, body: draft.body ?? "")
            }
            do {
                try await mark(prerelease: false)
                draft = try await look(proposed: true)
            } catch {
                do {
                    // One published meanwhile is no longer this job's to change.
                    if try await github.draft(tag: tag)?.draft == true { try await mark(prerelease: true) }
                } catch let unmarked {
                    throw ReleaseError("\(tag) isn't right and couldn't be made a pre-release again (\(unmarked)): don't publish it. \(Self.said(error))")
                }
                throw error
            }
        }
        let held = draft.assets.sorted { $0.name < $1.name }.map { "\n  \($0.digest ?? "")  \($0.name) (\($0.size) bytes)" }.joined()
        return "\(tag)'s draft is complete\(propose ? " and proposed" : ""): \(draft.assets.count) files, each what this job made\(held)"
    }

    private static func said(_ error: any Error) -> String {
        (error as? DraftCheck.Refused)?.problems.joined(separator: "; ") ?? "\(error)"
    }
}

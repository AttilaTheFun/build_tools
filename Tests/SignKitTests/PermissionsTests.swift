import Foundation
import Testing
@testable import ProofKit
@testable import SignKit

// An app's modes (Permissions): set whatever the umask, and read again in the finished zip and disk image.

private func folder(_ name: String) throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("build-tools-\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

private func write(_ path: URL, _ mode: Int, _ text: String = "x") throws {
    try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: path)
    try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path.path)
}

private func octal(_ items: [Permissions.Item]) -> [String: String] {
    Dictionary(items.map { ($0.path.hasSuffix("/") ? String($0.path.dropLast()) : $0.path, String($0.mode & 0o7777, radix: 8)) },
               uniquingKeysWith: { first, _ in first })
}

@Test func anAppsModesAreMadeEveryonesAndNothingOutsideItIsTouched() throws {
    let root = try folder("modes")
    defer { try? FileManager.default.removeItem(at: root) }
    let app = root.appendingPathComponent("Mac.app"), key = root.appendingPathComponent("key.p12")
    try write(key, 0o600)
    try write(app.appendingPathComponent("Contents/MacOS/main"), 0o700)
    try write(app.appendingPathComponent("Contents/Resources/a.png"), 0o600)
    try write(app.appendingPathComponent("Contents/Resources/b.png"), 0o664)
    // A link out of the app: neither it nor the key it points at changes.
    try FileManager.default.createSymbolicLink(atPath: app.appendingPathComponent("Contents/link").path, withDestinationPath: key.path)
    for closed in ["Contents/Resources", "Contents/MacOS", "Contents", ""] {
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: app.appendingPathComponent(closed).path)
    }
    #expect(throws: SignError.self) { try Permissions.check(Permissions.items(of: app.path), in: "Mac.app") }
    try Permissions.normalize(app.path)
    let items = try Permissions.items(of: app.path)
    try Permissions.check(items, in: "Mac.app")
    var modes = octal(items)
    modes["Mac.app/Contents/link"] = nil
    #expect(modes == ["Mac.app": "755", "Mac.app/Contents": "755", "Mac.app/Contents/MacOS": "755", "Mac.app/Contents/MacOS/main": "755",
                      "Mac.app/Contents/Resources": "755", "Mac.app/Contents/Resources/a.png": "644", "Mac.app/Contents/Resources/b.png": "644"])
    #expect(octal(try Permissions.items(of: key.path)) == ["key.p12": "600"])
}

@Test func whatOthersCantOpenIsRefusedAndNamed() throws {
    func open(_ mode: UInt32) -> Bool { Permissions.Item(path: "a", mode: mode).isOpenToAll }
    #expect(open(0o100644) && open(0o100755) && open(0o040755) && open(0o120700))
    // Others or the group left out, a folder nobody else can enter, a program nobody else can run.
    #expect(!open(0o100640) && !open(0o100604) && !open(0o040744) && !open(0o100744) && !open(0))
    let error = #expect(throws: SignError.self) {
        try Permissions.check([.init(path: "Mac.app", mode: 0o040755), .init(path: "Mac.app/secret", mode: 0o100600)], in: "Mac.zip")
    }
    #expect(error.map { "\($0)" }?.contains("600 Mac.app/secret") == true)
    #expect(throws: SignError.self) { try Permissions.check([], in: "Mac.zip") }
}

@Test(.enabled(if: Tool.find("zip") != nil))
func aZipsModesAreReadFromIt() async throws {
    let root = try folder("zip-modes")
    defer { try? FileManager.default.removeItem(at: root) }
    try write(root.appendingPathComponent("Mac.app/main"), 0o755)
    try write(root.appendingPathComponent("Mac.app/profile"), 0o600)
    try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("Mac.app/link").path, withDestinationPath: "main")
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.appendingPathComponent("Mac.app").path)
    let zip = try #require(Tool.find("zip")), path = root.appendingPathComponent("Mac.zip").path
    #expect(try await zip.run(["-qry", "-X", path, "Mac.app"], in: root.path).ok)
    let items = try Permissions.items(ofZip: path), modes = octal(items)
    #expect(items.count == 4 && items.contains { $0.isLink })
    #expect(modes["Mac.app"] == "700" && modes["Mac.app/main"] == "755" && modes["Mac.app/profile"] == "600")
    #expect(throws: SignError.self) { try Permissions.check(items, in: "Mac.zip") }
    // Cut short, or no zip at all: refused, not passed.
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    try Data(data.dropFirst(200)).write(to: URL(fileURLWithPath: path))
    #expect(throws: SignError.self) { try Permissions.items(ofZip: path) }
    try Data("no".utf8).write(to: URL(fileURLWithPath: path))
    #expect(throws: SignError.self) { try Permissions.items(ofZip: path) }
}

/// A small disk image as `dmg` lays one out: an HFS+ volume's header and its catalog, one leaf to `split` records, in a
/// UDIF image of 4 KiB chunks, zlib's and stored by turns.
func diskImage(_ items: [(id: Int, parent: Int, name: String, mode: Int)], split: Int = 2, kind: Int? = nil) throws -> Data {
    func big(_ value: Int, _ length: Int) -> Data { Data((0..<length).reversed().map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }) }
    let block = 4096
    func node(next: Int, _ records: [Data]) -> Data {
        var body = big(next, 4) + big(0, 4) + Data([0xFF, 1]) + big(records.count, 2) + big(0, 2), offsets: [Int] = []
        for record in records {
            offsets.append(body.count)
            body += record
        }
        offsets.append(body.count)
        body += Data(count: block - body.count - 2 * offsets.count)
        return body + offsets.reversed().reduce(Data()) { $0 + big($1, 2) }
    }
    let records = items.map { item -> Data in
        let units = Array(item.name.utf16)
        let key = big(6 + 2 * units.count, 2) + big(item.parent, 4) + big(units.count, 2) + units.reduce(Data()) { $0 + big(Int($1), 2) }
        let isFolder = item.mode & 0o170000 == 0o040000
        return key + big(isFolder ? 1 : 2, 2) + Data(count: 6) + big(item.id, 4) + Data(count: 30) + big(item.mode, 2) + Data(count: 44)
    }
    let leaves = stride(from: 0, to: records.count, by: split).map { Array(records[$0..<min($0 + split, records.count)]) }
    var catalog = Data(count: 14) + big(1, 2) + big(1, 4) + big(records.count, 4) + big(1, 4) + big(leaves.count, 4) + big(block, 2)
    catalog += Data(count: block - catalog.count)
    for (index, leaf) in leaves.enumerated() { catalog += node(next: index + 1 < leaves.count ? index + 2 : 0, leaf) }
    var volume = Data(count: 1024) + Data("H+".utf8) + Data(count: 38) + big(block, 4) + Data(count: 228)
    volume += big(catalog.count, 8) + big(block, 4) + big(catalog.count / block, 4) + big(1, 4) + big(catalog.count / block, 4)
    volume += Data(count: block - volume.count) + catalog

    var fork = Data(), entries = Data()
    let chunks = volume.count / block
    for index in 0..<chunks {
        let raw = Data(volume[(index * block)..<((index + 1) * block)])
        let stored = kind == nil && index % 2 == 1, bytes = stored ? raw : try Inflate.deflate(raw)
        entries += big(kind ?? (stored ? 1 : 0x8000_0005), 4) + big(0, 4) + big(index * 8, 8) + big(8, 8) + big(fork.count, 8) + big(bytes.count, 8)
        fork += bytes
    }
    entries += big(0xFFFF_FFFF, 4) + big(0, 4) + big(chunks * 8, 8) + big(0, 8) + big(fork.count, 8) + big(0, 8)
    let mish = Data("mish".utf8) + big(1, 4) + big(0, 8) + big(chunks * 8, 8) + big(0, 8) + Data(count: 168) + big(chunks + 1, 4) + entries
    let plist = try PropertyListSerialization.data(fromPropertyList: ["resource-fork": ["blkx": [["Data": mish]]]], format: .xml, options: 0)
    let trailer = Data("koly".utf8) + Data(count: 212) + big(fork.count, 8) + big(plist.count, 8) + Data(count: 280)
    return fork + plist + trailer
}

/// The volume of a disk image of Mac.app, its folder `Contents` and its profile with these modes.
func macVolume(contents: Int = 0o755, profile: Int = 0o644) -> [(id: Int, parent: Int, name: String, mode: Int)] {
    [(2, 1, "Mac", 0o040755), (17, 2, "Applications", 0o120755), (16, 2, "Mac.app", 0o040755), (18, 16, "Contents", 0o040000 | contents),
     (19, 18, "embedded.provisionprofile", 0o100000 | profile)]
}

@Test func aDiskImagesModesAreReadFromIt() throws {
    let root = try folder("image-modes")
    defer { try? FileManager.default.removeItem(at: root) }
    let path = root.appendingPathComponent("Mac.dmg")
    func modes(_ image: Data) throws -> [Permissions.Item] {
        try image.write(to: path)
        return try DiskImage.items(of: path.path)
    }
    for split in [1, 2, 5] {
        let items = try modes(diskImage(macVolume(), split: split))
        #expect(items.map(\.path) == ["Mac", "Applications", "Mac.app", "Mac.app/Contents", "Mac.app/Contents/embedded.provisionprofile"])
        try Permissions.check(items, in: "Mac.dmg")
    }
    for closed in [macVolume(contents: 0o700), macVolume(profile: 0o600)] {
        let items = try modes(diskImage(closed))
        #expect(throws: SignError.self) { try Permissions.check(items, in: "Mac.dmg") }
    }
    // What can't be read is refused, never passed: another compression, no volume, no image, one cut short.
    #expect(throws: SignError.self) { try modes(diskImage(macVolume(), kind: 0x8000_0007)) }
    #expect(throws: SignError.self) { try modes(Data("image\n".utf8)) }
    let whole = try diskImage(macVolume())
    #expect(throws: (any Error).self) { try modes(Data(whole.dropFirst(100))) }
}

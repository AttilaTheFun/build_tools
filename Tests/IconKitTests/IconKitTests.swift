import Foundation
@testable import IconKit
import Testing

/// A small catalog laid out as actool lays one out: an icon's stack and one drawn image, a colour, and the icon's facet.
private struct Catalog {
    var imageName = "App1024x1024_UIAppearanceAny_0A1B2C3D-0000-4000-8000-0123456789AB-812-0123456789ABCDEF.png"
    var pixels: [UInt8] = [1, 2, 3]
    var rows = 64
    var colour: [UInt8] = [9, 9, 9]
    var facetPart: UInt8 = 220
    var xcode = "Xcode 27.2 (27B52) via AssetCatalogAgent-AssetRuntime"
    var encoder = "[IR-120(hw)]"

    static func little(_ value: Int) -> [UInt8] { big32(value).reversed() }

    static func rendition(_ name: String, layout: UInt8, payload: [UInt8]) -> [UInt8] {
        var block = Array("ISTC".utf8) + [UInt8](repeating: 0, count: 180)
        block[36] = layout
        block.replaceSubrange(40..<(40 + name.utf8.count), with: Array(name.utf8))
        block.replaceSubrange(180..<184, with: little(payload.count))
        return block + payload
    }

    func data() -> Data {
        let bitmap = Array("MLEC".utf8) + Self.little(1) + Self.little(4) + Self.little(1)
            + Array("KCBC".utf8) + Self.little(0) + Self.little(0) + Self.little(rows) + Self.little(pixels.count) + pixels
        func tree(_ leaf: Int) -> [UInt8] { Array("tree".utf8) + big32(1) + big32(leaf) }
        func leaf(_ entries: [(value: Int, key: Int)]) -> [UInt8] {
            [0, 1, 0, UInt8(entries.count)] + big32(0) + big32(0) + entries.flatMap { big32($0.value) + big32($0.key) }
        }
        func key(_ part: UInt8) -> [UInt8] { [85, 0, part, 0] }
        let blocks: [[UInt8]] = [
            [], Array("RATC \(xcode)\0".utf8), Self.little(0) + Self.little(0) + Self.little(2) + Self.little(1) + Self.little(2),
            tree(4), leaf([(5, 6), (7, 8), (9, 10)]),
            Self.rendition("App", layout: 0, payload: []), key(245),
            Self.rendition(imageName, layout: 12, payload: bitmap), key(220),
            Self.rendition("Tint", layout: 9, payload: colour), key(181),
            tree(12), leaf([(13, 14)]), [0, 0, 0, 0, 3, 0, 1, 0, 85, 0, 2, 0, facetPart, 0, 17, 0, 7, 0], Array("App".utf8),
            Array("META authoring \(encoder)\0".utf8),
        ]
        return Data(BOMStore.laidOut(blocks: blocks.map { $0[...] },
                                     variables: [("CARHEADER", 1), ("KEYFORMAT", 2), ("RENDITIONS", 3), ("FACETKEYS", 11), ("EXTENDED_METADATA", 15)], capacity: 256))
    }

    func differences(from other: Catalog) throws -> [String] { try AssetCatalog(data()).differences(from: AssetCatalog(other.data())) }
}

@Suite struct AssetCatalogTests {
    @Test func whatActoolMakesUpIsntADifference() throws {
        var other = Catalog()
        other.imageName = "App1024x1024_UIAppearanceAny_FFFFFFFF-1111-4111-8111-BA9876543210-99123-FEDCBA9876543210.png"
        other.pixels = [4, 5, 6, 7]
        other.facetPart = 245
        other.encoder = "[IR-120(sw)]"
        #expect(try Catalog().differences(from: other) == [])
        let read = try AssetCatalog(Catalog().data())
        #expect(read.xcode == "Xcode 27.2 (27B52)")
        #expect(read.images == 1)
    }

    @Test func anythingElseIs() throws {
        var other = Catalog()
        other.colour = [9, 9, 8]
        #expect(try Catalog().differences(from: other) == ["Tint"])
        other = Catalog()
        other.rows = 32
        #expect(try Catalog().differences(from: other) == ["App1024x1024_UIAppearanceAny"])
        other = Catalog()
        other.xcode = "Xcode 27.3 (27C47) via AssetCatalogAgent-AssetRuntime"
        #expect(try Catalog().differences(from: other) == ["CARHEADER"])
    }

    @Test func aDamagedCatalogIsRefused() {
        let data = Catalog().data()
        #expect(throws: IconError.self) { try AssetCatalog(data.prefix(data.count - 7)) }
        #expect(throws: IconError.self) { try AssetCatalog(data + [0]) }
        #expect(throws: IconError.self) { try AssetCatalog(Data("not a catalog".utf8)) }
        var changed = data
        changed[0x1F0] = 1
        #expect(throws: IconError.self) { try AssetCatalog(changed) }
    }

    @Test func aNameCutAt127BytesIsReadWithoutItsRandomPart() {
        let start = String(repeating: "A", count: 80) + "1024x1024_UIAppearanceDark"
        let name = String((start + "_0A1B2C3D-0000-4000-8000-0123456789AB-812").prefix(127))
        #expect(name.utf8.count == 127)
        let bytes: [UInt8] = Array(name.utf8) + [0]
        #expect(AssetCatalog.stableName(bytes[...]) == start)
        #expect(AssetCatalog.stableName(Array("Tint_5".utf8)[...]) == "Tint_5")
    }
}

@Suite struct LooseIconTests {
    func png(_ chunks: [(String, [UInt8])]) -> Data {
        var bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        for (kind, body) in chunks { bytes += big32(body.count) + Array(kind.utf8) + body + [0, 0, 0, 0] }
        return Data(bytes)
    }

    @Test func onlyThePixelsMayDiffer() throws {
        let one = png([("IHDR", [1, 1]), ("IDAT", [1, 2]), ("IDAT", [3]), ("IEND", [])])
        let two = png([("IHDR", [1, 1]), ("IDAT", [9, 9, 9, 9]), ("IEND", [])])
        let wider = png([("IHDR", [2, 1]), ("IDAT", [1, 2]), ("IEND", [])])
        #expect(try LooseIcon.difference("App60x60@2x.png", one, two) == nil)
        #expect(try LooseIcon.difference("App60x60@2x.png", one, wider) == "App60x60@2x.png")
        func family(_ member: Data) -> Data {
            let header: [UInt8] = Array("icns".utf8) + big32(16 + member.count)
            return Data(header) + Data(Array("ic07".utf8)) + Data(big32(8 + member.count)) + member
        }
        #expect(try LooseIcon.difference("App.icns", family(one), family(two)) == nil)
        #expect(try LooseIcon.difference("App.icns", family(one), family(wider)) == "App.icns")
        let cut = Data(family(one).dropLast())
        #expect(throws: IconError.self) { try LooseIcon.difference("App.icns", family(one), cut) }
    }
}

@Suite struct IconDocumentTests {
    /// A document with one rendered image, made for `body`, then removed.
    func withDocument(_ body: (IconDocument) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("icons-tests-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: root) }
        let path = root + "/App.icon"
        try FileManager.default.createDirectory(atPath: path + "/Assets", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: path + "/Flattened", withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: URL(fileURLWithPath: path + "/icon.json"))
        try Data("<svg/>".utf8).write(to: URL(fileURLWithPath: path + "/Assets/mark.svg"))
        try Data([1]).write(to: URL(fileURLWithPath: path + "/Flattened/ios_any.png"))
        let document = try IconDocument(path)
        try Data("""
        {"format": "\(IconDocument.format)", "document": "\(try document.key())", "xcode": "Xcode 27.2 Build version 27B52", "machine": "VirtualMac2,1",
         "images": {"ios/any": {"file": "ios_any.png", "width": 1, "height": 1, "bytes": "rgba"}}}
        """.utf8).write(to: URL(fileURLWithPath: path + "/Flattened/index.json"))
        try body(document)
    }

    /// What `check` says, or nothing.
    func refusal(_ document: IconDocument, xcode: String = "Xcode 27.2 (27B52)") -> String {
        do {
            try document.check(xcode: xcode)
            return ""
        } catch {
            return "\(error)"
        }
    }

    @Test func itsImagesAreOfThisDocumentAndThisXcode() throws {
        try withDocument { document in
            #expect(document.name == "App")
            #expect(refusal(document) == "")
            #expect(refusal(document, xcode: "Xcode 27.3 (27C47)").contains("built with Xcode 27.3 (27C47)"))
            try FileManager.default.removeItem(atPath: document.path + "/Flattened/ios_any.png")
            #expect(refusal(document).contains("lacks ios_any.png"))
        }
        try withDocument { document in
            try Data("<svg />".utf8).write(to: URL(fileURLWithPath: document.path + "/Assets/mark.svg"))
            #expect(refusal(document).contains("changed after its images were rendered"))
        }
        try withDocument { document in
            try FileManager.default.removeItem(atPath: document.path + "/Flattened")
            #expect(refusal(document).contains("has no Flattened/index.json"))
        }
        #expect(throws: IconError.self) { try IconDocument("/nowhere/App.icon") }
    }

    /// The digest rules_applecross' icon_flattened.py makes of the same two files.
    @Test func itsKeyIsAppleCrosss() throws {
        try withDocument { document in
            let key = try document.key()
            #expect(key == "24a046d16778a9052c53c7363c6a55d4f19bf8989bb065a7bffef6ff4f747fec")
        }
    }
}

@Suite struct TargetTests {
    @Test func anAppSaysWhatItsIconIsCompiledFor() throws {
        let phone = try IconPlacer.Target(info: ["DTPlatformName": "iphoneos", "MinimumOSVersion": "18.0", "UIDeviceFamily": [1, 2]])
        #expect(phone.devices == ["iphone", "ipad"] && phone.minimum == "18.0")
        let mac = try IconPlacer.Target(info: ["DTPlatformName": "macosx", "LSMinimumSystemVersion": "15.0"])
        #expect(mac.devices == ["mac"] && mac.platform == "macosx")
        #expect(throws: IconError.self) { try IconPlacer.Target(info: ["DTPlatformName": "watchos", "MinimumOSVersion": "10.0"]) }
        #expect(throws: IconError.self) { try IconPlacer.Target(info: ["DTPlatformName": "iphoneos", "MinimumOSVersion": "18.0"]) }
    }
}

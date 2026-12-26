#if canImport(Compression)
import Compression
import CZlib
import Foundation
import ProofKit
import SignKit

/// A document's `Flattened/` made by this Mac's Xcode: its actool compiles the document for the iPhone and the Mac, and
/// each image it drew is kept as a PNG of exactly the bytes it stored. What rules_applecross' tools/icon_flattened.py
/// does, file for file. On a Mac only, and a real one or its virtual machine: juicebox's GPU is what this is for doing
/// without.
public struct IconRenderer {
    public init() {}

    struct Image {
        var width: Int
        var height: Int
        var rgba: [UInt8]
        /// "rgba", or "bgra-premultiplied" for what a Mac's catalog stores.
        var kind: String
    }

    /// Renders and writes the images; how many.
    public func render(_ document: IconDocument) async throws -> Int {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("icons-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: work) }
        let phone = work + "/ios", mac = work + "/mac"
        try await compile(document, to: phone, platform: "iphonesimulator", minimum: "18.0", devices: ["iphone", "ipad"])
        try await compile(document, to: mac, platform: "macosx", minimum: "26.0", devices: ["mac"])
        var images: [String: Image] = [:]
        for drawn in try Self.drawings(in: phone + "/Assets.car") {
            guard let label = ["UIAppearanceAny": "any", "UIAppearanceDark": "dark", "ISAppearanceTintable": "tintable"][drawn.appearance] else {
                throw IconError("an image of \(drawn.appearance)")
            }
            if images["ios/" + label] == nil { images["ios/" + label] = Image(width: drawn.width, height: drawn.height, rgba: Self.swapped(drawn.bgra), kind: "rgba") }
        }
        for size in ["60x60@2x", "76x76@2x~ipad"] {
            images["ios/" + size] = try Self.image(png: Self.read("\(phone)/\(document.name)\(size).png"))
        }
        for drawn in try Self.drawings(in: mac + "/Assets.car") {
            let size = drawn.prefix.dropFirst(document.name.count).prefix { $0 != "x" }
            images["mac/\(size)@\(drawn.scale)x"] = Image(width: drawn.width, height: drawn.height, rgba: drawn.bgra, kind: "bgra-premultiplied")
        }
        for (kind, image) in try Self.family(Self.read("\(mac)/\(document.name).icns")) { images["mac/icns/" + kind] = image }

        let folder = "\(document.path)/\(IconDocument.folder)"
        try? FileManager.default.removeItem(atPath: folder)
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        var lines: [String] = []
        for (label, image) in images.sorted(by: { $0.key < $1.key }) {
            let file = label.replacingOccurrences(of: "/", with: "_") + ".png"
            try Self.png(image).write(to: URL(fileURLWithPath: "\(folder)/\(file)"))
            lines.append("""
                \(Self.quoted(label)): {
                  "bytes": \(Self.quoted(image.kind)),
                  "file": \(Self.quoted(file)),
                  "height": \(image.height),
                  "width": \(image.width)
                }
            """)
        }
        let index = """
        {
          "document": \(Self.quoted(try document.key())),
          "format": \(Self.quoted(IconDocument.format)),
          "images": {
        \(lines.joined(separator: ",\n"))
          },
          "machine": \(Self.quoted(try await Self.said("sysctl", ["-n", "hw.model"]))),
          "macos": \(Self.quoted(try await Self.said("sw_vers", ["-buildVersion"]))),
          "xcode": \(Self.quoted(try await Self.said("xcodebuild", ["-version"]).split(whereSeparator: \.isWhitespace).joined(separator: " ")))
        }

        """
        try index.write(toFile: folder + "/index.json", atomically: true, encoding: .utf8)
        return images.count
    }

    func compile(_ document: IconDocument, to out: String, platform: String, minimum: String, devices: [String]) async throws {
        try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
        guard let xcrun = Tool.find("xcrun") else { throw IconError("no xcrun: rendering is for a Mac with Xcode") }
        let compiled = try await xcrun.run(["actool", "--compile", out, "--platform", platform, "--minimum-deployment-target", minimum, "--app-icon",
                                            document.name, "--output-partial-info-plist", out + "/partial.plist"]
                                           + devices.flatMap { ["--target-device", $0] } + [document.path])
        guard compiled.ok else { throw IconError("actool couldn't compile \(document.name).icon: \(compiled.output)\(compiled.error)") }
    }

    static func said(_ program: String, _ arguments: [String]) async throws -> String {
        guard let tool = Tool.find(program) else { throw IconError("no \(program)") }
        let ran = try await tool.run(arguments)
        guard ran.ok else { throw IconError("\(program) failed: \(ran.error)") }
        return ran.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func read(_ path: String) throws -> Data {
        guard let data = FileManager.default.contents(atPath: path) else { throw IconError("actool made no \((path as NSString).lastPathComponent)") }
        return data
    }

    static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    // MARK: - What Xcode drew

    struct Drawing {
        var prefix: String
        var appearance: String
        var scale: Int
        var width: Int
        var height: Int
        /// Premultiplied, as the catalog stores it.
        var bgra: [UInt8]
    }

    /// A catalog's flattened images, the small ones cut out of their atlas.
    static func drawings(in catalog: String) throws -> [Drawing] {
        let store = try BOMStore([UInt8](read(catalog)))
        let entries = try store.tree("RENDITIONS").map { (ByteReader(try store.block($0.value)), try store.attributes(key: $0.key)) }
        var atlases: [(key: [Int: Int], width: Int, height: Int, bgra: [UInt8])] = []
        for (block, attributes) in entries where attributes[1] == 9 {
            let width = try block.little32(12), height = try block.little32(16)
            atlases.append((attributes, width, height, try pixels(block, width: width, height: height)))
        }
        var out: [Drawing] = []
        for (block, attributes) in entries where attributes[2] == AssetCatalog.iconImage && block.count >= 184 {
            let width = try block.little32(12), height = try block.little32(16), layout = try block.little16(36)
            let words = String(decoding: try block.slice(40, 128).prefix { $0 != 0 }, as: UTF8.self).split(separator: "_", omittingEmptySubsequences: false)
            guard words.count > 1 else { throw IconError("an image without an appearance") }
            var drawing = Drawing(prefix: String(words[0]), appearance: String(words[1]), scale: attributes[12] ?? 1, width: width, height: height, bgra: [])
            if layout == 12 {
                drawing.bgra = try pixels(block, width: width, height: height)
            } else if layout == 1003 {
                guard let property = try properties(block)[0x3F2] else { throw IconError("\(words[0]): a link without its place") }
                let link = ByteReader(property)
                let x = try link.little32(8), y = try link.little32(12), wide = try link.little32(16), high = try link.little32(20)
                var key: [(Int, Int)] = []
                for i in 0..<((try link.little32(26) - 4) / 4) { key.append((try link.little16(30 + 4 * i), try link.little16(32 + 4 * i))) }
                guard let atlas = atlases.first(where: { atlas in key.allSatisfy { atlas.key[$0.0] == $0.1 } }),
                      x + wide <= atlas.width, y + high <= atlas.height else { throw IconError("\(words[0]): no atlas holds it") }
                for row in 0..<high {
                    let start = ((atlas.height - (y + high) + row) * atlas.width + x) * 4
                    drawing.bgra += atlas.bgra[start..<(start + wide * 4)]
                }
            } else {
                continue
            }
            out.append(drawing)
        }
        return out
    }

    static func properties(_ block: ByteReader) throws -> [Int: ArraySlice<UInt8>] {
        var at = 184, out: [Int: ArraySlice<UInt8>] = [:]
        let end = 184 + (try block.little32(168))
        while at < end {
            let length = try block.little32(at + 4)
            out[try block.little32(at)] = try block.slice(at + 8, length)
            at += 8 + length
        }
        return out
    }

    /// A stored bitmap's BGRA rows: chunks of rows, each LZFSE-compressed, an atlas's rows padded to its stride.
    static func pixels(_ block: ByteReader, width: Int, height: Int) throws -> [UInt8] {
        let stride = try properties(block)[0x3EF].map { try ByteReader($0).little32(0) } ?? width * 4
        let start = 184 + (try block.little32(168))
        let bitmap = ByteReader(try block.slice(start, block.count - start))
        guard try bitmap.slice(0, 4).elementsEqual("MLEC".utf8), stride >= width * 4 else { throw IconError("a bitmap stored another way") }
        var rows: [UInt8] = [], at = 16
        while at < bitmap.count, try bitmap.slice(at, 4).elementsEqual("KCBC".utf8) {
            let count = try bitmap.little32(at + 12), length = try bitmap.little32(at + 16)
            guard count <= height else { throw IconError("a damaged bitmap") }
            let compressed = Array(try bitmap.slice(at + 20, length))
            var chunk = [UInt8](repeating: 0, count: count * stride + 64)
            let written = compression_decode_buffer(&chunk, chunk.count, compressed, compressed.count, nil, COMPRESSION_LZFSE)
            rows += chunk[..<written]
            at += 20 + length
        }
        guard rows.count == stride * height else { throw IconError("a bitmap of \(rows.count) bytes for \(width) by \(height)") }
        return stride == width * 4 ? rows : (0..<height).flatMap { rows[($0 * stride)..<($0 * stride + width * 4)] }
    }

    static func swapped(_ bgra: [UInt8]) -> [UInt8] {
        var out = bgra
        for at in stride(from: 0, to: out.count - 3, by: 4) { out.swapAt(at, at + 2) }
        return out
    }

    static func image(png data: Data) throws -> Image {
        let png = try PNG(data)
        return Image(width: png.width, height: png.height, rgba: png.rows.flatMap { $0 }, kind: "rgba")
    }

    /// An icon family's members: PNGs, and ARGB ones, whose four planes are run-length coded.
    static func family(_ data: Data) throws -> [String: Image] {
        let file = ByteReader([UInt8](data))
        var out: [String: Image] = [:], at = 8
        while at < file.count {
            let kind = String(decoding: try file.slice(at, 4), as: UTF8.self), length = try file.big32(at + 4)
            let body = try file.slice(at + 8, length - 8)
            if body.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
                out[kind] = try image(png: Data(body))
            } else if body.starts(with: Array("ARGB".utf8)), let side = ["ic04": 16, "ic05": 32][kind] {
                var rest = body.dropFirst(4)
                let planes = try (0..<4).map { _ in try unpacked(&rest, side * side) }
                out[kind] = Image(width: side, height: side, rgba: (0..<(side * side)).flatMap { [planes[1][$0], planes[2][$0], planes[3][$0], planes[0][$0]] }, kind: "rgba")
            }
            at += length
        }
        return out
    }

    static func unpacked(_ rest: inout ArraySlice<UInt8>, _ count: Int) throws -> [UInt8] {
        var out: [UInt8] = []
        while out.count < count {
            guard let code = rest.popFirst() else { throw IconError("a damaged .icns") }
            if code < 0x80 {
                out += rest.prefix(Int(code) + 1)
                rest = rest.dropFirst(Int(code) + 1)
            } else {
                guard let value = rest.popFirst() else { throw IconError("a damaged .icns") }
                out += [UInt8](repeating: value, count: Int(code) - 0x80 + 3)
            }
        }
        return Array(out[..<count])
    }

    /// A lossless 8-bit RGBA PNG, its rows unfiltered.
    static func png(_ image: Image) throws -> Data {
        func chunk(_ kind: String, _ body: [UInt8]) -> [UInt8] {
            let named = Array(kind.utf8) + body
            return big32(body.count) + named + big32(Int(crc32(0, named, uInt(named.count))))
        }
        var rows: [UInt8] = []
        for y in 0..<image.height { rows += [0] + image.rgba[(y * image.width * 4)..<((y + 1) * image.width * 4)] }
        var size = compressBound(uLong(rows.count)), packed = [UInt8](repeating: 0, count: Int(size))
        guard compress2(&packed, &size, rows, uLong(rows.count), 9) == Z_OK else { throw IconError("zlib couldn't deflate") }
        return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + chunk("IHDR", big32(image.width) + big32(image.height) + [8, 6, 0, 0, 0])
                    + chunk("IDAT", Array(packed[..<Int(size)])) + chunk("IEND", []))
    }
}
#endif

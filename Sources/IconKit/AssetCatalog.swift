import Crypto
import Foundation

/// A compiled asset catalog with an Icon Composer document's icon in it, as what another compile of the same sources
/// must share with it: everything but the pixels Xcode draws on the GPU (the flattened images, the small ones' atlas)
/// and what actool itself makes up anew on each run (those images' names, the icon facet's part, the order of the
/// appearances). The same rules as rules_applecross' tools/xcode_equivalence.py, by which Apple Cross checks its actool.
public struct AssetCatalog {
    /// The parts of a catalog, each named and with what must be equal of it.
    struct Part: Equatable {
        var name: String
        var digest: String
    }

    static let iconStack = 245, iconImage = 220, packed = 181

    let parts: [Part]
    /// The Xcode that compiled it, as it says: "Xcode 27.2 (27B52)".
    public let xcode: String
    /// How many flattened images it holds.
    public let images: Int

    public init(_ data: Data) throws {
        let store = try BOMStore([UInt8](data))
        guard let header = store.variable("CARHEADER"),
              let xcode = String(decoding: try store.block(header), as: UTF8.self).firstMatch(of: /Xcode [0-9.]+ \([0-9A-Za-z]+\)/) else {
            throw IconError("an asset catalog that doesn't name its Xcode")
        }
        self.xcode = String(xcode.output)
        var signatures: [Int: Part] = [:]
        var images = 0, hasIcon = false
        for entry in try store.tree("RENDITIONS") {
            let attributes = try store.attributes(key: entry.key)
            let block = try store.block(entry.value), reader = ByteReader(block)
            if attributes[2] == Self.iconStack { hasIcon = true }
            guard block.count >= 184 else { continue }
            let layout = try reader.little16(36)
            let name = Self.stableName(try reader.slice(40, 128))
            if attributes[2] == Self.iconImage, layout == 1003 {
                images += 1
                signatures[entry.value] = Part(name: name, digest: Self.digest(try reader.slice(0, 40), Array(name.utf8)[...],
                                                                             try reader.slice(168, block.count - 168)))
            } else if attributes[2] == Self.iconImage && layout == 12 || Self.isIconAtlas(attributes, name) {
                if layout == 12, attributes[2] == Self.iconImage { images += 1 }
                signatures[entry.value] = Part(name: name, digest: try Self.drawn(reader, name: name))
            }
        }
        guard hasIcon else { throw IconError("an asset catalog with no Icon Composer icon in it") }
        self.images = images
        for entry in try store.tree("FACETKEYS") {
            let facet = try store.block(entry.value), reader = ByteReader(facet)
            guard facet.count == 18, try [4, 6, 8, 10].map({ try reader.little16($0) }) == [3, 1, 85, 2],
                  [Self.iconImage, Self.iconStack].contains(try reader.little16(12)) else { continue }
            signatures[entry.value] = Part(name: "the icon's facet", digest: Self.digest(try reader.slice(0, 12), try reader.slice(14, 4)))
        }
        var parts = [Part(name: "the block table", digest: "\(store.capacity)"),
                     Part(name: "the variables", digest: store.variables.map { "\($0.name)=\($0.block)" }.joined(separator: " "))]
        if let header = store.variable("APPEARANCEKEYS") {
            let entries = try store.tree("APPEARANCEKEYS")
            let leaf = try store.firstPage(header), bytes = ByteReader(try store.block(leaf))
            let links = 8 * entries.count
            parts.append(Part(name: "the appearances", digest: try entries.map {
                Self.digest(try store.block($0.key)) + Self.digest(try store.block($0.value))
            }.joined(separator: " ") + Self.digest(try bytes.slice(0, 12), try bytes.slice(12 + links, bytes.count - 12 - links))))
            for entry in entries {
                for number in [entry.key, entry.value] { signatures[number] = Part(name: "an appearance", digest: "") }
            }
            signatures[leaf] = Part(name: "the appearances' page", digest: "")
        }
        let names = Dictionary(store.variables.map { ($0.block, $0.name) }, uniquingKeysWith: { first, _ in first })
        let metadata = store.variable("EXTENDED_METADATA")
        for number in store.blocks.indices.dropFirst() {
            parts.append(signatures[number] ?? Part(name: names[number] ?? Self.named(store.blocks[number], number),
                                                    digest: Self.digest(number == metadata ? Self.anyEncoder(store.blocks[number]) : store.blocks[number])))
        }
        self.parts = parts
    }

    /// What differs between this catalog (Xcode's own) and another of the same sources, beyond what may; empty when
    /// nothing does.
    public func differences(from other: AssetCatalog) -> [String] {
        if parts.count != other.parts.count { return ["\(parts.count) parts against \(other.parts.count)"] }
        return zip(parts, other.parts).filter { $0 != $1 }.map { $0.name == $1.name ? $0.name : "\($0.name) against \($1.name)" }
    }

    /// The small Mac images' atlas: 2x, of every appearance, in translucent colour.
    static func isIconAtlas(_ attributes: [Int: Int], _ name: String) -> Bool {
        attributes[1] == 9 && attributes[2] == packed && attributes[12] == 2 && (attributes[7] ?? 0) == 0 && name == "ZZZZPackedAsset-2.0.0-gamut0"
    }

    /// A drawn image but for its pixels: its header, its name, its properties, and how its bitmap is stored.
    static func drawn(_ rendition: ByteReader, name: String) throws -> String {
        let properties = try rendition.little32(168)
        guard try rendition.little32(180) == rendition.count - 184 - properties else { throw IconError("\(name): a damaged image") }
        let bitmap = ByteReader(try rendition.slice(184 + properties, rendition.count - 184 - properties))
        guard try bitmap.slice(0, 4).elementsEqual("MLEC".utf8) else { throw IconError("\(name): a bitmap stored another way") }
        let version = try bitmap.little32(4), method = try bitmap.little32(8)
        guard method == 4 else { throw IconError("\(name): a bitmap compressed another way") }
        var stored = "\(version) \(method)"
        if version != 0, version != 2 {
            var at = 16
            for _ in 0..<(try bitmap.little32(12)) {
                guard try bitmap.slice(at, 4).elementsEqual("KCBC".utf8) else { throw IconError("\(name): a damaged bitmap") }
                stored += " \(try bitmap.little32(at + 4)),\(try bitmap.little32(at + 8)),\(try bitmap.little32(at + 12))"
                at += 20 + (try bitmap.little32(at + 16))
            }
            guard at == bitmap.count else { throw IconError("\(name): a damaged bitmap") }
        }
        return digest(try rendition.slice(0, 40), Array(name.utf8)[...], try rendition.slice(168, 12),
                      try rendition.slice(184, properties), Array(stored.utf8)[...])
    }

    /// An image's name without what actool makes up on each run: a UUID, its process id and the time, or as much of
    /// them as the 127 bytes kept.
    static func stableName(_ bytes: ArraySlice<UInt8>) -> String {
        let name = String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        if let made = name.firstMatch(of: /_[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}-[0-9]+-[0-9A-F]{16}\.png$/) {
            return String(name[..<made.range.lowerBound])
        }
        if name.utf8.count == 127, let cut = name.wholeMatch(of: /(.*_(?:UIAppearance|NSAppearanceName|ISAppearance)[A-Za-z]+)_[0-9A-F-]*(?:-[0-9]+(?:-[0-9A-F]*)?)?/) {
            return String(cut.output.1)
        }
        return name
    }

    /// The metadata with the machine's image encoder (`[IR-120(hw)]`, or `(sw)` where it has none) read as one: it says
    /// where actool ran, not what it made.
    static func anyEncoder(_ block: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        var bytes = Array(block)
        let software = Array("(sw)]".utf8), hardware = Array("(hw)]".utf8)
        guard bytes.count >= 5 else { return block }
        for at in 0...(bytes.count - 5) where bytes[at..<(at + 5)].elementsEqual(software) { bytes.replaceSubrange(at..<(at + 5), with: hardware) }
        return bytes[...]
    }

    /// A block's name in a message: an image's or a colour's own, where it has one.
    static func named(_ block: ArraySlice<UInt8>, _ number: Int) -> String {
        if block.count >= 184, block.starts(with: Array("ISTC".utf8)), let name = try? ByteReader(block).slice(40, 128) { return stableName(name) }
        return "block \(number)"
    }

    static func digest(_ pieces: ArraySlice<UInt8>...) -> String {
        var hash = SHA256()
        for piece in pieces {
            hash.update(data: big32(piece.count))
            piece.withUnsafeBytes { hash.update(bufferPointer: $0) }
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

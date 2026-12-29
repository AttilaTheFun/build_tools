import Foundation
import ProofKit

/// A disk image's files and their modes, read with no Mac: as `dmg` makes it, an HFS+ volume (Apple's Technical Note
/// TN1150) in a UDIF image, stored or compressed with zlib. Only the chunks holding the volume's catalog are read.
enum DiskImage {
    private static let sector = 512

    private struct Chunk {
        var kind, sector, sectors, offset, length: Int
    }

    static func items(of path: String) throws -> [Permissions.Item] {
        let name = (path as NSString).lastPathComponent
        let file = Bytes(try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe), name)
        // The trailer, the last 512 bytes, a signed image's too: where the property list of its chunks' tables is.
        let trailer = file.count - 512
        guard trailer >= 0, try file.slice(trailer, 4) == Data("koly".utf8) else { throw SignError("\(name) isn't a disk image") }
        let list = try file.slice(file.big64(trailer + 216), file.big64(trailer + 224))
        guard let plist = try? PropertyListSerialization.propertyList(from: Data(list), format: nil) as? [String: Any],
              let tables = (plist["resource-fork"] as? [String: Any])?["blkx"] as? [[String: Any]] else {
            throw SignError("\(name) has no table of its chunks")
        }
        let fork = try file.big64(trailer + 24)
        for table in tables {
            guard let data = table["Data"] as? Data else { continue }
            let chunks = try chunks(of: Bytes(data, name), fork: fork)
            if let items = try volume(name, read: { try read($0, $1, of: chunks, in: file, name) }) { return items }
        }
        throw SignError("\(name) has no HFS+ volume, so its permissions can't be checked")
    }

    /// A partition's table (`mish`).
    private static func chunks(of table: Bytes, fork: Int) throws -> [Chunk] {
        let first = try table.big64(8), base = try fork + table.big64(24), count = try table.big32(200)
        return try (0..<count).map { index in
            let at = 204 + 40 * index
            return Chunk(kind: try table.big32(at), sector: try first + table.big64(at + 8), sectors: try table.big64(at + 16),
                         offset: try base + table.big64(at + 24), length: try table.big64(at + 32))
        }.filter { $0.sectors > 0 && $0.kind != 0xFFFF_FFFF && $0.kind != 0x7FFF_FFFE }
    }

    /// `length` bytes of the partition from `at`.
    private static func read(_ at: Int, _ length: Int, of chunks: [Chunk], in file: Bytes, _ name: String) throws -> Data {
        let base = (chunks.map(\.sector).min() ?? 0) * sector
        let wanted = (base + at)..<(base + at + length)
        var out = Data()
        for chunk in chunks.sorted(by: { $0.sector < $1.sector }) {
            let holds = (chunk.sector * sector)..<((chunk.sector + chunk.sectors) * sector)
            let part = holds.clamped(to: wanted)
            guard !part.isEmpty else { continue }
            guard part.lowerBound == wanted.lowerBound + out.count else { break }
            let bytes: Data
            switch chunk.kind {
            case 0, 2: bytes = Data(count: holds.count)
            case 1: bytes = try file.slice(chunk.offset, chunk.length)
            case 0x8000_0005: bytes = try inflated(Data(file.slice(chunk.offset, chunk.length)), size: holds.count)
            default: throw SignError("\(name) is compressed in a way that isn't read here, so its permissions can't be checked (use UDZO)")
            }
            out += try Bytes(bytes, name).slice(part.lowerBound - holds.lowerBound, part.count)
        }
        guard out.count == length else { throw SignError("\(name) is cut short") }
        return out
    }

    /// An HFS+ volume's folders and files, by their paths from its top (itself first, as its name); nil where it isn't one.
    private static func volume(_ name: String, read: (Int, Int) throws -> Data) throws -> [Permissions.Item]? {
        guard let start = try? read(1024, 512) else { return nil }
        let header = Bytes(start, name)
        guard [0x482B, 0x4858].contains(try header.big16(0)) else { return nil }
        // The catalog's fork: its size, then its extents.
        let block = try header.big32(40), size = try header.big64(272)
        var stored = Data()
        for extent in 0..<8 where stored.count < size {
            stored += try read(header.big32(288 + 8 * extent) * block, header.big32(292 + 8 * extent) * block)
        }
        guard stored.count >= size else { throw SignError("\(name)'s catalog is in more pieces than are read here") }
        let catalog = Bytes(stored, name)
        // Its leaves, each naming the next: a folder's and a file's records (kinds 1 and 2) by their parent and name.
        let node = try catalog.big16(32)
        var leaf = try catalog.big32(24), seen: Set<Int> = []
        var found: [(id: Int, parent: Int, name: String, mode: Int)] = []
        while leaf != 0, seen.insert(leaf).inserted {
            let base = leaf * node
            for record in 0..<(try catalog.big16(base + 10)) {
                let at = try base + catalog.big16(base + node - 2 * (record + 1))
                let data = try at + 2 + catalog.big16(at)
                guard [1, 2].contains(try catalog.big16(data)) else { continue }
                let units = try (0..<catalog.big16(at + 6)).map { UInt16(try catalog.big16(at + 8 + 2 * $0)) }
                found.append((try catalog.big32(data + 8), try catalog.big32(at + 2), String(decoding: units, as: UTF16.self),
                              try catalog.big16(data + 42)))
            }
            leaf = try catalog.big32(base)
        }
        let byID = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return found.map { item in
            var path = item.name, parent = item.parent, depth = 0
            while parent != 2, let above = byID[parent], depth < 256 {
                path = "\(above.name)/\(path)"
                parent = above.parent
                depth += 1
            }
            return Permissions.Item(path: path, mode: UInt32(item.mode))
        }
    }
}

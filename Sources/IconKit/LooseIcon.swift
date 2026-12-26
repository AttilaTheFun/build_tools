import Foundation

/// The icon files beside a catalog (an iPhone app's PNGs, a Mac app's `.icns`), as what another compile of the same
/// icon must share: everything but the pixels.
enum LooseIcon {
    /// What differs between Xcode's file and another of the same icon beyond the pixels; nil when nothing does.
    static func difference(_ name: String, _ xcode: Data, _ other: Data) throws -> String? {
        let theirs = [UInt8](xcode), ours = [UInt8](other)
        let same: Bool
        switch (name as NSString).pathExtension {
        case "icns": same = try family(theirs) == family(ours)
        case "png": same = try png(theirs) == png(ours)
        default: same = theirs == ours
        }
        return same ? nil : name
    }

    /// A PNG's chunks in order, its image data as one, however many carry it, and nothing of where in the file a crushed
    /// PNG's segments start (iDOT), which the pixels decide.
    static func png(_ data: [UInt8]) throws -> [String] {
        guard data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) else { throw IconError("not a PNG") }
        let file = ByteReader(data)
        var out: [String] = [], at = 8
        while at < data.count {
            let length = try file.big32(at), kind = String(decoding: try file.slice(at + 4, 4), as: UTF8.self)
            let body = ByteReader(try file.slice(at + 8, length))
            _ = try file.slice(at + 8 + length, 4)
            at += 12 + length
            if kind == "IDAT" {
                if out.last != "IDAT" { out.append("IDAT") }
            } else if kind == "iDOT", length % 4 == 0 {
                out.append("iDOT " + (try (0..<(length / 4)).map { $0 >= 6 && $0 % 3 == 0 ? "-" : "\(try body.big32(4 * $0))" }).joined(separator: ","))
            } else {
                out.append("\(kind) \(AssetCatalog.digest(body.bytes))")
            }
        }
        return out
    }

    /// An icon family's members in order, each a PNG or an ARGB bitmap.
    static func family(_ data: [UInt8]) throws -> [String] {
        let file = ByteReader(data)
        guard data.starts(with: Array("icns".utf8)), try file.big32(4) == data.count else { throw IconError("not an .icns") }
        var out: [String] = [], at = 8
        while at < data.count {
            let kind = String(decoding: try file.slice(at, 4), as: UTF8.self), length = try file.big32(at + 4)
            guard length >= 8 else { throw IconError("a damaged .icns") }
            let body = try file.slice(at + 8, length - 8)
            if body.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
                out.append("\(kind) " + (try png(Array(body))).joined(separator: " "))
            } else if body.starts(with: Array("ARGB".utf8)) {
                out.append("\(kind) ARGB")
            } else {
                out.append("\(kind) \(AssetCatalog.digest(body))")
            }
            at += length
        }
        return out
    }
}

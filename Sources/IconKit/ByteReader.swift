/// Integers read from bytes, refused (not a crash) past their end: a catalog is a file like any other.
struct ByteReader {
    let bytes: ArraySlice<UInt8>

    init(_ bytes: ArraySlice<UInt8>) { self.bytes = bytes }
    init(_ bytes: [UInt8]) { self.bytes = bytes[...] }

    var count: Int { bytes.count }

    func slice(_ at: Int, _ length: Int) throws -> ArraySlice<UInt8> {
        guard at >= 0, length >= 0, at <= bytes.count, length <= bytes.count - at else { throw IconError("a file cut short") }
        return bytes[(bytes.startIndex + at)..<(bytes.startIndex + at + length)]
    }

    func big16(_ at: Int) throws -> Int { try slice(at, 2).reduce(0) { $0 << 8 | Int($1) } }
    func big32(_ at: Int) throws -> Int { try slice(at, 4).reduce(0) { $0 << 8 | Int($1) } }
    func little16(_ at: Int) throws -> Int { try slice(at, 2).reversed().reduce(0) { $0 << 8 | Int($1) } }
    func little32(_ at: Int) throws -> Int { try slice(at, 4).reversed().reduce(0) { $0 << 8 | Int($1) } }
}

func big32(_ value: Int) -> [UInt8] {
    [UInt8(value >> 24 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]
}

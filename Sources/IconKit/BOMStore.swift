/// A compiled asset catalog's container (`Assets.car`), read whole: numbered blocks, and variables naming some of them.
/// Read only when it's laid out exactly as actool lays its stores out (rules_applecross' docs/clean-room/actool.md), so
/// no byte of the file goes unread and unsaid.
struct BOMStore {
    /// Each block's bytes by its number; number 0 is no block.
    let blocks: [ArraySlice<UInt8>]
    let variables: [(name: String, block: Int)]
    let capacity: Int

    init(_ data: [UInt8]) throws {
        let file = ByteReader(data)
        guard data.starts(with: Array("BOMStore".utf8)) else { throw IconError("not an asset catalog") }
        let used = try file.big32(12), indexAt = try file.big32(16), variablesAt = try file.big32(24)
        let capacity = try file.big32(indexAt)
        guard used < capacity else { throw IconError("an asset catalog with a damaged block table") }
        var blocks: [ArraySlice<UInt8>] = [[]]
        for i in 0..<used {
            let entry = indexAt + 12 + 8 * i
            blocks.append(try file.slice(try file.big32(entry), try file.big32(entry + 4)))
        }
        var variables: [(name: String, block: Int)] = [], at = variablesAt + 4
        for _ in 0..<(try file.big32(variablesAt)) {
            let length = Int(try file.slice(at + 4, 1).first!)
            variables.append((String(decoding: try file.slice(at + 5, length), as: UTF8.self), try file.big32(at)))
            at += 5 + length
        }
        self.blocks = blocks
        self.variables = variables
        self.capacity = capacity
        guard Self.laidOut(blocks: blocks, variables: variables, capacity: capacity) == data else {
            throw IconError("an asset catalog not laid out as actool lays one out")
        }
    }

    func block(_ number: Int) throws -> ArraySlice<UInt8> {
        guard blocks.indices.contains(number) else { throw IconError("an asset catalog naming a block it doesn't have") }
        return blocks[number]
    }

    func variable(_ name: String) -> Int? { variables.first { $0.name == name }?.block }

    /// The file holding these: the blocks from 0x200, each 16-byte aligned, then the variables, then the block table with
    /// room for `capacity` entries and an empty free list.
    static func laidOut(blocks: [ArraySlice<UInt8>], variables: [(name: String, block: Int)], capacity: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 0x200)
        func align(_ out: inout [UInt8]) { while out.count % 16 != 0 { out.append(0) } }
        var addresses = [(0, 0)]
        for block in blocks.dropFirst() {
            align(&out)
            addresses.append((out.count, block.count))
            out += block
        }
        align(&out)
        let variablesAt = out.count
        out += big32(variables.count)
        for variable in variables { out += big32(variable.block) + [UInt8(truncatingIfNeeded: variable.name.utf8.count)] + Array(variable.name.utf8) }
        let variablesLength = out.count - variablesAt
        align(&out)
        let indexAt = out.count
        out += big32(capacity)
        for i in 0..<capacity {
            let (at, length) = i < addresses.count ? addresses[i] : (0, 0)
            out += big32(at) + big32(length)
        }
        out += [UInt8](repeating: 0, count: 20)
        let header = Array("BOMStore".utf8) + [1, blocks.count - 1, indexAt, out.count - indexAt, variablesAt, variablesLength].flatMap(big32)
        out.replaceSubrange(0..<32, with: header)
        return out
    }

    struct TreeEntry {
        var value: Int
        var key: Int
    }

    /// A tree's entries in key order, from its leftmost leaf along the leaves' forward links.
    func tree(_ name: String) throws -> [TreeEntry] {
        guard let header = variable(name) else { throw IconError("an asset catalog without \(name)") }
        var page = try firstPage(header)
        var seen: Set<Int> = []
        while try ByteReader(block(page)).big16(0) == 0 {
            guard seen.insert(page).inserted else { throw IconError("\(name)'s pages go round") }
            page = try ByteReader(block(page)).big32(12)
        }
        var entries: [TreeEntry] = []
        while page != 0 {
            guard seen.insert(page).inserted else { throw IconError("\(name)'s pages go round") }
            let leaf = ByteReader(try block(page))
            for k in 0..<(try leaf.big16(2)) {
                entries.append(TreeEntry(value: try leaf.big32(12 + 8 * k), key: try leaf.big32(16 + 8 * k)))
            }
            page = try leaf.big32(4)
        }
        return entries
    }

    func firstPage(_ header: Int) throws -> Int {
        let bytes = try block(header)
        guard bytes.starts(with: Array("tree".utf8)) else { throw IconError("an asset catalog's tree isn't one") }
        return try ByteReader(bytes).big32(8)
    }

    /// A rendition key's attributes, by the numbers KEYFORMAT gives their places.
    func attributes(key: Int) throws -> [Int: Int] {
        guard let format = variable("KEYFORMAT") else { throw IconError("an asset catalog without KEYFORMAT") }
        let places = ByteReader(try block(format)), values = ByteReader(try block(key))
        var out: [Int: Int] = [:]
        for i in 0..<(try places.little32(8)) { out[try places.little32(12 + 4 * i)] = try values.little16(2 * i) }
        return out
    }
}

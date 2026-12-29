import Foundation

/// Who may read an app. A release job may run with umask 077 (for its keys), and what unzip, rcodesign and this tool
/// then write is its owner's alone: an app put in /Applications as it came couldn't be opened by the Mac's other users
/// (Shaker, 2026-12-29: 188 folders at 0700). So an app's modes are set here, whatever the umask, and read again in what's
/// released. A signature seals none of them.
enum Permissions {
    /// One item of an app, a zip or a disk image: its path there and its mode, the file type with it.
    struct Item: Equatable {
        var path: String
        var mode: UInt32

        var isLink: Bool { mode & 0o170000 == 0o120000 }
        var isFolder: Bool { mode & 0o170000 == 0o040000 }

        /// Whether its group and everyone can read it; a folder, and a file its owner can run, run (or enter) it too.
        var isOpenToAll: Bool {
            if isLink { return true }
            let wanted: UInt32 = isFolder || mode & 0o100 != 0 ? 0o055 : 0o044
            return mode & wanted == wanted
        }
    }

    /// `path` and everything in it: folders, and files anyone could run, 0755; other files 0644. Links are left as they
    /// are, and what they point at isn't followed.
    static func normalize(_ path: String) throws {
        let mode = try mode(of: path)
        let item = Item(path: path, mode: mode)
        if item.isLink { return }
        let wanted: UInt32 = item.isFolder || mode & 0o111 != 0 ? 0o755 : 0o644
        if mode & 0o7777 != wanted {
            try FileManager.default.setAttributes([.posixPermissions: Int(wanted)], ofItemAtPath: path)
        }
        guard item.isFolder else { return }
        for name in try FileManager.default.contentsOfDirectory(atPath: path) {
            try normalize((path as NSString).appendingPathComponent(name))
        }
    }

    /// `path` and everything in it, as `name` and the paths under it.
    static func items(of path: String, as name: String? = nil) throws -> [Item] {
        let item = Item(path: name ?? (path as NSString).lastPathComponent, mode: try mode(of: path))
        guard item.isFolder else { return [item] }
        return try [item] + FileManager.default.contentsOfDirectory(atPath: path).sorted().flatMap {
            try items(of: (path as NSString).appendingPathComponent($0), as: "\(item.path)/\($0)")
        }
    }

    /// Refused, naming the first few, where something isn't open to all.
    static func check(_ items: [Item], in name: String) throws {
        guard !items.isEmpty else { throw SignError("\(name) has nothing in it whose permissions could be checked") }
        let closed = items.filter { !$0.isOpenToAll }
        guard !closed.isEmpty else { return }
        let shown = closed.prefix(5).map { "  \(String($0.mode & 0o7777, radix: 8)) \($0.path)" }.joined(separator: "\n")
        throw SignError("\(name): \(closed.count) of its \(items.count) items can't be opened by a Mac's other users:\n\(shown)"
            + (closed.count > 5 ? "\n  …" : ""))
    }

    private static func mode(of path: String) throws -> UInt32 {
        var info = stat()
        guard lstat(path, &info) == 0 else { throw SignError("\((path as NSString).lastPathComponent)'s permissions can't be read") }
        return UInt32(info.st_mode)
    }

    // MARK: A zip

    /// A zip's entries with their modes, from its directory (`zip`'s, made on a Unix: the mode is the high half of an
    /// entry's external attributes).
    static func items(ofZip path: String) throws -> [Item] {
        let name = (path as NSString).lastPathComponent
        let bytes = Bytes(try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe), name)
        guard bytes.count >= 22 else { throw SignError("\(name) isn't a zip") }
        guard let end = try stride(from: bytes.count - 22, through: max(0, bytes.count - 22 - 65_535), by: -1)
            .first(where: { try bytes.little32($0) == 0x0605_4B50 }) else { throw SignError("\(name) isn't a zip (no end of its directory)") }
        let count = try bytes.little16(end + 10)
        var at = try bytes.little32(end + 16)
        guard count != 0xFFFF, at != 0xFFFF_FFFF else { throw SignError("\(name) is a zip64, whose permissions aren't checked here") }
        var items: [Item] = []
        for _ in 0..<count {
            guard try bytes.little32(at) == 0x0201_4B50 else { throw SignError("\(name)'s directory is damaged") }
            let length = try bytes.little16(at + 28)
            items.append(Item(path: String(decoding: try bytes.slice(at + 46, length), as: UTF8.self),
                              mode: UInt32(try bytes.little32(at + 38) >> 16)))
            at += try 46 + length + bytes.little16(at + 30) + bytes.little16(at + 32)
        }
        return items
    }
}

/// Bytes read at an offset, refused past their end.
struct Bytes {
    private let data: Data
    private let name: String

    init(_ data: Data, _ name: String) {
        self.data = data
        self.name = name
    }

    var count: Int { data.count }

    func slice(_ at: Int, _ length: Int) throws -> Data {
        guard at >= 0, length >= 0, at <= data.count, length <= data.count - at else { throw SignError("\(name) is cut short") }
        return data[(data.startIndex + at)..<(data.startIndex + at + length)]
    }

    private func big(_ at: Int, _ length: Int) throws -> UInt64 { try slice(at, length).reduce(0) { $0 << 8 | UInt64($1) } }
    private func little(_ at: Int, _ length: Int) throws -> Int { try slice(at, length).reversed().reduce(0) { $0 << 8 | Int($1) } }

    func little16(_ at: Int) throws -> Int { try little(at, 2) }
    func little32(_ at: Int) throws -> Int { try little(at, 4) }
    func big16(_ at: Int) throws -> Int { Int(try big(at, 2)) }
    func big32(_ at: Int) throws -> Int { Int(try big(at, 4)) }
    func big64(_ at: Int) throws -> Int {
        guard let value = Int(exactly: try big(at, 8)) else { throw SignError("\(name) is damaged") }
        return value
    }
}

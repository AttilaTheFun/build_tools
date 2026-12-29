import Foundation

/// One file, folder or link of an image, as far as another image must have the same.
public struct LayerFile: Equatable, Sendable {
    public enum Kind: String, Sendable { case file = "f", folder = "d", link = "l", other = "o" }

    public var path: String
    public var kind: Kind
    /// Permission bits, with set-user-ID, set-group-ID and sticky.
    public var mode: UInt32
    public var owner: UInt32
    public var group: UInt32
    /// A file's SHA-256 (hexadecimal), a link's target; empty for the rest.
    public var content: String

    public init(path: String, kind: Kind, mode: UInt32, owner: UInt32 = 0, group: UInt32 = 0, content: String = "") {
        self.path = path
        self.kind = kind
        self.mode = mode
        self.owner = owner
        self.group = group
        self.content = content
    }

    /// How `other` differs from this one, in words; empty when it doesn't. (A link's mode means nothing.)
    func differences(to other: LayerFile) -> [String] {
        if kind != other.kind { return ["is another kind of file"] }
        var found: [String] = []
        if content != other.content { found.append(kind == .link ? "leads to \(other.content), not \(content)" : "has other contents") }
        if kind != .link && mode != other.mode { found.append("has mode \(String(other.mode, radix: 8)), not \(String(mode, radix: 8))") }
        if owner != other.owner || group != other.group { found.append("belongs to \(other.owner):\(other.group), not \(owner):\(group)") }
        return found
    }
}

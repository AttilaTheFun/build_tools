import Foundation

/// The differences from the shared layer an image is allowed, each with its reason: a text file beside the image's
/// recipe, where a review sees every new one.
///
///     # a comment
///     /etc/ld.so.cache            made anew by every install
///     /usr/lib/python3/**         byte code, written by whatever ran first
///     package:buildah             Visor's agent image is built with it
///
/// `*` stands for anything within a name, `**` for anything at all; `package:` for the files a Debian package brought,
/// which may be added but never changed.
public struct LayerExceptions: Sendable {
    public struct Entry: Sendable, Equatable {
        public var pattern: String
        public var reason: String
    }

    public var entries: [Entry]

    public init(entries: [Entry] = []) { self.entries = entries }

    public init(text: String) throws {
        entries = []
        for (number, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(maxSplits: 1) { $0 == " " || $0 == "\t" }
            guard parts.count == 2 else { throw ImageLayerError("exceptions, line \(number + 1): \(line) has no reason") }
            guard parts[0].hasPrefix("/") || parts[0].hasPrefix("package:") else {
                throw ImageLayerError("exceptions, line \(number + 1): \(parts[0]) is neither a path nor a package")
            }
            entries.append(Entry(pattern: String(parts[0]), reason: parts[1].trimmingCharacters(in: .whitespaces)))
        }
    }

    /// Whether `path` is one `pattern` stands for.
    static func matches(_ pattern: Substring.UTF8View, _ path: Substring.UTF8View) -> Bool {
        var pattern = pattern, path = path
        while let next = pattern.first {
            if next == UInt8(ascii: "*") {
                pattern = pattern.dropFirst()
                let anything = pattern.first == UInt8(ascii: "*")
                if anything { pattern = pattern.dropFirst() }
                if anything && pattern.isEmpty { return true }
                while true {
                    if matches(pattern, path) { return true }
                    guard let passed = path.popFirst(), anything || passed != UInt8(ascii: "/") else { return false }
                }
            }
            guard path.popFirst() == next else { return false }
            pattern = pattern.dropFirst()
        }
        return path.isEmpty
    }
}

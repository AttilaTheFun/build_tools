import Foundation

/// What a layer holds: the folders looked at, each file in them, the Debian packages with their versions, and which
/// compiler PATH finds. A text file in the image, one line each with tabs between its fields, so that `grep` reads it too.
public struct LayerRecord: Equatable, Sendable {
    public var name: String
    public var folders: [String]
    /// "libc6:arm64" to "2.43-2ubuntu2.8"
    public var packages: [String: String]
    /// "clang" to "/opt/swift/usr/bin/clang": which program of a name the image's PATH finds first
    public var programs: [String: String]
    public var files: [LayerFile]

    static let format = "image-layer 1"

    public init(name: String, folders: [String], packages: [String: String], programs: [String: String] = [:], files: [LayerFile]) {
        self.name = name
        self.folders = folders
        self.packages = packages
        self.programs = programs
        self.files = files
    }

    public func text() -> String {
        var lines = [Self.format, "name\t\(Self.escaped(name))"]
        lines += folders.map { "folder\t\(Self.escaped($0))" }
        lines += packages.sorted { $0.key < $1.key }.map { "package\t\($0.key)\t\($0.value)" }
        lines += programs.sorted { $0.key < $1.key }.map { "program\t\(Self.escaped($0.key))\t\(Self.escaped($0.value))" }
        lines += files.map {
            "\($0.kind.rawValue)\t\(String($0.mode, radix: 8))\t\($0.owner):\($0.group)\t\(Self.escaped($0.path))\t\(Self.escaped($0.content))"
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public init(text: String) throws {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: true)[...]
        guard let first = lines.popFirst(), first == Self.format else {
            throw ImageLayerError("not a layer's record (its first line isn't “\(Self.format)”)")
        }
        self.init(name: "", folders: [], packages: [:], files: [])
        for line in lines {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            switch (fields[0], fields.count) {
            case ("name", 2): name = Self.unescaped(fields[1])
            case ("folder", 2): folders.append(Self.unescaped(fields[1]))
            case ("package", 3): packages[String(fields[1])] = String(fields[2])
            case ("program", 3): programs[Self.unescaped(fields[1])] = Self.unescaped(fields[2])
            default:
                let ids = fields.count == 5 ? fields[2].split(separator: ":").compactMap { UInt32($0) } : []
                guard ids.count == 2, let kind = LayerFile.Kind(rawValue: String(fields[0])), let mode = UInt32(fields[1], radix: 8) else {
                    throw ImageLayerError("a line of the layer's record can't be read: \(line)")
                }
                files.append(LayerFile(path: Self.unescaped(fields[3]), kind: kind, mode: mode, owner: ids[0], group: ids[1],
                                       content: Self.unescaped(fields[4])))
            }
        }
        // A record cut short must not pass for a small layer.
        guard !folders.isEmpty, !files.isEmpty else { throw ImageLayerError("the layer's record names no folder or no file") }
    }

    static func escaped(_ text: String) -> String {
        guard text.utf8.contains(where: { $0 == 0x5C || $0 == 0x09 || $0 == 0x0A }) else { return text }
        return text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\t", with: "\\t")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    static func unescaped(_ text: Substring) -> String {
        guard text.utf8.contains(0x5C) else { return String(text) }
        var result = "", escape = false
        for character in text {
            if escape {
                result.append(character == "t" ? "\t" : character == "n" ? "\n" : character)
                escape = false
            } else if character == "\\" {
                escape = true
            } else {
                result.append(character)
            }
        }
        return result
    }
}

import Foundation

/// Which program of a name an image's PATH finds first: a folder put in front of the others with a `clang` of its own
/// changes every build, though no file of the layer changed.
public struct ProgramSearch: Sendable {
    /// What a build looks up by name.
    public static let names = ["ar", "c++", "cc", "clang", "clang++", "g++", "gcc", "ld", "ld.lld", "pkg-config", "python3", "swift", "swiftc"]

    let root: String
    let path: String

    /// `path`: the PATH the image's builds have. `root`: the image's root folder.
    public init(path: String, root: String = "/") {
        self.path = path
        self.root = root
    }

    /// The names it finds, each with the first program's path in the image. (A link in /usr/bin counts as itself: where it
    /// leads is the files' check.)
    public func found(_ names: [String] = Self.names) -> [String: String] {
        var programs: [String: String] = [:]
        for name in names {
            programs[name] = path.split(separator: ":").lazy.map { "\($0)/\(name)" }.first { candidate in
                var folder: ObjCBool = false
                // (an absolute link of an image looked at from outside leads into the wrong root: its presence will do)
                let real = LayerScanner.joined(root, candidate)
                if let _ = try? FileManager.default.destinationOfSymbolicLink(atPath: real), root != "/" { return true }
                return FileManager.default.fileExists(atPath: real, isDirectory: &folder) && !folder.boolValue
                    && FileManager.default.isExecutableFile(atPath: real)
            }
        }
        return programs
    }
}

import Crypto
import Foundation

/// An Icon Composer document (`Visor.icon`) with Xcode's own flattened images beside its sources, in `Flattened/`: a
/// PNG for each and `index.json`, in rules_applecross' format (its tools/icon_flattened.py), whose actool puts them
/// into a catalog. The images are Xcode's drawings of the document, nothing else of Xcode's.
public struct IconDocument {
    public static let folder = "Flattened"
    public static let format = "rules_applecross flattened Icon Composer images 1"

    /// The document's folder.
    public let path: String
    /// The icon's name: the document's, without `.icon`.
    public var name: String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }

    public init(_ path: String) throws {
        let absolute = URL(fileURLWithPath: path).standardizedFileURL.path
        guard absolute.hasSuffix(".icon"), FileManager.default.fileExists(atPath: absolute + "/icon.json") else {
            throw IconError("\(path) isn't an Icon Composer document (a .icon folder with an icon.json)")
        }
        self.path = absolute
    }

    /// SHA-256 of the document's files but `Flattened/`, in the byte order of their paths: each as its path, a NUL, its
    /// length (8 bytes, little-endian) and its bytes.
    public func key() throws -> String {
        guard let walk = FileManager.default.enumerator(atPath: path) else { throw IconError("\(path) can't be read") }
        var files: [String] = []
        for case let file as String in walk where file != Self.folder && !file.hasPrefix(Self.folder + "/") {
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: path + "/" + file, isDirectory: &isFolder), !isFolder.boolValue { files.append(file) }
        }
        var hash = SHA256()
        for file in files.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) {
            guard let data = FileManager.default.contents(atPath: path + "/" + file) else { throw IconError("\(path)/\(file) can't be read") }
            hash.update(data: Data(file.utf8) + [0])
            withUnsafeBytes(of: UInt64(data.count).littleEndian) { hash.update(bufferPointer: $0) }
            hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    struct Index: Decodable {
        struct Image: Decodable {
            var file: String
            var width: Int
            var height: Int
            var bytes: String
        }
        var format: String
        var document: String
        var xcode: String
        var images: [String: Image]
    }

    /// Refused unless the images are this document's as it is now, drawn by `xcode` ("Xcode 27.2 (27B52)", as a catalog
    /// names it), and all here.
    public func check(xcode: String) throws {
        let again = "render them again (`icons render`, README.md)"
        guard let data = FileManager.default.contents(atPath: "\(path)/\(Self.folder)/index.json") else {
            throw IconError("\(name).icon has no \(Self.folder)/index.json: \(again)")
        }
        let index: Index
        do {
            index = try JSONDecoder().decode(Index.self, from: data)
        } catch {
            throw IconError("\(name).icon's \(Self.folder)/index.json can't be read: \(again)")
        }
        guard index.format == Self.format else { throw IconError("\(name).icon's images are in another format, \(index.format): \(again)") }
        guard index.document == (try key()) else { throw IconError("\(name).icon changed after its images were rendered: \(again)") }
        guard Self.catalogsName(index.xcode) == xcode else {
            throw IconError("\(name).icon's images are \(index.xcode)'s, and this app was built with \(xcode): \(again)")
        }
        let missing = index.images.values.map(\.file).filter { !FileManager.default.fileExists(atPath: "\(path)/\(Self.folder)/\($0)") }.sorted()
        guard missing.isEmpty, !index.images.isEmpty else {
            throw IconError("\(name).icon's \(Self.folder) lacks \(missing.isEmpty ? "every image" : missing.joined(separator: ", ")): \(again)")
        }
    }

    /// `xcodebuild -version`'s words on one line ("Xcode 27.2 Build version 27B52") as a catalog says them.
    static func catalogsName(_ version: String) -> String {
        guard let words = version.wholeMatch(of: /Xcode ([0-9.]+) Build version ([0-9A-Za-z]+)/) else { return version }
        return "Xcode \(words.output.1) (\(words.output.2))"
    }
}

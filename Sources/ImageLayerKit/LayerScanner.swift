import Crypto
import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Reads an image's folders: every file with its mode, owner and SHA-256.
public struct LayerScanner: Sendable {
    let root: String

    public init(root: String = "/") { self.root = root }

    /// Every file under `folders` (a folder itself too), in the order of their names. `leavingOut`: paths of the image
    /// that aren't its own, such as the record while it is written. A folder that isn't there has no files.
    public func files(in folders: [String], leavingOut: Set<String> = []) async throws -> [LayerFile] {
        var found: [LayerFile] = []
        for folder in folders { try list(folder, leavingOut: leavingOut, into: &found) }
        found.sort { $0.path < $1.path }

        // The contents, read by as many tasks as there are processors, each every n-th file.
        let tasks = max(1, min(ProcessInfo.processInfo.activeProcessorCount, 8)), files = found
        let contents = try await withThrowingTaskGroup(of: [(Int, String)].self) { group in
            for first in 0..<tasks {
                group.addTask {
                    try stride(from: first, to: files.count, by: tasks).filter { files[$0].kind == .file }
                        .map { ($0, try Self.sha256(Self.joined(root, files[$0].path))) }
                }
            }
            return try await group.reduce(into: []) { $0 += $1 }
        }
        for (index, content) in contents { found[index].content = content }
        return found
    }

    private func list(_ path: String, leavingOut: Set<String>, into found: inout [LayerFile]) throws {
        guard !leavingOut.contains(path) else { return }
        let real = Self.joined(root, path)
        var info = stat()
        guard lstat(real, &info) == 0 else {
            if errno == ENOENT { return }
            throw ImageLayerError("\(path): \(String(cString: strerror(errno)))")
        }
        var file = LayerFile(path: path, kind: .other, mode: UInt32(info.st_mode) & 0o7777, owner: info.st_uid, group: info.st_gid)
        switch info.st_mode & S_IFMT {
        case S_IFREG: file.kind = .file
        case S_IFLNK:
            file.kind = .link
            file.content = try FileManager.default.destinationOfSymbolicLink(atPath: real)
        case S_IFDIR: file.kind = .folder
        default: break
        }
        found.append(file)
        guard file.kind == .folder else { return }
        guard let stream = opendir(real) else { throw ImageLayerError("\(path): \(String(cString: strerror(errno)))") }
        defer { closedir(stream) }
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw ImageLayerError("\(path): \(String(cString: strerror(errno)))") }
                return
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: $0.pointee)) { String(validatingCString: $0) }
            }
            guard let name else { throw ImageLayerError("\(path) has a file whose name isn't UTF-8") }
            if name != "." && name != ".." { try list(path + "/" + name, leavingOut: leavingOut, into: &found) }
        }
    }

    static func joined(_ root: String, _ path: String) -> String { root == "/" ? path : root + path }

    static func sha256(_ path: String) throws -> String {
        guard let file = FileHandle(forReadingAtPath: path) else { throw ImageLayerError("\(path) can't be read") }
        defer { try? file.close() }
        var hash = SHA256()
        while let part = try file.read(upToCount: 1 << 20), !part.isEmpty { hash.update(data: part) }
        return hash.finalize().map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
    }
}

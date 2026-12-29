import Foundation

/// An image compared with the shared layer it stands on: whatever builds in one image must find the same compilers,
/// headers and libraries in the other.
public struct LayerCheck: Sendable {
    /// Where compilers, linkers, pkg-config and the shell look by themselves: a file added here can change a build.
    /// Elsewhere (/opt, an application's own folder) an addition is seen only by who names it.
    public static let searched = [
        "/usr/include", "/usr/lib", "/usr/lib32", "/usr/lib64", "/usr/libexec", "/usr/bin", "/usr/sbin", "/usr/local/include",
        "/usr/local/lib", "/usr/local/bin", "/usr/local/sbin", "/usr/share/pkgconfig", "/usr/local/share/pkgconfig",
        "/usr/share/aclocal", "/usr/share/cmake", "/usr/share/swift",
    ]

    /// What fails the check, a line each.
    public var failures: [String] = []
    /// What is worth knowing, and fails nothing.
    public var notes: [String] = []

    public init(layer: LayerRecord, files: [LayerFile], packages: [String: String], programs: [String: String] = [:],
                exceptions: LayerExceptions, packageFiles: (String) throws -> Set<String>) throws {
        let before = Dictionary(layer.files.map { ($0.path, $0) }) { $1 }
        let now = Dictionary(files.map { ($0.path, $0) }) { $1 }
        let patterns = exceptions.entries.enumerated().filter { $1.pattern.hasPrefix("/") }
        let brought = try exceptions.entries.enumerated().filter { !$1.pattern.hasPrefix("/") }
            .map { ($0, try packageFiles(String($1.pattern.dropFirst("package:".count)))) }
        var used = Set<Int>()
        func excused(_ path: String, added: Bool) -> Bool {
            let byPath = patterns.first { LayerExceptions.matches($1.pattern[...].utf8, path[...].utf8) }?.offset
            guard let entry = byPath ?? (added ? brought.first { $1.contains(path) }?.0 : nil) else { return false }
            used.insert(entry)
            return true
        }

        for file in layer.files {
            guard let other = now[file.path] else {
                if !excused(file.path, added: false) { failures.append("\(file.path) is gone") }
                continue
            }
            let differences = file.differences(to: other)
            if !differences.isEmpty && !excused(file.path, added: false) {
                failures.append("\(file.path) \(differences.joined(separator: ", "))")
            }
        }
        var elsewhere = 0
        for file in files where before[file.path] == nil {
            // (a folder with nothing in it changes no build; what is in it is judged by itself)
            guard file.kind != .folder else { continue }
            guard Self.searched.contains(where: { file.path.hasPrefix($0 + "/") }) else { elsewhere += 1; continue }
            if !excused(file.path, added: true) { failures.append("\(file.path) isn't in the shared layer") }
        }

        for (name, path) in layer.programs.sorted(by: { $0.key < $1.key }) where programs[name] != path {
            failures.append("PATH finds \(programs[name].map { "\($0) for \(name)" } ?? "no \(name)"), not \(path)")
        }

        // (said beside the files, which are what counts: a package's name explains a hundred of them)
        for (package, version) in layer.packages.sorted(by: { $0.key < $1.key }) where packages[package] != version {
            notes.append("package \(package): \(packages[package] ?? "not installed"), \(version) in the shared layer")
        }
        if elsewhere > 0 { notes.append("\(elsewhere) files added where nothing looks by itself") }
        for (index, entry) in exceptions.entries.enumerated() where !used.contains(index) {
            notes.append("the exception \(entry.pattern) wasn't needed")
        }
    }
}

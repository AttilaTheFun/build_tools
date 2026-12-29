import Foundation

/// The Debian packages of an image, from dpkg's own files.
public struct DebianPackages: Sendable {
    let root: String

    /// `root`: the image's root folder ("/" for the one this runs in).
    public init(root: String = "/") { self.root = root }

    /// Each installed package ("libc6:arm64") and its version. An image without dpkg has none.
    public func versions() throws -> [String: String] {
        let path = LayerScanner.joined(root, "/var/lib/dpkg/status")
        guard FileManager.default.fileExists(atPath: path) else { return [:] }
        return Self.versions(status: try String(contentsOfFile: path, encoding: .utf8))
    }

    static func versions(status: String) -> [String: String] {
        var found: [String: String] = [:], fields: [Substring: Substring] = [:]
        func finish() {
            if let name = fields["Package"], let version = fields["Version"], fields["Status"]?.hasSuffix(" installed") == true {
                found["\(name):\(fields["Architecture"] ?? "all")"] = String(version)
            }
            fields = [:]
        }
        for line in status.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.isEmpty { finish(); continue }
            guard line.first != " ", let colon = line.firstIndex(of: ":") else { continue }
            fields[line[..<colon]] = line[line.index(after: colon)...].drop { $0 == " " }
        }
        finish()
        return found
    }

    /// The files a package brought (of every architecture it is installed for). Ubuntu's /bin, /lib and /sbin are links
    /// into /usr, but older packages still name their files through them.
    public func files(of package: String) throws -> Set<String> {
        let folder = LayerScanner.joined(root, "/var/lib/dpkg/info")
        let lists = (try? FileManager.default.contentsOfDirectory(atPath: folder))?
            .filter { $0 == "\(package).list" || $0.hasPrefix("\(package):") && $0.hasSuffix(".list") } ?? []
        guard !lists.isEmpty else { throw ImageLayerError("the package \(package), an exception, isn't installed") }
        var files = Set<String>()
        for list in lists {
            for line in try String(contentsOfFile: folder + "/" + list, encoding: .utf8).split(separator: "\n") {
                let merged = ["/bin/", "/sbin/", "/lib/"].contains { line.hasPrefix($0) }
                files.insert(merged ? "/usr" + line : String(line))
            }
        }
        return files
    }
}

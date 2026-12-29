import ArgumentParser
import Foundation
import ImageLayerKit

/// `image-layer`: whether two container images that share a layer still agree on it.
@main
struct ImageLayerCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "image-layer",
        abstract: "Records what a container image's layer holds, and checks that an image made on it still has it so.",
        subcommands: [Record.self, Check.self])

    struct Record: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Writes the record: the last step of the shared layer's recipe.",
            discussion: """
            Every file under the folders with its mode, owner and SHA-256, and dpkg's packages with their versions, \
            and which clang, gcc, ld, swift and so on PATH finds first, as text. The record itself is left out of it.
            """)

        @Option(help: "The layer's name and version, for whoever reads the record.")
        var name: String

        @Option(help: "Where the record goes, such as /usr/share/image-layer/files.txt.")
        var output: String

        @Option(name: .customLong("folder"), help: "A folder to look at (repeated for more; without any: /usr, /etc and /opt).")
        var folders: [String] = []

        @Option(help: "The PATH the image's builds have, when it isn't this program's own.")
        var path = ProcessInfo.processInfo.environment["PATH"] ?? ""

        @Option(help: "The image's root folder, when it isn't the one this runs in.")
        var root = "/"

        func run() async throws {
            let folders = folders.isEmpty ? ["/usr", "/etc", "/opt"] : folders
            guard output.hasPrefix("/"), folders.allSatisfy({ $0.hasPrefix("/") && !$0.hasSuffix("/") }) else {
                throw ValidationError("--output and --folder are absolute paths")
            }
            let files = try await LayerScanner(root: root).files(in: folders, leavingOut: [output])
            let record = LayerRecord(name: name, folders: folders, packages: try DebianPackages(root: root).versions(),
                                     programs: ProgramSearch(path: path, root: root).found(), files: files)
            guard !files.isEmpty else { throw ImageLayerError("no files under \(folders.joined(separator: ", "))") }
            let place = root == "/" ? output : root + output
            try FileManager.default.createDirectory(atPath: (place as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try Data(record.text().utf8).write(to: URL(fileURLWithPath: place), options: .atomic)
            print("\(name): \(files.count) files and folders, \(record.packages.count) packages")
        }
    }

    struct Check: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Compares this image with the record: the last step of the recipe of an image made on the layer.",
            discussion: """
            Fails when a file of the layer is gone or changed, when PATH finds another compiler, and when a file was added where compilers, linkers, \
            pkg-config or the shell look by themselves, unless the exceptions name it with a reason. Additions elsewhere \
            (/opt, say) are only counted.
            """)

        @Option(help: "The layer's record, in this image.")
        var layer: String

        @Option(help: "The exceptions: a pattern or package:<name>, then its reason, one a line.")
        var exceptions: String?

        @Option(help: "How many differences to list.")
        var show = 200

        @Option(help: "The PATH the image's builds have, when it isn't this program's own.")
        var path = ProcessInfo.processInfo.environment["PATH"] ?? ""

        @Option(help: "The image's root folder, when it isn't the one this runs in.")
        var root = "/"

        func run() async throws {
            let record = try LayerRecord(text: String(contentsOfFile: root == "/" ? layer : root + layer, encoding: .utf8))
            let allowed = try exceptions.map { try LayerExceptions(text: String(contentsOfFile: $0, encoding: .utf8)) } ?? LayerExceptions()
            let packages = DebianPackages(root: root)
            let check = try LayerCheck(
                layer: record, files: await LayerScanner(root: root).files(in: record.folders, leavingOut: [layer]),
                packages: packages.versions(), programs: ProgramSearch(path: path, root: root).found(), exceptions: allowed, packageFiles: packages.files(of:))
            for note in check.notes { print("note: \(note)") }
            for failure in check.failures.prefix(show) { print("differs: \(failure)") }
            if check.failures.count > show { print("… and \(check.failures.count - show) more") }
            guard check.failures.isEmpty else {
                print("\(check.failures.count) differences from \(record.name)")
                throw ExitCode.failure
            }
            print("the same as \(record.name): \(record.files.count) files and folders")
        }
    }
}

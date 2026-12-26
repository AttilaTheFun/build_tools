import ArgumentParser
import Foundation
import IconKit

/// `icons`: an app's icon exactly as Xcode draws it on a Mac, in an app built without a Mac's GPU (README.md).
@main
struct IconsCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "icons",
        abstract: "Xcode's own drawing of an Icon Composer icon: rendered on a Mac, put into an app built in juicebox.",
        subcommands: [Render.self, Put.self])

    static func reporting(_ work: () async throws -> Void) async throws {
        do {
            try await work()
        } catch let error as IconError {
            FileHandle.standardError.write(Data("::error::icons: \(error.description)\n".utf8))
            throw ExitCode.failure
        }
    }
}

/// `icons render`: on a Mac with Xcode.
struct Render: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Render a document's Flattened folder with this Mac's Xcode (a real Mac's or its VM's GPU, never juicebox's).")

    @Argument(help: "The Icon Composer documents (<App>.icon).")
    var documents: [String]

    func run() async throws {
        try await IconsCommand.reporting {
            #if canImport(Compression)
            // `bazel run` starts a tool elsewhere, and says where it was itself run.
            let here = URL(fileURLWithPath: ProcessInfo.processInfo.environment["BUILD_WORKING_DIRECTORY"] ?? FileManager.default.currentDirectoryPath)
            for path in documents {
                let document = try IconDocument(URL(fileURLWithPath: path, relativeTo: here).path)
                let count = try await IconRenderer().render(document)
                print("\(path)/\(IconDocument.folder): \(count) images")
            }
            #else
            throw IconError("rendering is for a Mac with Xcode: run this through mac-vm")
            #endif
        }
    }
}

/// `icons put`: in the job that built the app, before it's signed.
struct Put: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Put a document's rendered images into built apps (.ipa, .zip), in place, once all else is checked equal.")

    @Option(help: "The app's Icon Composer document, its Flattened folder rendered by the Xcode that built the app.")
    var icon: String

    @Option(name: .customLong("catalog"), help: "Another asset catalog of the app's (.xcassets), compiled with its icon (again for each).")
    var catalogs: [String] = []

    @Option(help: "rules_applecross' actool, the repository's own, pinned.")
    var actool: String

    @Option(help: "A codesign command to seal each changed app again, ad hoc (\"juicebox-ci run --root -- codesign\"): for an app that isn't signed after.")
    var codesign: String?

    @Argument(help: "The apps' packages.")
    var packages: [String]

    func run() async throws {
        try await IconsCommand.reporting {
            let placer = IconPlacer(document: try IconDocument(icon), catalogs: catalogs, actool: actool,
                                    codesign: codesign?.split(separator: " ").map(String.init) ?? [], say: { print($0) })
            for package in packages { try await placer.place(in: package) }
        }
    }
}

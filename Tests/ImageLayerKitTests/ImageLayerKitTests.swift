import Foundation
import Testing
@testable import ImageLayerKit

/// A small image in a folder of its own: a compiler, a header, a link and a package.
private struct SmallImage {
    let root: String

    init() throws {
        root = NSTemporaryDirectory() + "image-layer-" + UUID().uuidString
        try write("/usr/bin/cc", "compiler", mode: 0o755)
        try write("/usr/include/a.h", "int a;")
        try write("/etc/settings", "x=1")
        try write("/var/lib/dpkg/status", """
            Package: gcc
            Status: install ok installed
            Architecture: arm64
            Version: 15.1
            Description: a compiler
             Version: not this one

            Package: gone
            Status: deinstall ok config-files
            Architecture: arm64
            Version: 1

            """)
        try FileManager.default.createSymbolicLink(atPath: root + "/usr/bin/c99", withDestinationPath: "cc")
    }

    func write(_ path: String, _ text: String, mode: Int = 0o644) throws {
        try FileManager.default.createDirectory(atPath: (root + path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: URL(fileURLWithPath: root + path))
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: root + path)
    }

    func remove(_ path: String) throws { try FileManager.default.removeItem(atPath: root + path) }

    func record() async throws -> LayerRecord {
        LayerRecord(name: "small 1", folders: ["/usr", "/etc", "/opt"], packages: try DebianPackages(root: root).versions(),
                    files: try await LayerScanner(root: root).files(in: ["/usr", "/etc", "/opt"]))
    }

    func check(_ layer: LayerRecord, exceptions: String = "") async throws -> LayerCheck {
        let now = try await record()
        return try LayerCheck(layer: layer, files: now.files, packages: now.packages, exceptions: LayerExceptions(text: exceptions),
                              packageFiles: DebianPackages(root: root).files(of:))
    }
}

struct ImageLayerKitTests {
    @Test func theSameImagePasses() async throws {
        let image = try SmallImage(), layer = try await image.record()
        defer { try? image.remove("") }
        #expect(layer.packages == ["gcc:arm64": "15.1"])
        #expect(layer.files.map(\.path) == ["/etc", "/etc/settings", "/usr", "/usr/bin", "/usr/bin/c99", "/usr/bin/cc", "/usr/include", "/usr/include/a.h"])
        let check = try await image.check(layer)
        #expect(check.failures.isEmpty && check.notes.isEmpty)
    }

    @Test func aRecordReadsAsItWasWritten() async throws {
        let odd = LayerFile(path: "/usr/a\tb\\n\nc", kind: .link, mode: 0o777, owner: 1, group: 2, content: "to\\there")
        let layer = LayerRecord(name: "n", folders: ["/usr"], packages: ["a:all": "1"], programs: ["cc": "/usr/bin/cc"], files: [odd])
        #expect(try LayerRecord(text: layer.text()) == layer)
        #expect(throws: ImageLayerError.self) { try LayerRecord(text: "something else\n") }
        #expect(throws: ImageLayerError.self) { try LayerRecord(text: "image-layer 1\nname\tcut short\n") }
        #expect(throws: ImageLayerError.self) { try LayerRecord(text: layer.text() + "f\t644\n") }
    }

    @Test func whatChangedOrIsGoneFails() async throws {
        let image = try SmallImage(), layer = try await image.record()
        defer { try? image.remove("") }
        try image.write("/usr/include/a.h", "int b;")
        try image.write("/usr/bin/cc", "compiler", mode: 0o700)
        try image.remove("/etc/settings")
        try image.remove("/usr/bin/c99")
        try FileManager.default.createSymbolicLink(atPath: image.root + "/usr/bin/c99", withDestinationPath: "clang")
        #expect(try await image.check(layer).failures == [
            "/etc/settings is gone", "/usr/bin/c99 leads to clang, not cc", "/usr/bin/cc has mode 700, not 755",
            "/usr/include/a.h has other contents",
        ])
    }

    @Test func anAdditionFailsOnlyWhereBuildsLook() async throws {
        let image = try SmallImage(), layer = try await image.record()
        defer { try? image.remove("") }
        try image.write("/usr/include/gtk/gtk.h", "")
        try image.write("/opt/node/bin/node", "")
        try image.write("/usr/share/doc/gtk/copyright", "")
        let check = try await image.check(layer)
        #expect(check.failures == ["/usr/include/gtk/gtk.h isn't in the shared layer"])
        #expect(check.notes == ["2 files added where nothing looks by itself"])
    }

    @Test func exceptionsNameWhatMayDiffer() async throws {
        let image = try SmallImage(), layer = try await image.record()
        defer { try? image.remove("") }
        try image.write("/etc/settings", "x=2")
        try image.write("/usr/lib/libx.so.1", "")
        try image.write("/usr/bin/buildah", "")
        try image.write("/usr/bin/cc", "another", mode: 0o755)
        try image.write("/var/lib/dpkg/info/buildah.list", "/.\n/usr/bin/buildah\n/usr/bin/cc\n")
        try image.write("/var/lib/dpkg/info/libx:arm64.list", "/lib/libx.so.1\n")
        let check = try await image.check(layer, exceptions: """
            # written by an install
            /etc/set*        made anew
            package:buildah  an image is built with it
            package:libx     buildah needs it
            /usr/games/**    not there
            """)
        // (a package's exception lets its files be added, not one of the layer's be replaced)
        #expect(check.failures == ["/usr/bin/cc has other contents"])
        #expect(check.notes == ["the exception /usr/games/** wasn't needed"])
        await #expect(throws: ImageLayerError.self) { try await image.check(layer, exceptions: "package:none a reason") }
    }

    @Test func anotherCompilerFirstOnPathFails() async throws {
        let image = try SmallImage()
        defer { try? image.remove("") }
        var layer = try await image.record()
        let path = "/opt/visor/bin:/usr/local/bin:/usr/bin"
        layer.programs = ProgramSearch(path: path, root: image.root).found(["cc", "c99", "ld"])
        #expect(layer.programs == ["cc": "/usr/bin/cc", "c99": "/usr/bin/c99"])
        // (neither a file that can't be run nor a folder is a program)
        try image.write("/usr/local/bin/cc", "not a program")
        try image.write("/opt/visor/bin/c99/file", "")
        #expect(ProgramSearch(path: path, root: image.root).found(["cc", "c99"]) == layer.programs)

        try image.write("/opt/visor/bin/cc", "another", mode: 0o755)
        let check = try LayerCheck(layer: layer, files: layer.files, packages: layer.packages,
                                   programs: ProgramSearch(path: path, root: image.root).found(["cc"]),
                                   exceptions: LayerExceptions(), packageFiles: { _ in [] })
        #expect(check.failures == ["PATH finds no c99, not /usr/bin/c99", "PATH finds /opt/visor/bin/cc for cc, not /usr/bin/cc"])
    }

    @Test func anExceptionNeedsAReason() {
        #expect(throws: ImageLayerError("exceptions, line 2: /etc/a has no reason")) { try LayerExceptions(text: "\n/etc/a\n") }
        #expect(throws: ImageLayerError.self) { try LayerExceptions(text: "etc/a some reason") }
    }

    @Test(arguments: [
        ("/a/*.h", "/a/b.h", true), ("/a/*.h", "/a/b/c.h", false), ("/a/**", "/a/b/c.h", true), ("/a/**.h", "/a/b/c.h", true),
        ("/a", "/a/b", false), ("/a/*", "/a/", true), ("/a/*/c", "/a/b/c", true), ("/a/**/c", "/a/b", false),
    ]) func patterns(_ pattern: String, _ path: String, _ expected: Bool) {
        #expect(LayerExceptions.matches(pattern[...].utf8, path[...].utf8) == expected)
    }
}

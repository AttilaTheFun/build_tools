import Foundation
import SignKit

/// Xcode's own drawing of an app's icon put into an app built where Xcode's GPU isn't a Mac's (juicebox: its Metal is
/// emulated, and leaves the icon's pixels a level or two off here and there). rules_applecross' actool compiles the
/// icon again with the images Xcode drew (`Flattened/`); the result must equal what Xcode made in the build in
/// everything but the pixels, and then takes its place. Before the app is signed for release.
public struct IconPlacer {
    public var document: IconDocument
    /// The app's other asset catalogs (`Assets.xcassets`), compiled with the icon into the same `Assets.car`.
    public var catalogs: [String]
    /// rules_applecross' actool, the repository's own, pinned.
    public var actool: String
    /// A `codesign` (its words: `juicebox-ci run --root -- codesign`) to seal the changed app again, ad hoc, keeping its
    /// identifier, entitlements and flags; nil leaves the seal broken, for `sign` to replace.
    public var codesign: [String]
    public var say: (String) -> Void

    public init(document: IconDocument, catalogs: [String] = [], actool: String, codesign: [String] = [], say: @escaping (String) -> Void) {
        self.document = document
        self.catalogs = catalogs
        self.actool = actool
        self.codesign = codesign
        self.say = say
    }

    /// An app as actool is asked for its icon.
    struct Target: Equatable {
        var platform: String
        var minimum: String
        var devices: [String]

        init(info: [String: Any]) throws {
            guard let platform = info["DTPlatformName"] as? String else { throw IconError("the app's Info.plist names no DTPlatformName") }
            let mac = platform == "macosx"
            guard mac || platform == "iphoneos" || platform == "iphonesimulator" else { throw IconError("an app for \(platform), not an iPhone or a Mac") }
            guard let minimum = info[mac ? "LSMinimumSystemVersion" : "MinimumOSVersion"] as? String else {
                throw IconError("the app's Info.plist names no oldest system")
            }
            self.platform = platform
            self.minimum = minimum
            let families = (info["UIDeviceFamily"] as? [Any] ?? []).compactMap { ($0 as? Int) ?? ($0 as? String).flatMap { Int($0) } }
            devices = try mac ? ["mac"] : families.map {
                guard let device = [1: "iphone", 2: "ipad"][$0] else { throw IconError("an app for device family \($0)") }
                return device
            }
            guard !devices.isEmpty else { throw IconError("the app's Info.plist names no UIDeviceFamily") }
        }
    }

    /// Replaces the icon in `package` (an .ipa, or a .zip of one app), in place. The archive's other entries, their order
    /// included, stay as they were.
    public func place(in package: String) async throws {
        let label = (package as NSString).lastPathComponent
        let package = URL(fileURLWithPath: package).standardizedFileURL.path
        guard let unzip = Tool.find("unzip"), let zip = Tool.find("zip"), let env = Tool.find("env") else {
            throw IconError("unzip, zip and env are needed on PATH")
        }
        // Beside the job's own files, by a relative path: a codesign in juicebox sees the current folder under another root.
        let work = ".icons-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: work) }
        let unzipped = try await unzip.run(["-q", package, "-d", work + "/package"])
        guard unzipped.ok else { throw IconError("\(label) couldn't be unzipped: \(unzipped.error)") }

        let app = try Self.app(in: work + "/package", label)
        let mac = FileManager.default.fileExists(atPath: "\(work)/package/\(app)/Contents/Info.plist")
        let contents = "\(work)/package/\(app)" + (mac ? "/Contents" : "")
        guard let plist = FileManager.default.contents(atPath: contents + "/Info.plist"),
              let info = try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any] else {
            throw IconError("\(label)'s app has no Info.plist")
        }
        let target = try Target(info: info)
        let resources = contents + (mac ? "/Resources" : "")
        guard let builtData = FileManager.default.contents(atPath: resources + "/Assets.car") else { throw IconError("\(label)'s app has no Assets.car") }
        let built = try Self.reading("\(label)'s Assets.car") { try AssetCatalog(builtData) }
        try document.check(xcode: built.xcode)

        let out = work + "/icon"
        try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
        let developer = try Self.developerFolder(xcode: built.xcode, in: work)
        var arguments = ["DEVELOPER_DIR=\(developer)", actool, "--compile", out, "--compress-pngs", "--platform", target.platform,
                         "--minimum-deployment-target", target.minimum, "--app-icon", document.name,
                         "--output-partial-info-plist", work + "/partial.plist"]
        for device in target.devices { arguments += ["--target-device", device] }
        let compiled = try await env.run(arguments + catalogs + [document.path])
        guard compiled.ok else { throw IconError("\(label): actool couldn't compile \(document.name).icon: \(compiled.output)\(compiled.error)") }

        var changed: [String] = []
        for file in try FileManager.default.contentsOfDirectory(atPath: out).sorted() {
            let path = resources + "/" + file
            guard let theirs = FileManager.default.contents(atPath: path) else { throw IconError("\(label)'s app has no \(file), which its icon makes") }
            guard let ours = FileManager.default.contents(atPath: out + "/" + file) else { throw IconError("\(file) can't be read") }
            let differences: [String]
            if file == "Assets.car" {
                differences = try built.differences(from: Self.reading("the catalog made for \(label)") { try AssetCatalog(ours) })
            } else {
                differences = try LooseIcon.difference(file, theirs, ours).map { [$0] } ?? []
            }
            guard differences.isEmpty else {
                throw IconError("\(label): \(file) with Xcode's images differs from the build's in more than the icon's pixels: "
                                + differences.prefix(8).joined(separator: ", ") + (differences.count > 8 ? " and \(differences.count - 8) more" : ""))
            }
            if theirs != ours { try Self.write(ours, over: path) }
            changed.append(file)
        }
        guard changed.contains("Assets.car") else { throw IconError("\(label): actool made no Assets.car") }

        var entries = changed.map { app + (mac ? "/Contents/Resources/" : "/") + $0 }
        let seal = app + (mac ? "/Contents" : "") + "/_CodeSignature/CodeResources"
        if !codesign.isEmpty, FileManager.default.fileExists(atPath: "\(work)/package/\(seal)") {
            guard let executable = info["CFBundleExecutable"] as? String else { throw IconError("\(label)'s app names no executable") }
            let signed = try await env.run(codesign + ["--force", "--sign", "-", "--timestamp=none", "--preserve-metadata=identifier,entitlements,flags",
                                                       "\(work)/package/\(app)"])
            guard signed.ok else { throw IconError("\(label)'s app couldn't be sealed again: \(signed.output)\(signed.error)") }
            entries += [seal, app + (mac ? "/Contents/MacOS/" : "/") + executable]
        }
        // zip replaces the entries it's named, each where it was.
        let zipped = try await zip.run(["-q", "-X", package] + entries, in: work + "/package")
        guard zipped.ok else { throw IconError("\(label) couldn't be zipped again: \(zipped.output)\(zipped.error)") }
        say("\(label): \(document.name)'s icon as \(built.xcode) draws it (\(built.images) images in its catalog"
            + changed.filter { $0 != "Assets.car" }.map { ", " + $0 }.joined() + ")" + (entries.count > changed.count ? ", sealed again" : ""))
    }

    /// The app in an unpacked .ipa (`Payload/App.app`) or .zip (`App.app`), relative to it.
    static func app(in folder: String, _ label: String) throws -> String {
        let payload = FileManager.default.fileExists(atPath: folder + "/Payload")
        let apps = try FileManager.default.contentsOfDirectory(atPath: folder + (payload ? "/Payload" : "")).filter { $0.hasSuffix(".app") }
        guard apps.count == 1 else { throw IconError("\(label) holds \(apps.count) apps, not one") }
        return (payload ? "Payload/" : "") + apps[0]
    }

    /// A DEVELOPER_DIR saying which Xcode a catalog is of, which is all actool reads there: the runner has no Xcode.
    static func developerFolder(xcode: String, in work: String) throws -> String {
        guard let words = xcode.wholeMatch(of: /Xcode ([0-9.]+) \(([0-9A-Za-z]+)\)/) else { throw IconError("\(xcode): not an Xcode's name") }
        let contents = work + "/Xcode.app/Contents"
        try FileManager.default.createDirectory(atPath: contents + "/Developer", withIntermediateDirectories: true)
        let version = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>\(words.output.1)</string>\
        <key>ProductBuildVersion</key><string>\(words.output.2)</string></dict></plist>

        """
        try version.write(toFile: contents + "/version.plist", atomically: true, encoding: .utf8)
        return contents + "/Developer"
    }

    /// New bytes in a file that keeps its mode and its date (a release's, which every entry has).
    static func write(_ data: Data, over path: String) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        try data.write(to: URL(fileURLWithPath: path))
        try FileManager.default.setAttributes(attributes.filter { $0.key == .posixPermissions || $0.key == .modificationDate }, ofItemAtPath: path)
    }

    static func reading<Value>(_ what: String, _ read: () throws -> Value) throws -> Value {
        do {
            return try read()
        } catch let error as IconError {
            throw IconError("\(what): \(error.description)")
        }
    }
}

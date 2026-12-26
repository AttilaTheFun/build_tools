import Foundation
import Testing
@testable import SignKit

// builds.json lines (BuildDescription, BuildsFile, AndroidSigner.badging): what release_assets.sh wrote, read from the
// build itself.

/// A thin 64-bit Mach-O with one load command, LC_UUID.
private func machO(uuid: [UInt8]) -> [UInt8] {
    func u32(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24 & 0xFF)] }
    return u32(0xFEEDFACF) + u32(0x0100000C) + u32(0) + u32(2) + u32(1) + u32(24) + u32(0) + u32(0) + u32(0x1B) + u32(24) + uuid
}

private let uuidBytes: [UInt8] = Array(0x10...0x1F).map(UInt8.init)
private let uuidText = "10111213-1415-1617-1819-1A1B1C1D1E1F"

@Test func anExecutablesUUIDIsRead() {
    #expect(BuildDescription.executableUUID(data: machO(uuid: uuidBytes)) == uuidText)
    // A fat one: its arm64 slice.
    func be32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    let slice = machO(uuid: uuidBytes)
    let fat = be32(0xCAFEBABE) + be32(1) + be32(0x0100000C) + be32(0) + be32(28) + be32(slice.count) + be32(0) + slice
    #expect(BuildDescription.executableUUID(data: fat) == uuidText)
    #expect(BuildDescription.executableUUID(data: [0, 1, 2, 3]) == nil)
}

@Test func anICNSsLargestPNGIsItsIcon() {
    func be32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    func png(width: Int) -> [UInt8] { [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + be32(13) + Array("IHDR".utf8) + be32(width) + be32(width) + [8, 6, 0, 0, 0] }
    let small = png(width: 32), large = png(width: 512)
    let entries = Array("ic05".utf8) + be32(8 + small.count) + small + Array("ic09".utf8) + be32(8 + large.count) + large
    let icns = Array("icns".utf8) + be32(8 + entries.count) + entries
    #expect(BuildDescription.largestPNG(inICNS: icns) == Data(large))
}

@Test func aMacAppIsDescribedFromItself() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("describe-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let app = root.appendingPathComponent("Lab.app/Contents")
    try FileManager.default.createDirectory(at: app.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: app.appendingPathComponent("Resources"), withIntermediateDirectories: true)
    let info: [String: Any] = ["CFBundleIdentifier": "com.example.Lab", "CFBundleExecutable": "Lab", "CFBundleShortVersionString": "1.2.3",
                               "CFBundleVersion": "45", "CFBundleName": "Lab", "CFBundleIconFile": "AppIcon",
                               "CFBundleURLTypes": [["CFBundleURLSchemes": ["lab"]]]]
    try PlistXML.data(info).write(to: app.appendingPathComponent("Info.plist"))
    try Data(machO(uuid: uuidBytes)).write(to: app.appendingPathComponent("MacOS/Lab"))
    func be32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + be32(13) + Array("IHDR".utf8) + be32(64) + be32(64) + [8, 6, 0, 0, 0]
    try Data(Array("icns".utf8) + be32(16 + png.count) + Array("ic07".utf8) + be32(8 + png.count) + png).write(to: app.appendingPathComponent("Resources/AppIcon.icns"))
    let package = root.appendingPathComponent("Storybook-Lab-1.2.3-macos.zip")
    try Data("zip".utf8).write(to: package)
    let line = try BuildDescription.apple(package: package.path, app: root.appendingPathComponent("Lab.app").path, platform: "macos",
                                          name: "Storybook Lab", commit: "abc").object
    #expect(line["bundleID"] as? String == "com.example.Lab" && line["app"] as? String == "Storybook Lab")
    #expect(line["version"] as? String == "1.2.3" && line["buildNumber"] as? String == "45" && line["variant"] as? String == "Alpha")
    #expect(line["executableUUID"] as? String == uuidText && line["commit"] as? String == "abc" && line["size"] as? Int == 3)
    #expect(line["urlSchemes"] as? [String] == ["lab"] && line["icon"] as? String == "Storybook-Lab-1.2.3-icon.png")
    #expect(FileManager.default.contents(atPath: root.appendingPathComponent("Storybook-Lab-1.2.3-icon.png").path) == Data(png))
    #expect(BuildDescription.assetName(app: "Storybook Lab", version: "1.2.3", platform: "ios", ext: "ipa") == "Storybook-Lab-1.2.3-ios.ipa")

    // A disk image's line carries no icon: the .zip's alone does, as release_assets.sh had it (Isomer, 0.4.0's leftovers).
    let disk = root.appendingPathComponent("Storybook-Lab-1.2.3-macos.dmg")
    try Data("dmg".utf8).write(to: disk)
    let diskLine = try BuildDescription.apple(package: disk.path, app: root.appendingPathComponent("Lab.app").path, platform: "macos",
                                              name: "Storybook Lab", commit: "abc", icon: false).object
    #expect(diskLine["icon"] == nil && diskLine["file"] as? String == "Storybook-Lab-1.2.3-macos.dmg")
}

@Test func buildsJSONIsMergedAFilesLineReplaced() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("builds-\(UUID().uuidString).json").path
    defer { try? FileManager.default.removeItem(atPath: path) }
    try BuildsFile.merge([["file": "A-1-ios.ipa", "sha256": "old"], ["file": "A-1-macos.zip", "sha256": "m"]], into: path)
    try BuildsFile.merge([["file": "A-1-ios.ipa", "sha256": "new"]], into: path)
    let all = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as? [[String: Any]])
    #expect(all.count == 2)
    #expect(all.first { $0["file"] as? String == "A-1-ios.ipa" }?["sha256"] as? String == "new")
}

@Test func aapt2sBadgingIsRead() throws {
    let output = """
    package: name='com.example.storybook' versionCode='58' versionName='0.58.0' platformBuildVersionName='15'
    sdkVersion:'23'
    application-label:'Storybook'
    application: label='Storybook' icon='res/mipmap/ic_launcher.png'
    """
    let read = try AndroidSigner.badging(output)
    #expect(read.package == "com.example.storybook" && read.versionCode == "58" && read.versionName == "0.58.0" && read.label == "Storybook")
    #expect(throws: SignError.self) { try AndroidSigner.badging("nothing") }
    let android = BuildDescription(file: "Storybook-0.58.0-android.apk", bundleID: read.package, app: "Storybook", platform: "android",
                                   version: read.versionName, buildNumber: read.versionCode, variant: "Alpha", commit: "", executableUUID: "",
                                   size: 1, sha256: "x", icon: nil, urlSchemes: []).object
    #expect(android["urlSchemes"] as? [String] == [] && android["icon"] == nil)
}

@Test func anUnsignedBuildsLineSaysSo() {
    var description = BuildDescription(file: "Lab-1-ios.ipa", bundleID: "com.example.Lab", app: "Lab", platform: "ios", version: "1",
                                       buildNumber: "1", variant: "AdHoc", commit: "", executableUUID: "", size: 1, sha256: "x",
                                       icon: nil, urlSchemes: [])
    #expect(description.object["signed"] == nil)
    description.signed = false
    #expect(description.object["signed"] as? Bool == false && description.object["variant"] as? String == "AdHoc")
}

/// An iPhone app's line lists its profile's devices, hashed (shireworks#675: Applications on an iPhone lists only the
/// builds signed for it); none for a profile without devices, or a Mac app.
@Test func anIPhoneAppsLineListsItsProfilesDevicesHashed() throws {
    let bundle = FileManager.default.temporaryDirectory.appendingPathComponent("Lab-\(UUID().uuidString).app").path
    try FileManager.default.createDirectory(atPath: bundle, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: bundle) }
    let plist = try PropertyListSerialization.data(fromPropertyList: ["ProvisionedDevices": ["00008160-000aaaa", "00008101-000BBBB"]],
                                                   format: .xml, options: 0)
    // The profile's CMS envelope around its XML, as Apple's carries it.
    try (Data([0x30, 0x80, 0x06, 0x09]) + plist + Data([0, 0])).write(to: URL(fileURLWithPath: bundle + "/embedded.mobileprovision"))
    let devices = try #require(BuildDescription.devices(ofApp: bundle))
    #expect(devices == [BuildDescription.sha256(Data("00008160-000AAAA".utf8)), BuildDescription.sha256(Data("00008101-000BBBB".utf8))].sorted())
    var description = BuildDescription(file: "Lab-1-ios.ipa", bundleID: "com.example.Lab", app: "Lab", platform: "ios", version: "1",
                                       buildNumber: "1", variant: "Alpha", commit: "", executableUUID: "", size: 1, sha256: "x",
                                       icon: nil, urlSchemes: [])
    #expect(description.object["devices"] == nil)
    description.devices = devices
    #expect(description.object["devices"] as? [String] == devices)
    // A profile with no devices (an enterprise one), or none at all: nothing.
    try (try PropertyListSerialization.data(fromPropertyList: ["ProvisionsAllDevices": true], format: .xml, options: 0))
        .write(to: URL(fileURLWithPath: bundle + "/embedded.mobileprovision"))
    #expect(BuildDescription.devices(ofApp: bundle) == nil)
    try FileManager.default.removeItem(atPath: bundle + "/embedded.mobileprovision")
    #expect(BuildDescription.devices(ofApp: bundle) == nil)
}

/// A release's draft holds its Alphas and its Production builds together (signed at once, 2026-12-12), so a variant
/// that isn't Production is in its file's name; a Production build's name, and one whose variant isn't said, are as
/// they always were. The icon's is shared.
@Test func aVariantThatIsntProductionIsInTheAssetsName() {
    #expect(BuildDescription.assetName(app: "Shireworks", version: "0.44.1", platform: "ios", ext: "ipa", variant: "Alpha")
            == "Shireworks-0.44.1-ios-alpha.ipa")
    #expect(BuildDescription.assetName(app: "Shireworks", version: "0.44.1", platform: "macos", ext: "zip", variant: "Alpha")
            == "Shireworks-0.44.1-macos-alpha.zip")
    #expect(BuildDescription.assetName(app: "P2PRC", version: "0.3.1", platform: "android", ext: "apk", variant: "AdHoc")
            == "P2PRC-0.3.1-android-adhoc.apk")
    #expect(BuildDescription.assetName(app: "Shireworks", version: "0.44.1", platform: "macos", ext: "dmg", variant: "Production")
            == "Shireworks-0.44.1-macos.dmg")
    #expect(BuildDescription.assetName(app: "Shireworks", version: "0.44.1", platform: "ios", ext: "ipa", variant: "production")
            == "Shireworks-0.44.1-ios.ipa")
    #expect(BuildDescription.assetName(app: "Shireworks", version: "0.44.1", platform: "ios", ext: "ipa") == "Shireworks-0.44.1-ios.ipa")
    #expect(BuildDescription.assetName(app: "Shireworks", version: "0.44.1", platform: "icon", ext: "png") == "Shireworks-0.44.1-icon.png")
}

/// Both variants' lines kept side by side in one builds.json: each is its file's, and merging one again replaces only
/// its own.
@Test func bothVariantsLinesAreKeptInOneBuildsFile() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("builds-\(UUID().uuidString).json").path
    defer { try? FileManager.default.removeItem(atPath: path) }
    func line(_ variant: String) -> [String: Any] {
        BuildDescription(file: BuildDescription.assetName(app: "Lab", version: "1.0.0", platform: "ios", ext: "ipa", variant: variant),
                         bundleID: "com.example.Lab", app: "Lab", platform: "ios", version: "1.0.0", buildNumber: "1",
                         variant: variant, commit: "", executableUUID: "", size: 1, sha256: variant, icon: nil, urlSchemes: []).object
    }
    try BuildsFile.merge([line("Alpha")], into: path)
    try BuildsFile.merge([line("Production")], into: path)
    try BuildsFile.merge([line("Alpha")], into: path)
    let read = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as? [[String: Any]])
    #expect(read.compactMap { $0["file"] as? String }.sorted() == ["Lab-1.0.0-ios-alpha.ipa", "Lab-1.0.0-ios.ipa"])
    #expect(Set(read.compactMap { $0["variant"] as? String }) == ["Alpha", "Production"])
}

/// Two self-signed certificates made for these tests (CN=Example, their keys thrown away): one whose end is a UTCTime,
/// one whose end is past 2049, a GeneralizedTime.
private let soonCertificate = Data(base64Encoded: "MIIBeDCCAR+gAwIBAgIUERkWhjCm5LRe0H5Nr+vZeUQqysQwCgYIKoZIzj0EAwIwEjEQMA4GA1UEAwwHRXhhbXBsZTAeFw0yNjEyMjYxMDA3MTZaFw0yNzEyMjYxMDA3MTZaMBIxEDAOBgNVBAMMB0V4YW1wbGUwWTATBgcqhkjOPQIBBggqhkjOPQMBBwNCAARIrZcYPnm4Emf0VG3L6IFHMay0vNeAErIQGehXn9yikACpyuwpOwUeyZkTJpcahDIqNDpMfh+G/UrW15tJVY7Eo1MwUTAdBgNVHQ4EFgQUJOpv8VbMVlIAYj7rwnHjElnULQEwHwYDVR0jBBgwFoAUJOpv8VbMVlIAYj7rwnHjElnULQEwDwYDVR0TAQH/BAUwAwEB/zAKBggqhkjOPQQDAgNHADBEAiAViV2UuT/E6NBzDm1GAvSd5g0Ey6avjyox1RdSyggqLgIgZvW0TIor0R0ksCNTASrI69s4bqxFhIrwoThhlbqZ4OY=")!
private let soonEnd = "2027-12-26T10:07:16Z"
private let lateCertificate = Data(base64Encoded: "MIIBejCCASGgAwIBAgIUUznxcEpAqCPVA1mqoD6qu6/q2XMwCgYIKoZIzj0EAwIwEjEQMA4GA1UEAwwHRXhhbXBsZTAgFw0yNjEyMjYxMDA3MTZaGA8yMDU3MDIwNjEwMDcxNlowEjEQMA4GA1UEAwwHRXhhbXBsZTBZMBMGByqGSM49AgEGCCqGSM49AwEHA0IABM7w75aUtPfay2oE/OEg0PUbuzwxgTHEivO4iqpM/fkwUflErXgfa1wdPHgMn58KX/BKVhkXyJfhLUaMCWS0MBKjUzBRMB0GA1UdDgQWBBS3lFtHgE2hKKZ+4U88DiOsqX8XUTAfBgNVHSMEGDAWgBS3lFtHgE2hKKZ+4U88DiOsqX8XUTAPBgNVHRMBAf8EBTADAQH/MAoGCCqGSM49BAMCA0cAMEQCIFEz0yUSV0ZjWgMySuICY45V25lx+3kHTrCJeDz+fzPbAiASVmTh8qDimLnb7JoxVhACDDHnRKMQb/DP7u/EkwbBFw==")!
private let lateEnd = "2057-02-06T10:07:16Z"

@Test func aCertificatesEndIsRead() {
    let format = ISO8601DateFormatter()
    #expect(CertificateDates.notAfter(soonCertificate).map(format.string) == soonEnd)
    #expect(CertificateDates.notAfter(lateCertificate).map(format.string) == lateEnd)
    #expect(CertificateDates.notAfter(Data()) == nil)
    #expect(CertificateDates.notAfter(Data("not a certificate".utf8)) == nil)
    for length in [1, 4, 40, 90] { #expect(CertificateDates.notAfter(soonCertificate.prefix(length)) == nil, "cut short") }
}

/// An iPhone app's line says when its signing ends (shireworks#746): the earlier of its profile's end and that of the
/// certificate that signed it, never another of the profile's certificates.
@Test func anIPhoneAppsLineSaysWhenItsSigningEnds() throws {
    let bundle = FileManager.default.temporaryDirectory.appendingPathComponent("Lab-\(UUID().uuidString).app").path
    try FileManager.default.createDirectory(atPath: bundle, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: bundle) }
    func write(_ data: Data, _ name: String) throws { try data.write(to: URL(fileURLWithPath: bundle + "/" + name)) }
    func profile(ends: String) throws {
        let end = try #require(ISO8601DateFormatter().date(from: ends))
        try write(try PropertyListSerialization.data(fromPropertyList: ["ExpirationDate": end, "DeveloperCertificates": [soonCertificate, lateCertificate]] as [String: Any],
                                                     format: .xml, options: 0), "embedded.mobileprovision")
    }
    try write(try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": "Lab"], format: .xml, options: 0), "Info.plist")
    // Signed with the one ending first.
    try write(Data("code".utf8) + soonCertificate + Data("more".utf8), "Lab")
    try profile(ends: "2040-01-01T00:00:00Z")
    #expect(BuildDescription.expires(ofApp: bundle) == soonEnd)
    // Its profile ending first.
    try profile(ends: "2026-06-01T00:00:00Z")
    #expect(BuildDescription.expires(ofApp: bundle) == "2026-06-01T00:00:00Z")
    // Signed with the other: the profile's first certificate, ending sooner, didn't sign it.
    try write(Data("code".utf8) + lateCertificate, "Lab")
    try profile(ends: "2040-01-01T00:00:00Z")
    #expect(BuildDescription.expires(ofApp: bundle) == "2040-01-01T00:00:00Z")
    // Signed with none of them, or no profile: nothing said.
    try write(Data("code".utf8), "Lab")
    #expect(BuildDescription.expires(ofApp: bundle) == nil)
    try FileManager.default.removeItem(atPath: bundle + "/embedded.mobileprovision")
    #expect(BuildDescription.expires(ofApp: bundle) == nil)

    var description = BuildDescription(file: "Lab-1-ios.ipa", bundleID: "com.example.Lab", app: "Lab", platform: "ios", version: "1",
                                       buildNumber: "1", variant: "Production", commit: "", executableUUID: "", size: 1, sha256: "x",
                                       icon: nil, urlSchemes: [])
    #expect(description.object["expires"] == nil)
    description.expires = soonEnd
    #expect(description.object["expires"] as? String == soonEnd)
}

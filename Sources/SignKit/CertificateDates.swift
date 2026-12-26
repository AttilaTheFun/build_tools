import Foundation

/// The end of an X.509 certificate's validity, read out of its DER (nothing else of it is, and nothing is validated).
enum CertificateDates {
    /// `notAfter`: Certificate › TBSCertificate › validity's second time; nil where the DER isn't a certificate's.
    static func notAfter(_ der: Data) -> Date? {
        let bytes = [UInt8](der)
        guard let certificate = element(bytes, at: 0), certificate.tag == 0x30,
              let body = element(bytes, at: certificate.content.lowerBound), body.tag == 0x30 else { return nil }
        // version ([0], optional), serialNumber, signature, issuer, validity.
        var at = body.content.lowerBound
        if let first = element(bytes, at: at), first.tag == 0xA0 { at = first.content.upperBound }
        for _ in 0..<3 {
            guard let skipped = element(bytes, at: at) else { return nil }
            at = skipped.content.upperBound
        }
        guard let validity = element(bytes, at: at), validity.tag == 0x30,
              let notBefore = element(bytes, at: validity.content.lowerBound),
              let end = element(bytes, at: notBefore.content.upperBound), end.content.upperBound <= validity.content.upperBound else { return nil }
        return time(tag: end.tag, String(decoding: bytes[end.content], as: UTF8.self))
    }

    /// One DER element: its tag, and where its content is; nil past the end of the bytes.
    private static func element(_ bytes: [UInt8], at start: Int) -> (tag: UInt8, content: Range<Int>)? {
        guard start + 2 <= bytes.count else { return nil }
        var length = Int(bytes[start + 1]), content = start + 2
        if length >= 0x80 {
            let count = length & 0x7F
            guard (1...4).contains(count), content + count <= bytes.count else { return nil }
            length = bytes[content..<(content + count)].reduce(0) { $0 << 8 | Int($1) }
            content += count
        }
        guard content + length <= bytes.count else { return nil }
        return (bytes[start], content..<(content + length))
    }

    /// A UTCTime (`YYMMDDHHMMSSZ`, 1950 to 2049) or a GeneralizedTime (`YYYYMMDDHHMMSSZ`), as RFC 5280 has them.
    private static func time(tag: UInt8, _ text: String) -> Date? {
        let digits = text.dropLast()
        guard text.hasSuffix("Z"), digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        let full: String
        switch (tag, digits.count) {
        case (0x17, 12): full = (digits.prefix(2) >= "50" ? "19" : "20") + digits
        case (0x18, 14): full = String(digits)
        default: return nil
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMddHHmmss"
        return formatter.date(from: full)
    }
}

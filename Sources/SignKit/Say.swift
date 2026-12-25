import Foundation

/// A line on standard output, written at once: `print` holds its lines till the program ends when it isn't writing to a
/// terminal, so a job's log gave every step of a signing the same second (Isomer 0.78.1's).
public func say(_ line: String) {
    FileHandle.standardOutput.write(Data((line + "\n").utf8))
}

/// How long the steps of a signing take, for its log.
struct Stopwatch {
    private let clock = ContinuousClock()
    private var last: ContinuousClock.Instant

    init() { last = clock.now }

    /// The seconds since it was made, or last asked: "41 s"; "0.4 s" under ten.
    mutating func lap() -> String {
        let now = clock.now
        defer { last = now }
        return Self.words(last.duration(to: now))
    }

    static func words(_ duration: Duration) -> String {
        let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        return seconds < 9.95 ? "\((seconds * 10).rounded() / 10) s" : "\(Int(seconds.rounded())) s"
    }
}

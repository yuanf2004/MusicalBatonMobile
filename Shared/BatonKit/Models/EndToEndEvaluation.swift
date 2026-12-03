import Foundation
import Observation

/// End-to-end latency run: the user taps their intended beat on the phone while
/// conducting, and each tap is compared with when the baton's click left the
/// built-in speaker. All times are seconds on the system uptime clock (the same
/// clock as `UITouch.timestamp` and audio host time). Kept only until the next run.
@MainActor @Observable
final class EndToEndEvaluation {
    /// Same window as the beat report: half the 250 ms debounce.
    nonisolated static let matchWindowSeconds = 0.125

    enum Phase: Equatable { case idle, waitingForPractice, collecting, finished }

    enum Label: String, Sendable { case matched, missed, unmatched }

    struct Event: Equatable, Sendable {
        enum Source: String, Sendable { case tap, speaker }
        var source: Source
        /// Seconds since the run began collecting.
        var time: Double
        var label: Label
        /// Speaker minus tap for matched events, in milliseconds; positive means the sound came after the tap.
        var differenceMilliseconds: Double?
    }

    struct Result: Equatable, Sendable {
        var matched: Int
        var meanMagnitudeMilliseconds: Double
        var signedMeanMilliseconds: Double
        var p95MagnitudeMilliseconds: Double
    }

    private(set) var phase: Phase = .idle
    private(set) var taps: [Double] = []
    private(set) var sounds: [Double] = []
    private(set) var events: [Event] = []
    private(set) var result: Result?
    private(set) var message: String?
    private var start = 0.0

    var isActive: Bool { phase == .waitingForPractice || phase == .collecting }

    /// Clears the previous run and waits for practice to become ready.
    func prepare() {
        taps.removeAll(); sounds.removeAll(); events.removeAll()
        result = nil; message = nil
        phase = .waitingForPractice
    }

    func beginCollecting(at time: Double) {
        guard phase == .waitingForPractice else { return }
        start = time
        phase = .collecting
    }

    func addTap(at time: Double) {
        guard phase == .collecting, time >= start else { return }
        taps.append(time)
    }

    func addSound(at time: Double) {
        guard phase == .collecting, time >= start else { return }
        sounds.append(time)
    }

    /// Ends the run. `invalidReason` discards results, for example after the output route changed.
    func finish(invalidReason: String? = nil) {
        guard isActive else { return }
        let collected = phase == .collecting
        phase = .finished
        if let invalidReason { message = invalidReason; return }
        guard collected else { message = "Practice stopped before the baton was ready. No results."; return }
        let analysis = Self.analyze(taps: taps.map { $0 - start }, sounds: sounds.map { $0 - start })
        events = analysis.events
        result = analysis.result
        if result == nil { message = "No baton clicks landed within 125 ms of a tap." }
    }

    func cancel() {
        guard isActive else { return }
        phase = .finished
        message = "Run cancelled."
    }

    /// Pairs taps and speaker onsets closest first within the window, each used at most once.
    /// Taps without a click are beats the baton missed and are excluded from the statistics.
    nonisolated static func analyze(taps: [Double], sounds: [Double]) -> (events: [Event], result: Result?) {
        let taps = taps.sorted(), sounds = sounds.sorted()
        var candidates: [(distance: Double, t: Int, s: Int)] = []
        var lower = 0
        for (t, tap) in taps.enumerated() {
            while lower < sounds.count, sounds[lower] < tap - matchWindowSeconds { lower += 1 }
            var s = lower
            while s < sounds.count, sounds[s] <= tap + matchWindowSeconds {
                candidates.append((abs(sounds[s] - tap), t, s)); s += 1
            }
        }
        candidates.sort { ($0.distance, $0.t, $0.s) < ($1.distance, $1.t, $1.s) }
        var soundForTap = [Int?](repeating: nil, count: taps.count)
        var tapForSound = [Int?](repeating: nil, count: sounds.count)
        for c in candidates where soundForTap[c.t] == nil && tapForSound[c.s] == nil {
            soundForTap[c.t] = c.s; tapForSound[c.s] = c.t
        }

        var events: [Event] = []
        var differences: [Double] = []
        for (t, tap) in taps.enumerated() {
            if let s = soundForTap[t] {
                let difference = (sounds[s] - tap) * 1000
                differences.append(difference)
                events.append(Event(source: .tap, time: tap, label: .matched, differenceMilliseconds: difference))
            } else {
                events.append(Event(source: .tap, time: tap, label: .missed))
            }
        }
        for (s, sound) in sounds.enumerated() {
            let difference = tapForSound[s].map { (sound - taps[$0]) * 1000 }
            events.append(Event(source: .speaker, time: sound, label: difference == nil ? .unmatched : .matched,
                                differenceMilliseconds: difference))
        }
        events.sort { ($0.time, $0.source == .tap ? 0 : 1) < ($1.time, $1.source == .tap ? 0 : 1) }

        guard !differences.isEmpty else { return (events, nil) }
        let magnitudes = differences.map { abs($0) }.sorted()
        let count = Double(differences.count)
        let result = Result(matched: differences.count,
                            meanMagnitudeMilliseconds: magnitudes.reduce(0, +) / count,
                            signedMeanMilliseconds: differences.reduce(0, +) / count,
                            p95MagnitudeMilliseconds: magnitudes[Int(ceil(0.95 * count)) - 1])
        return (events, result)
    }

    /// One row per tap and speaker onset.
    func csv() -> String {
        var lines = ["time_s,source,label,difference_ms"]
        for event in events {
            let difference: String = event.differenceMilliseconds.map { String(format: "%.3f", $0) } ?? ""
            let fields: [String] = [String(format: "%.6f", event.time), event.source.rawValue, event.label.rawValue, difference]
            lines.append(fields.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    func exportCSV() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("end-to-end-latency.csv")
        try csv().write(to: file, atomically: true, encoding: .utf8)
        return file
    }
}

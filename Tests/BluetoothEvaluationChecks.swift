import Foundation

@main
struct BluetoothEvaluationChecks {
    @MainActor static func main() throws {
        let run = BluetoothEvaluation()
        run.begin("Test", at: 0)
        for (i, value) in [65535, 0, 2, 2, 1, 3].enumerated() {
            run.receive(.beat, sequence: UInt16(value), device: 0, at: Double(i))
        }
        precondition(run.rows.map(\.status) == ["first","forward","forward","duplicate","out_of_order","forward"])
        precondition(run.rows.map(\.gap) == [0,0,1,0,0,0])
        run.subscriptionEnded(.beat)
        run.receive(.beat, sequence: 40, device: 0, at: 10)
        precondition(run.rows.last?.status == "first")
        run.begin("Clock wrap", at: 10)
        // Read at baton uptime 5, beat submitted 10 ms earlier across UInt32 wrap.
        let probe = Data([1, 1, 5, 0, 0, 0, 7, 0, 251, 255, 255, 255, 0, 0, 0, 0, 0, 0])
        run.requestedTiming(at: 10.100)
        run.finishedTiming(probe + Data([123, 0]), at: 10.120)
        run.receive(.beat, sequence: 7, device: 500, at: 10.125)
        run.receive(.motion, sequence: 7, device: 500, at: 10.125, gestureMicroseconds: 29)
        run.recordAudioCue(0.4, sequence: 7)
        run.recordAudioCue(9, sequence: 7)     // only the first cue for a beat counts
        run.recordAudioCue(0.3, sequence: 99)  // no matching beat row
        run.stop()
        run.recordAudioCue(5, sequence: 7)     // ignored once stopped
        precondition(run.rows[0].audioCueMilliseconds == 0.4 && run.rows[1].audioCueMilliseconds == nil)
        precondition(abs((run.rows[0].transferMilliseconds ?? -1) - 25) < 0.001)
        precondition(abs((run.rows[0].uncertaintyMilliseconds ?? -1) - 11) < 0.001)
        precondition(run.rows[1].transferMilliseconds == nil)
        precondition(run.rows[0].detectorMicroseconds == 12.3 && run.rows[1].gestureMicroseconds == 29)
        run.demo()
        let estimates = run.rows.compactMap(\.transferMilliseconds)
        precondition(estimates.count == 100 && estimates.allSatisfy { abs($0 - 12) < 0.001 })
        precondition(!run.running && run.rows.filter { $0.kind == "motion" }.reduce(0) { $0 + $1.gap } == 9)
        precondition(run.rows.filter { $0.kind == "read" }.count == 50)
        let cues = run.rows.compactMap(\.audioCueMilliseconds)
        precondition(cues.count == run.rows.filter { $0.kind == "beat" }.count && cues.allSatisfy { (0.2...0.4).contains($0) })
        let file = try run.export()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let csv = try String(contentsOf: file, encoding: .utf8)
        precondition(csv.split(separator: "\n").count == run.rows.count + 1)
        precondition(csv.split(separator: "\n").first?.hasSuffix(",audio_cue_ms") == true)
        print("Bluetooth evaluation sequence, simulation and CSV checks passed")
    }
}

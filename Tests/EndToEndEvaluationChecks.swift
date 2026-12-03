import Foundation

@main
struct EndToEndEvaluationChecks {
    @MainActor static func main() {
        // Taps at 0, 1, 2, 3 s. Clicks 40 ms late, 20 ms early, none near 2 s (missed),
        // one 80 ms late, and a stray click at 5 s.
        let taps = [0.0, 1.0, 2.0, 3.0]
        let sounds = [0.040, 0.980, 3.080, 5.0]
        let (events, result) = EndToEndEvaluation.analyze(taps: taps, sounds: sounds)
        guard let r = result else { preconditionFailure("expected a result") }
        precondition(r.matched == 3)
        precondition(abs(r.meanMagnitudeMilliseconds - (40 + 20 + 80) / 3) < 1e-6)
        precondition(abs(r.signedMeanMilliseconds - (40 - 20 + 80) / 3) < 1e-6)
        precondition(abs(r.p95MagnitudeMilliseconds - 80) < 1e-6)
        precondition(events.count == taps.count + sounds.count)
        precondition(events.filter { $0.label == .missed }.map(\.time) == [2.0])
        precondition(events.filter { $0.label == .unmatched }.map(\.time) == [5.0])

        // Outside the 125 ms window never matches; closest pair wins over first in time.
        precondition(EndToEndEvaluation.analyze(taps: [0], sounds: [0.126]).result == nil)
        let near = EndToEndEvaluation.analyze(taps: [0, 0.1], sounds: [0.1]).result
        precondition(near?.matched == 1 && near?.meanMagnitudeMilliseconds == 0)

        // Lifecycle: nothing collects before practice is ready; results reset on the next run.
        let run = EndToEndEvaluation()
        run.prepare()
        run.addTap(at: 99)
        precondition(run.taps.isEmpty && run.isActive)
        run.beginCollecting(at: 100)
        run.addTap(at: 100.5); run.addSound(at: 100.53)
        run.addTap(at: 99.9) // before collecting began
        run.finish()
        precondition(run.phase == .finished && run.result?.matched == 1)
        precondition(abs((run.result?.signedMeanMilliseconds ?? 0) - 30) < 1e-6)
        let csv = run.csv().split(separator: "\n")
        precondition(csv.first == "time_s,source,label,difference_ms" && csv.count == 3)
        precondition(csv.contains("0.500000,tap,matched,30.000"))
        run.addTap(at: 101) // ignored after finishing
        precondition(run.taps.count == 1)
        run.prepare()
        precondition(run.result == nil && run.events.isEmpty && run.taps.isEmpty)
        run.finish(invalidReason: "route")
        precondition(run.result == nil && run.message == "route")
        print("End-to-end evaluation checks passed")
    }
}

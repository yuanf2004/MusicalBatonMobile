import Foundation
import Observation

@MainActor @Observable
final class BluetoothEvaluation {
    enum Stream: String { case beat, motion }
    struct Row {
        let kind: String
        let phone: Double
        let device: UInt32?
        let sequence: UInt16?
        let gap: Int
        let status: String
        let milliseconds: Double?
        var gestureMicroseconds: Double?
        var detectorMicroseconds: Double?
        var transferMilliseconds: Double?
        var uncertaintyMilliseconds: Double?
        /// BLE callback to the click being scheduled on the audio engine.
        var audioCueMilliseconds: Double?
    }

    private(set) var rows: [Row] = []
    private(set) var running = false
    private(set) var title = ""
    private var start = 0.0
    private var previous: [Stream: (UInt16, Double)] = [:]
    private var readStart: Double?

    private struct Submission {
        let stream: Stream
        let sequence: UInt16
        let phoneTime: Double
        let detectorMicroseconds: Double?
        let uncertainty: Double
    }
    private var submissions: [Submission] = []
    private var probeStart: Double?

    func requestedTiming(at time: Double) {
        probeStart = running ? time : nil
    }

    func finishedTiming(_ data: Data?, at time: Double) {
        defer { probeStart = nil }
        guard running, let sent = probeStart, time >= sent, time - sent <= 0.5,
              let data, data.count == 18 || data.count == 20 else { return }
        let bytes = Array(data)
        guard bytes[0] == 1 else { return }
        func word(_ i: Int) -> UInt16 {
            UInt16(bytes[i]) | UInt16(bytes[i+1]) << 8
        }
        func uptime(_ i: Int) -> UInt32 {
            UInt32(word(i)) | UInt32(word(i+2)) << 16
        }
        let midpoint = (sent + time) / 2 - start
        for (stream, mask, index) in [(Stream.beat, UInt8(1), 6), (.motion, 2, 12)] {
            guard bytes[1] & mask != 0 else { continue }
            let age = uptime(2) &- uptime(index+2)
            guard age <= 2000 else { continue }
            submissions.append(Submission(stream: stream, sequence: word(index),
                phoneTime: midpoint - Double(age)/1000,
                detectorMicroseconds: stream == .beat && bytes.count == 20 && word(18) != UInt16.max ? Double(word(18)) / 10 : nil,
                uncertainty: (time - sent)*500 + 1))
        }
    }

    func begin(_ title: String, at time: Double = ProcessInfo.processInfo.systemUptime) {
        submissions.removeAll()
        probeStart = nil
        rows.removeAll()
        previous.removeAll()
        readStart = nil
        self.title = title
        start = time
        running = true
    }

    func stop() {
        guard running else { return }
        running = false
        readStart = nil
        probeStart = nil
        // Match after capture because a read reply and notification can be delivered
        // in either order. Use the tightest clock bracket for repeated snapshots.
        for stream in [Stream.beat, .motion] {
            var indices: [UInt16: [Int]] = [:]
            for i in rows.indices where rows[i].kind == stream.rawValue && rows[i].status != "duplicate" {
                if let seq = rows[i].sequence { indices[seq, default: []].append(i) }
            }
            for sample in submissions where sample.stream == stream {
                guard let matches = indices[sample.sequence], matches.count == 1,
                      let i = matches.first else { continue }
                let delay = (rows[i].phone - sample.phoneTime) * 1000
                guard delay >= -sample.uncertainty,
                      sample.uncertainty < (rows[i].uncertaintyMilliseconds ?? .infinity) else { continue }
                rows[i].detectorMicroseconds = sample.detectorMicroseconds
                rows[i].transferMilliseconds = max(0, delay)
                rows[i].uncertaintyMilliseconds = sample.uncertainty
            }
        }
        submissions.removeAll()
    }
    func subscriptionEnded(_ stream: Stream) { previous[stream] = nil }

    func requestedRead(at time: Double) {
        if running { readStart = time }
    }

    func finishedRead(at time: Double, success: Bool) {
        guard running, let sent = readStart else { return }
        readStart = nil
        append(Row(kind: "read", phone: time-start, device: nil, sequence: nil, gap: 0,
                   status: success ? "ok" : "error", milliseconds: success ? (time-sent)*1000 : nil))
    }

    func receive(_ stream: Stream, sequence: UInt16, device: UInt32, at time: Double, gestureMicroseconds: Double? = nil) {
        guard running else { return }
        var status = "first"
        var gap = 0
        var interval: Double?
        if let (last, received) = previous[stream] {
            let delta = sequence &- last
            switch delta {
            case 0: status = "duplicate"
            case 1..<32768:
                status = "forward"
                gap = Int(delta)-1
                interval = (time-received)*1000
            default: status = "out_of_order"
            }
        }
        if status == "first" || status == "forward" { previous[stream] = (sequence,time) }
        append(Row(kind: stream.rawValue, phone: time-start, device: device, sequence: sequence,
                   gap: gap, status: status, milliseconds: interval, gestureMicroseconds: gestureMicroseconds))
    }

    /// Attaches the audio-cue time to the beat row just received for this sequence.
    func recordAudioCue(_ milliseconds: Double, sequence: UInt16) {
        guard running, let i = rows.lastIndex(where: { $0.kind == Stream.beat.rawValue && $0.sequence == sequence }),
              rows[i].audioCueMilliseconds == nil else { return }
        rows[i].audioCueMilliseconds = milliseconds
    }

    private func append(_ row: Row) {
        rows.append(row)
        if rows.count >= 20_000 { stop() }
    }

    func demo() {
        begin("Simulated run", at: 0)
        for i in 0..<1000 {
            let t = Double(i)*0.05
            if i % 100 != 99 {
                receive(.motion, sequence: UInt16(i), device: UInt32(60_000 + i*50), at: t + 0.012)
            }
            if i % 6 == 0 {
                receive(.beat, sequence: UInt16(i/6), device: UInt32(60_000 + i*50), at: t + 0.012)
                recordAudioCue(0.2 + Double(i % 5) * 0.05, sequence: UInt16(i/6))
            }
            if i % 20 == 0 {
                // Simulated sends use a baton clock 60 s ahead of the phone.
                let sent = UInt32(60_000 + i * 50)
                let lastBeat = i - i % 6
                var snapshot = Data([1, 3])
                func appendLE<T: FixedWidthInteger>(_ value: T) {
                    withUnsafeBytes(of: value.littleEndian) { snapshot.append(contentsOf: $0) }
                }
                appendLE(sent + 30)
                appendLE(UInt16(lastBeat / 6))
                appendLE(UInt32(60_000 + lastBeat * 50))
                appendLE(UInt16(i))
                appendLE(sent)
                requestedTiming(at: t + 0.025)
                finishedTiming(snapshot, at: t + 0.035)
                requestedRead(at: t)
                finishedRead(at: t+0.020+Double(i%3)*0.004, success: true)
            }
        }
        stop()
    }

    func export() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(title == "Simulated run" ? "bluetooth-simulation.csv" : "bluetooth-evaluation.csv")
        var csv = "event,phone_elapsed_s,baton_uptime_ms,sequence,missing_before,status,arrival_interval_or_read_rtt_ms,estimated_transfer_ms,clock_uncertainty_ms,firmware_detector_us,iphone_gesture_us,audio_cue_ms\n"
        // Explicit types keep this long literal cheap for the type checker.
        func field(_ value: Double?) -> String { value.map { String($0) } ?? "" }
        for r in rows {
            let device: String = r.device.map { String($0) } ?? ""
            let sequence: String = r.sequence.map { String($0) } ?? ""
            let fields: [String] = [r.kind, String(r.phone), device, sequence, String(r.gap), r.status,
                                    field(r.milliseconds), field(r.transferMilliseconds),
                                    field(r.uncertaintyMilliseconds), field(r.detectorMicroseconds),
                                    field(r.gestureMicroseconds), field(r.audioCueMilliseconds)]
            csv += fields.joined(separator: ",") + "\n"
        }
        try csv.write(to: file, atomically: true, encoding: .utf8)
        return file
    }
}

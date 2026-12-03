import SwiftUI
import UIKit

/// End-to-end latency mode on the Bluetooth Evaluation page. Starts practice,
/// collects intended-beat taps once the baton is calibrated, and compares them
/// with when each click left the built-in speaker.
struct EndToEndLatencySection: View {
    let manager: BLEManager
    @State private var file: URL?
    @State private var problem: String?
    private var latency: EndToEndEvaluation { manager.latencyEvaluation }
    static let speakerOnly = "End-to-end latency needs the iPhone's built-in speaker. Disconnect headphones and Bluetooth audio, then try again."

    var body: some View {
        Section {
            switch latency.phase {
            case .waitingForPractice:
                HStack { ProgressView(); Text(manager.conducting.status) }
                Button("Cancel", role: .destructive) { latency.cancel(); manager.setConductingMode(false) }
            case .collecting:
                Text("Conduct, and tap the pad on each beat you intend. \(latency.taps.count) taps · \(latency.sounds.count) clicks")
                    .monospacedDigit()
                BeatTapPad { latency.addTap(at: $0) }
                    .frame(height: 180)
                    .listRowInsets(EdgeInsets())
                Button("Stop and analyze") { latency.finish(); manager.setConductingMode(false) }
                    .buttonStyle(.borderedProminent)
            case .idle, .finished:
                Button("Start end-to-end run") { start() }
                    .disabled(!manager.isConnected || manager.conducting.isEnabled)
            }
            if let problem { Text(problem).foregroundStyle(.red) }
            if latency.phase == .finished { results }
        } header: { Text("End-to-end latency") } footer: {
            Text("Measures from your intended beat (your tap) to the click leaving the iPhone's built-in speaker: the speaker time is the click's first audio sample plus iOS's reported speaker output latency. Taps with no click within 125 ms are beats the baton missed and are excluded. Results are kept until the next run.")
        }
    }

    @ViewBuilder
    private var results: some View {
        if let message = latency.message { Text(message).foregroundStyle(.secondary) }
        if let result = latency.result {
            LabeledContent("Average end-to-end latency", value: String(format: "%.1f ms", result.meanMagnitudeMilliseconds))
            LabeledContent("Signed mean", value: String(format: "%+.1f ms", result.signedMeanMilliseconds))
            LabeledContent("P95", value: String(format: "%.1f ms", result.p95MagnitudeMilliseconds))
            Text("\(result.matched) matched beats. A positive signed mean means the click sounded after your tap.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if !latency.events.isEmpty {
            if let file { ShareLink("Share latency CSV", item: file) }
            else {
                Button("Prepare CSV") {
                    do { file = try latency.exportCSV(); problem = nil }
                    catch { problem = error.localizedDescription }
                }
            }
        }
    }

    private func start() {
        file = nil
        problem = nil
        guard ConductingController.outputIsBuiltInSpeaker else { problem = Self.speakerOnly; return }
        latency.prepare()
        manager.setConductingMode(true)
        if !manager.conducting.isEnabled {
            latency.cancel()
            problem = manager.conducting.error ?? "Could not start practice."
        }
    }
}

/// Run lifecycle, applied to the whole page: Form sections are lazy, so handlers on
/// the section itself would stop firing when it scrolls off-screen.
struct EndToEndLatencyLifecycle: ViewModifier {
    let manager: BLEManager
    private var latency: EndToEndEvaluation { manager.latencyEvaluation }

    func body(content: Content) -> some View {
        content
            .onChange(of: manager.conducting.isReady) { _, ready in
                guard ready, latency.phase == .waitingForPractice else { return }
                let run = latency
                let monitoring = manager.conducting.monitorSpeaker { time in
                    Task { @MainActor in run.addSound(at: time) }
                }
                if monitoring {
                    latency.beginCollecting(at: ProcessInfo.processInfo.systemUptime)
                } else {
                    latency.finish(invalidReason: EndToEndLatencySection.speakerOnly)
                    manager.setConductingMode(false)
                }
            }
            .onChange(of: manager.conducting.isEnabled) { _, enabled in
                guard !enabled, latency.isActive else { return }
                // Practice stopped elsewhere (route change, interruption, disconnect, background).
                latency.finish(invalidReason: ConductingController.outputIsBuiltInSpeaker ? nil : EndToEndLatencySection.speakerOnly)
            }
            .onDisappear {
                guard latency.isActive else { return }
                latency.cancel()
                manager.setConductingMode(false)
            }
    }
}

/// Registers each finger at touch-down using the touch's own hardware timestamp,
/// which shares the system uptime clock with audio host time. Silent by design.
private struct BeatTapPad: UIViewRepresentable {
    let onTap: (TimeInterval) -> Void

    func makeUIView(context: Context) -> PadView {
        let view = PadView()
        view.onTap = onTap
        return view
    }

    func updateUIView(_ view: PadView, context: Context) { view.onTap = onTap }

    final class PadView: UIView {
        var onTap: ((TimeInterval) -> Void)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isMultipleTouchEnabled = true
            backgroundColor = UIColor(BatonTheme.ultramarine)
            isAccessibilityElement = true
            accessibilityLabel = "Beat tap pad"
            accessibilityHint = "Tap on each beat you intend."
            accessibilityTraits = [.button, .allowsDirectInteraction]
            let label = UILabel()
            label.text = "Tap on the beat"
            label.textColor = .white
            label.font = .preferredFont(forTextStyle: .title2)
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            NSLayoutConstraint.activate([label.centerXAnchor.constraint(equalTo: centerXAnchor),
                                         label.centerYAnchor.constraint(equalTo: centerYAnchor)])
        }

        required init?(coder: NSCoder) { nil }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            for touch in touches { onTap?(touch.timestamp) }
            alpha = 0.7
            UIView.animate(withDuration: 0.15, delay: 0.05) { self.alpha = 1 }
        }

        override func accessibilityActivate() -> Bool {
            onTap?(ProcessInfo.processInfo.systemUptime)
            return true
        }
    }
}

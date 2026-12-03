import SwiftUI
import CoreBluetooth

@main
struct BatonApp: App {
    var body: some Scene {
        WindowGroup { BatonOpeningView() }
    }
}

struct PracticeView: View {
    @State private var session = ProductSession()
    @State private var preview = SoundPreview()
    private var manager: BLEManager { session.manager }
    @State private var showingConnection = false
    @State private var showingPreferences = false
    @State private var recordNextSession = false
    @State private var recordingPreferenceLoaded = false
    @State private var showingRecordingSave = false
    @Environment(\.scenePhase) private var scenePhase

    private var canConduct: Bool {
        manager.isConnected && !manager.isDisconnecting && !manager.isDiscoveringServices &&
        manager.batonBeatCharacteristic != nil && manager.batonSettingsCharacteristic != nil &&
        manager.conductingProfiles.selected != nil && !manager.isRenamingBaton
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Make music\nwith your movement.")
                            .font(BatonTheme.serif(48, relativeTo: .largeTitle))
                            .foregroundStyle(BatonTheme.ultramarine)
                        Text("Connect your baton, find your sound, and start conducting.")
                            .foregroundStyle(.secondary)
                    }
                    connectionCard
                    if manager.isConnected { healthCard }
                    practiceCard
                    NavigationLink { RecordingsView(store: session.recordings) } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "waveform.badge.plus").font(.title2)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Recordings").font(BatonTheme.serif(28, relativeTo: .title2))
                                Text("Play, edit, export, or create a touchpad recording")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer(); Image(systemName: "chevron.right")
                        }.padding(20).background(BatonTheme.surface, in: RoundedRectangle(cornerRadius: 24))
                    }.buttonStyle(BatonPressStyle()).disabled(manager.conducting.isEnabled)
                    Button { showingPreferences = true } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "slider.horizontal.3").font(.title2)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Your Sound").font(BatonTheme.serif(28, relativeTo: .title2))
                                Text(manager.conductingProfiles.selected.map {
                                    "\($0.otherBeatSound.title.capitalized) · \($0.sensitivity.title)"
                                } ?? "Choose a sound and sensitivity")
                                .font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                        }
                        .padding(20)
                        .background(BatonTheme.surface, in: RoundedRectangle(cornerRadius: 24))
                    }
                    .buttonStyle(BatonPressStyle())
                    .disabled(manager.conducting.isEnabled)
                    Button("Test Current Sound", systemImage: "speaker.wave.2") {
                        if let profile = manager.conductingProfiles.selected { preview.play(profile.otherBeatSound) }
                    }
                    .disabled(manager.conducting.isEnabled || manager.conductingProfiles.selected == nil)
                    if let error = preview.error { Text(error).font(.footnote).foregroundStyle(.red) }
                    Text("Keep the app open while you practice. Sound plays through your current audio output; starting practice pauses other media.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .padding(24)
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity)
            }
            .background(BatonTheme.canvas)
            .navigationTitle("Musical Baton")
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("Musical Baton").font(BatonTheme.serif(26, relativeTo: .title2))
                        .foregroundStyle(BatonTheme.ultramarine)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { showingPreferences = true } label: { Image(systemName: "music.note") }
                        .accessibilityLabel("Sound preferences")
                        .disabled(manager.conducting.isEnabled)
                    NavigationLink { SettingsView(session: session) } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Settings")
                    NavigationLink { HelpView() } label: { Image(systemName: "questionmark.circle") }
                        .accessibilityLabel("Help")
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .tint(BatonTheme.ultramarine)
        .sheet(isPresented: $showingConnection) {
            ConnectionView(session: session)
        }
        .sheet(isPresented: $showingPreferences) {
            NavigationStack { SoundPreferencesView(store: manager.conductingProfiles,
                                                   isPracticing: manager.conducting.isEnabled) }
        }
        .sheet(isPresented: $showingRecordingSave) {
            if let recording = session.recordings.recoveredDraft {
                NavigationStack { RecordingSaveView(store: session.recordings, recording: recording) }
                    .interactiveDismissDisabled()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            manager.remotePracticeAllowed = phase == .active && !showingRecordingSave
            if phase != .active {
                manager.stopConducting(reason: "Practice paused. Tap Start practice when you return.")
                session.stopScanning()
                preview.stop()
            }
        }
        .onChange(of: manager.isConnected) { _, _ in session.connectionChanged() }
        .onChange(of: manager.conducting.isReady) { _, ready in
            // The end-to-end latency run starts practice from Bluetooth Evaluation; don't record it.
            guard ready, recordNextSession, !session.recordings.isCapturing, !manager.latencyEvaluation.isActive,
                  let sound = manager.conducting.activeProfile?.otherBeatSound else { return }
            manager.recordingEvaluation.begin("Recorded practice")
            session.recordings.beginCapture(sound: sound, startedAt: ProcessInfo.processInfo.systemUptime)
        }
        .onChange(of: manager.conducting.isEnabled) { old, enabled in
            guard old, !enabled, session.recordings.isCapturing else { return }
            if session.finishRecording() != nil { showingRecordingSave = true }
        }
        .onChange(of: manager.batonMotionCharacteristic?.value) { _, _ in session.motionReceived() }
        .onChange(of: showingRecordingSave) { _, showing in
            manager.remotePracticeAllowed = scenePhase == .active && !showing
        }
        .task {
            if !recordingPreferenceLoaded {
                recordNextSession = session.preferences.recordSessionsByDefault
                recordingPreferenceLoaded = true
                if session.recordings.recoveredDraft != nil { showingRecordingSave = true }
            }
            manager.remotePracticeAllowed = scenePhase == .active && !showingRecordingSave
            while !Task.isCancelled {
                session.tick()
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
        .onChange(of: scenePhase) { _, phase in if phase == .active { session.tick() } }
        .alert("Connection needs attention", isPresented: Binding(
            get: { manager.errorMessage != nil },
            set: { if !$0 { manager.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { manager.errorMessage = nil }
        } message: { Text(manager.errorMessage ?? "") }
    }

    private var connectionCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(manager.isConnected ? "Baton connected" : "Connect your baton",
                  systemImage: manager.isConnected ? "checkmark.circle.fill" : "antenna.radiowaves.left.and.right")
                .font(BatonTheme.serif(28, relativeTo: .title2))
                .foregroundStyle(manager.isConnected ? Color.green : BatonTheme.ultramarine)
            if manager.isConnected {
                Text(session.deviceName).foregroundStyle(.secondary)
                if manager.isDiscoveringServices {
                    ProgressView("Getting your baton ready…")
                } else if !canConduct {
                    Text("This baton isn't ready for practice. Check that it has the current Musical Baton firmware and a saved sound profile.")
                        .foregroundStyle(.secondary)
                }
                Button(manager.isDisconnecting ? "Disconnecting…" : "Disconnect", role: .destructive) {
                    manager.disconnect()
                }.disabled(manager.isDisconnecting)
            } else {
                if let notice = session.notice { Text(notice).font(.callout).foregroundStyle(.secondary) }
                Text("Press your baton's button three times. Its blinking light means it is ready to connect.")
                    .foregroundStyle(.secondary)
                Button("Find My Baton", systemImage: "magnifyingglass") { showingConnection = true }
                    .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(22)
        .background(BatonTheme.surface, in: RoundedRectangle(cornerRadius: 24))
        .overlay { RoundedRectangle(cornerRadius: 24).strokeBorder(BatonTheme.ultramarine.opacity(0.10)) }
    }

    private var healthCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            let charging = manager.batteryCharging == true
            let batteryLabel = manager.batteryPercentage.map {
                charging ? "Charging · \($0)% (estimated)" : "Battery: \($0)% (estimated)"
            } ?? (charging ? "Charging · level unavailable" : "Battery unavailable")
            Label(batteryLabel, systemImage: charging ? "battery.100percent.bolt" : "battery.100percent")
                .foregroundStyle(charging ? Color.green :
                    (manager.batteryPercentage.map { $0 >= 70 ? Color.green : ($0 >= 30 ? Color.orange : Color.red) } ?? Color.secondary))
            Text("Baton Health").font(BatonTheme.serif(28, relativeTo: .title2))
                .foregroundStyle(BatonTheme.ultramarine)
            Label(manager.isDisconnecting ? "Disconnecting" : "Connected", systemImage: "antenna.radiowaves.left.and.right")
            Label(manager.batonPracticeState == .idle ? "Low-power idle" :
                    (session.motionIsFresh ? "Receiving motion" : "Waiting for motion"),
                  systemImage: manager.batonPracticeState == .idle ? "leaf" :
                    (session.motionIsFresh ? "waveform.path" : "clock"))
                .foregroundStyle(.secondary)
            if let remaining = session.connectionRemaining {
                LabeledContent("Time Remaining", value: "\(remaining / 60)m \(remaining % 60)s")
                    .font(.subheadline)
            }
            NavigationLink("View Baton Details") { BatonDetailsView(session: session) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(22)
        .background(BatonTheme.surface, in: RoundedRectangle(cornerRadius: 24))
    }

    private var practiceCard: some View {
        VStack(spacing: 20) {
            Image(systemName: manager.conducting.isEnabled && manager.batonPracticeState == .calibrating
                  ? "pause.fill" : (manager.conducting.isReady ? "waveform" : "music.note"))
                .font(.system(size: 48)).foregroundStyle(BatonTheme.ultramarine)
                .accessibilityHidden(true)
            Text(manager.conducting.isEnabled && manager.batonPracticeState == .calibrating
                 ? "Hold still to calibrate"
                 : (manager.conducting.isReady ? "Follow your rhythm" : "Ready when you are"))
                .font(BatonTheme.serif(34, relativeTo: .title))
                .foregroundStyle(BatonTheme.ultramarine)
            Text(manager.conducting.isEnabled
                 ? (manager.conducting.isReady ? "Hold still for a moment, then conduct. Each accepted stroke plays your sound." : (manager.batonPracticeState == .calibrating
                    ? "Keep the baton still for a second. Beat tracking starts when calibration finishes."
                    : "Preparing your baton and sound…"))
                 : "Choose a comfortable grip and give yourself room to move.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            if let error = manager.conducting.error {
                Text(error).font(.callout).foregroundStyle(.red)
            }
            if manager.conducting.isEnabled {
                Text("\(manager.conducting.beatCount)")
                    .font(.system(size: 52, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text("beats played").foregroundStyle(.secondary)
                Button("Try Your Sound", systemImage: "speaker.wave.2") {
                    manager.conducting.testSound()
                }.disabled(!manager.conducting.isReady)
            }
            Toggle(isOn: $recordNextSession) {
                HStack {
                    Label("Record This Session", systemImage: "record.circle")
                    TermHelpButton(title: "Record This Session", message: "Stores the timing and sound of beats you actually hear. It does not record microphone audio or change live conducting.")
                }
            }
            .disabled(manager.conducting.isEnabled)
            Text(recordNextSession ? "Only beats you hear will be saved. You'll name the recording when practice stops." : "Practice starts immediately without saving beats.")
                .font(.footnote).foregroundStyle(.secondary)
            Button {
                preview.stop()
                session.tick()
                manager.setConductingMode(!manager.conducting.isEnabled)
            } label: {
                Text(manager.conducting.isEnabled ? "Stop Practice" : "Start Practice")
                    .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!manager.conducting.isEnabled && !canConduct)
        }
        .frame(maxWidth: .infinity)
        .padding(24)
        .background(BatonTheme.surface, in: RoundedRectangle(cornerRadius: 24))
        .overlay { RoundedRectangle(cornerRadius: 24).strokeBorder(BatonTheme.ultramarine.opacity(0.10)) }
    }
}

private struct ConnectionView: View {
    let session: ProductSession
    private var manager: BLEManager { session.manager }
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Triple-press the baton button, then choose your baton below. If its light stops blinking, triple-press again.")
                    Label(manager.bluetoothStatus, systemImage: "antenna.radiowaves.left.and.right")
                }
                Section("Nearby Batons") {
                    if let device = manager.activeDevice {
                        ProgressView("Connecting to \(device.name)…")
                        Button("Cancel Connection", role: .cancel) { manager.disconnect() }
                            .disabled(manager.isDisconnecting)
                    } else {
                        ForEach(manager.devices.filter(\.isConnectable)) { device in
                            Button { session.connect(device) } label: {
                                Label(device.name, systemImage: "music.note")
                            }
                        }
                        if manager.devices.isEmpty {
                            Text(manager.isScanning ? "Looking for your baton…" : "No baton found yet.")
                                .foregroundStyle(.secondary)
                        }
                        Button(manager.isScanning ? "Stop Searching" : "Search Again") {
                            if manager.isScanning { session.stopScanning() }
                            else { search() }
                        }.disabled(manager.bluetoothState != .poweredOn)
                    }
                    if let notice = session.notice { Text(notice).foregroundStyle(.secondary) }
                    if let error = manager.errorMessage { Text(error).foregroundStyle(.red) }
                }
            }
            .scrollContentBackground(.hidden)
            .background(BatonTheme.canvas)
            .navigationTitle("Find Your Baton")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("Find Your Baton").font(BatonTheme.serif(26, relativeTo: .title2))
                        .foregroundStyle(BatonTheme.ultramarine)
                }
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
        }
        .tint(BatonTheme.ultramarine)
        .onAppear { search() }
        .onChange(of: manager.bluetoothState) { _, state in
            if state == .poweredOn { search() }
        }
        .onChange(of: manager.isConnected) { _, connected in
            if connected { dismiss() }
        }
        .onDisappear {
            session.stopScanning()
            if !manager.isConnected { manager.disconnect() }
        }
    }

    private func search() {
        session.startScanning()
    }
}

struct SoundPreferencesView: View {
    let store: ConductingProfileStore
    var isPracticing = false
    @State private var draft = ConductingProfile(name: "My sound")
    @State private var preview = SoundPreview()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Form {
            Section("Your Sound") {
                TextField("Name", text: $draft.name)
                Picker(selection: Binding(get: { draft.otherBeatSound }, set: { draft.otherBeatSound = $0; preview.play($0) })) {
                    ForEach(ClickVoice.allCases) { Text($0.title.capitalized).tag($0) }
                } label: { HStack { Text("Sound"); TermHelpButton(title: "Sound", message: "The generated sound played for each accepted beat and used later for recording playback and export.") } }
                Button("Test Sound", systemImage: "speaker.wave.2") { preview.play(draft.otherBeatSound) }
                Text("Preview any sound without connecting a baton. The selected sound plays on every accepted beat.")
                    .font(.footnote).foregroundStyle(.secondary)
                Picker(selection: $draft.sensitivity) {
                    ForEach(DetectionSensitivity.allCases) { Text($0.title.capitalized).tag($0) }
                } label: { HStack { Text("Movement"); TermHelpButton(title: "Movement sensitivity", message: "Controls how deliberate a baton stroke must be before it is accepted. Recording does not modify this behavior.") } }
                Text("Choose Gentle for smaller movements or Deliberate for firmer strokes.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .disabled(isPracticing)
            if isPracticing {
                Text("Stop practice on Home before changing your sound or sensitivity.").foregroundStyle(.secondary)
            }
            if let error = preview.error { Text(error).foregroundStyle(.red) }
            if let error = store.error { Text(error).foregroundStyle(.red) }
        }
        .batonPage("Your Sound")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { if store.save(draft) { dismiss() } }.disabled(!draft.isValid || isPracticing)
            }
        }
        .tint(BatonTheme.ultramarine)
        .onAppear { if let selected = store.selected { draft = selected } }
        .onDisappear { preview.stop() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { preview.stop() } }
    }
}

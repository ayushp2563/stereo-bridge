import AppKit
import Combine
import StereoBridgeCore
import SwiftUI

struct BridgeView: View {
    @State private var session = BridgeSession()

    private let outputTimer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()
    private let signalTimer = Timer.publish(every: 0.125, on: .main, in: .common).autoconnect()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                hero
                sourceSection
                soundSection
                outputsSection
            }
            .padding(24)
            .frame(maxWidth: 850)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            TransportBar(session: session)
        }
        .frame(minWidth: 610, minHeight: 535)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { session.refreshOutputs() }
        .onDisappear { session.stop() }
        .onReceive(outputTimer) { _ in session.refreshOutputs() }
        .onReceive(signalTimer) { _ in session.pollStatus() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            session.stop()
        }
    }

    private var hero: some View {
        HStack(spacing: 17) {
            Image(systemName: "waveform")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(BridgePalette.mint)
                .frame(width: 56, height: 56)
                .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text("Stereo Bridge")
                    .font(.system(size: 28, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("Play one audio source across separate speakers.")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.78))
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(20)
        .background {
            RoundedRectangle(cornerRadius: 18)
                .fill(
                    LinearGradient(
                        colors: [BridgePalette.navy, BridgePalette.deepTeal],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                )
        }
    }

    private var sourceSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Source")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            HStack(spacing: 10) {
                SourceChoice(
                    title: "Mac Audio / AirPlay",
                    subtitle: "Capture audio playing on this Mac",
                    icon: "airplay.audio",
                    isSelected: session.source == .systemAudio
                ) { session.chooseSource(.systemAudio) }
                SourceChoice(
                    title: "Speaker Test",
                    subtitle: "Check channels or speaker timing",
                    icon: "waveform",
                    isSelected: session.source != .systemAudio
                ) {
                    if session.source == .systemAudio {
                        session.chooseSource(.testTone)
                    }
                }
            }
            .disabled(session.isRunning)

            if session.source == .systemAudio {
                Toggle("Capture all Mac outputs (adds delay)", isOn: Binding(
                    get: { session.captureAllOutputs },
                    set: { session.setCaptureAllOutputs($0) }
                ))
                .disabled(session.isRunning)
                .help("Leave off for lower latency on the Mac’s current sound output. Turn on if your app sends audio to a different output.")

                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: "iphone")
                        .accessibilityHidden(true)
                    Text(
                        "For iPhone audio, turn on AirPlay Receiver under General → AirDrop & Handoff, "
                            + "then choose this Mac in the iPhone’s AirPlay picker."
                    )
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 6)
                    SettingsLink("AirPlay Settings", pane: "com.apple.AirDrop-Handoff-Settings.extension")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            } else {
                Picker("Speaker test", selection: Binding(
                    get: { session.source },
                    set: { session.chooseSource($0) }
                )) {
                    Text("Channel Check").tag(BridgeSource.testTone)
                    Text("Sync Pulse").tag(BridgeSource.syncPulse)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .disabled(session.isRunning)

                let hint = session.source == .syncPulse
                    ? "A short pulse reaches all enabled outputs. If you hear two hits, add delay to the speaker you hear first."
                    : "The tone switches between Left and Right. With Movie Surround on, Center stays nearly silent because neither tone is in the middle."
                Label(hint, systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var soundSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Sound")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            VStack(alignment: .leading, spacing: 11) {
                SoundRow(title: "Movie Surround",
                         detail: "Moves dialogue to Center, widens the stereo speakers, and adds room ambience.") {
                    Toggle("Movie Surround", isOn: Binding(
                        get: { session.movieEnabled },
                        set: { session.setMovieEnabled($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }
                if session.movieEnabled {
                    HStack(spacing: 10) {
                        Text("Subtle")
                        Slider(value: Binding(
                            get: { session.movieStrength },
                            set: { session.setMovieStrength($0) }
                        ), in: 0.1...1) { Text("Movie Surround strength") }
                        .labelsHidden()
                        .accessibilityValue("\(Int((session.movieStrength * 100).rounded())) percent")
                        Text("Wide")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .controlSize(.small)
                    Label(session.layoutHint, systemImage: "info.circle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                SoundRow(title: "Video mode",
                         detail: "Makes Stereo Bridge Video the Mac’s sound output and reports the speaker delay, so a browser can hold the picture until the sound is heard.") {
                    Toggle("Video mode", isOn: Binding(
                        get: { session.videoMode },
                        set: { session.setVideoMode($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(session.isRunning || session.isStarting)
                }
                Divider()
                SoundRow(title: "Auto Sync", detail: syncDetail) {
                    HStack(spacing: 8) {
                        if session.isSyncing { ProgressView().controlSize(.small) }
                        Button(session.isSyncing ? "Listening…" : "Auto Sync", action: session.autoSync)
                            .disabled(!session.canSync)
                    }
                }
                if let failure = session.syncFailure {
                    Notice(title: failure.title, message: failure.message)
                }
                Toggle("Run Auto Sync every time the bridge starts", isOn: Binding(
                    get: { session.syncsOnStart },
                    set: { session.setSyncsOnStart($0) }
                ))
                .font(.callout)
            }
            .padding(12)
            .background(.background, in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(.quaternary)
                    .allowsHitTesting(false)
            }
        }
    }

    private var syncDetail: String {
        if session.isSyncing { return "Playing test chirps through each speaker. Your audio is muted for a few seconds." }
        if session.syncReport?.delays != nil {
            var aligned = "Speakers are aligned. Run it again if you move or reconnect one."
            if session.videoMode, session.source == .systemAudio, session.videoLatencyMilliseconds > 0 {
                aligned += " Video mode is holding the picture by \(session.videoLatencyMilliseconds) ms. Pause and play the video again if the picture is still ahead of the sound."
            } else if let output = session.preferredVideoOutput {
                aligned += " For video, turn on Video mode, or stop, choose \(output.name) as the Mac’s sound output, and start again."
            }
            return aligned
        }
        if session.isRunning, session.videoMode, session.source == .systemAudio, session.videoLatencyMilliseconds > 0 {
            return "Video mode is holding the picture by \(session.videoLatencyMilliseconds) ms. Pause and play the video again if the picture is still ahead of the sound."
        }
        if session.isRunning, session.activeOutputs.count > 1 {
            return "Put the Mac where you sit. It uses the microphone to measure and line up the speakers."
        }
        return "Start the bridge with two or more speakers to line them up with the Mac’s microphone."
    }

    private var outputsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Outputs")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text("\(session.selectedIDs.count) selected")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(.quaternary, in: Capsule())
                Spacer()
                SettingsLink("Bluetooth Settings", pane: "com.apple.BluetoothSettings")
            }

            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(session.isRunning
                    ? "The meters show audio sent to macOS, not what the speakers play."
                    : "Pair and connect each Bluetooth speaker in System Settings, then enable it below.")
                    .foregroundStyle(.secondary)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if session.hasAddedDelay {
                    Button("Reset Added Delay", action: session.resetDelays)
                        .buttonStyle(.link)
                        .font(.callout)
                        .fixedSize()
                }
            }

            if let message = session.discoveryError {
                Notice(title: "Couldn’t refresh outputs", message: message)
            }
            if let warning = session.bluetoothWarning {
                Notice(title: "Several Bluetooth speakers", message: warning)
            }

            if session.visibleOutputs.isEmpty && session.discoveryError == nil {
                VStack(spacing: 6) {
                    Image(systemName: "speaker.wave.2")
                        .font(.title2)
                        .accessibilityHidden(true)
                    Text("No connected outputs")
                        .font(.headline)
                    Text("Connected audio devices will appear here automatically.")
                        .font(.callout)
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(22)
                .background(.background, in: RoundedRectangle(cornerRadius: 12))
            }

            ForEach(session.visibleOutputs) { output in
                OutputCard(output: output, session: session)
            }
        }
    }
}

private struct SourceChoice: View {
    let title: String
    let subtitle: String
    let icon: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .frame(width: 29)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.subheadline.weight(.semibold))
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .accessibilityHidden(true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background, in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(
                        isSelected ? Color.accentColor : Color(nsColor: .separatorColor),
                        lineWidth: isSelected ? 1.5 : 1
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityHint(subtitle)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct OutputCard: View {
    let output: AudioOutput
    let session: BridgeSession

    private var selected: Bool { session.selectedIDs.contains(output.id) }
    private var connected: Bool { session.isConnected(output.id) }
    private var settings: SpeakerSettings { session.settings(for: output.id) }
    private var signal: SpeakerSignal? { session.signals[output.id] }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Image(systemName: output.isBluetooth ? "hifispeaker" : "speaker.wave.2")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(selected && connected ? Color.accentColor : Color.secondary)
                    .frame(width: 32, height: 32)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(output.name)
                        .font(.subheadline.weight(.semibold))
                    Text(details)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                Spacer()
                if selected, session.isRunning {
                    if let signal {
                        HStack(spacing: 5) {
                            if signal.buffers == .available, session.soloID == nil || session.soloID == output.id {
                                SignalMeter(level: signal.level, segments: 6)
                                    .accessibilityLabel("Audio sent to \(output.name)")
                            }
                            Text(signalLabel(signal))
                                .font(.caption)
                                .foregroundStyle(signal.buffers == .missing ? Color.orange : Color.secondary)
                        }
                        .help("This is an output from the app. It does not confirm that the speaker played it.")
                    }
                    if session.activeOutputs.count > 1 {
                        Button(session.soloID == output.id ? "Unsolo" : "Solo") {
                            session.toggleSolo(output.id)
                        }
                        .controlSize(.small)
                        .disabled(!connected)
                        .accessibilityLabel("\(session.soloID == output.id ? "Unsolo" : "Solo") \(output.name)")
                        .help("Listen to this speaker alone without losing the other settings.")
                    }
                }
                Toggle(isOn: Binding(
                    get: { selected },
                    set: { session.select(output.id, enabled: $0) }
                )) {
                    Text("Enable \(output.name)")
                }
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(session.isRunning || !connected)
            }

            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Picker("Channel for \(output.name)", selection: setting(\.channel)) {
                    Text("Left").tag(SpeakerChannel.left)
                    Text("Center").tag(SpeakerChannel.center)
                    Text("Right").tag(SpeakerChannel.right)
                    Text("Both").tag(SpeakerChannel.both)
                    Text("Surround").tag(SpeakerChannel.surround)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .help("Center plays dialogue and bass. Both keeps stereo and suits a linked pair. Surround plays only ambience, for a speaker behind or beside you.")

                HStack(alignment: .top, spacing: 18) {
                    SettingColumn("Volume", value: "\(Int((settings.volume * 100).rounded()))%") {
                        Slider(value: volume, in: 0...1) {
                            Text("Volume for \(output.name)")
                        }
                        .labelsHidden()
                        .accessibilityValue("\(Int((settings.volume * 100).rounded())) percent")
                    }

                    SettingColumn("Added delay", value: "\(settings.delayMilliseconds) ms") {
                        Slider(value: delay, in: 0...500) {
                            Text("Added delay for \(output.name)")
                        }
                        .labelsHidden()
                        .accessibilityValue("\(settings.delayMilliseconds) milliseconds")
                    }

                    SettingColumn("Bass", value: decibelLabel(settings.bassDecibels)) {
                        ToneSlider(name: "Bass for \(output.name)", value: setting(\.bassDecibels))
                    }

                    SettingColumn("Treble", value: decibelLabel(settings.trebleDecibels)) {
                        ToneSlider(name: "Treble for \(output.name)", value: setting(\.trebleDecibels))
                    }
                }
            }
            .controlSize(.small)
            .disabled(!selected || !connected)
        }
        .padding(12)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(.quaternary)
                .allowsHitTesting(false)
        }
    }

    private func decibelLabel(_ value: Int) -> String {
        value > 0 ? "+\(value) dB" : "\(value) dB"
    }

    private var details: String {
        guard connected else { return "Disconnected" }
        let transport = output.isBluetooth ? "Bluetooth" : "Mac audio output"
        let channels = output.channelCount == 1 ? "1 channel" : "\(output.channelCount) channels"
        if let rate = output.sampleRate {
            let kilohertz = (Double(rate) / 1_000).formatted(.number.precision(.fractionLength(0...1)))
            return "\(transport) · \(channels) · \(kilohertz) kHz\(measuredLatency)"
        }
        return "\(transport) · \(channels)\(measuredLatency)"
    }

    private var measuredLatency: String {
        guard let timing = session.syncReport?.timings[output.id] else { return "" }
        let milliseconds = Int(timing.latencyMilliseconds.rounded())
        return switch timing.quality {
        case .steady: " · measured \(milliseconds) ms"
        case .unsteady: " · unsteady delay"
        case .notHeard: " · not heard"
        }
    }

    private func signalLabel(_ signal: SpeakerSignal) -> String {
        switch signal.buffers {
        case .missing: return "No output buffers"
        case .starting: return "Opening output"
        case .available:
            if let solo = session.soloID, solo != output.id { return "Muted by Solo" }
            return signal.level >= SignalMeter.threshold ? "Sending audio" : "No audio sent"
        }
    }

    private func setting<Value>(_ keyPath: WritableKeyPath<SpeakerSettings, Value>) -> Binding<Value> {
        Binding(
            get: { session.settings(for: output.id)[keyPath: keyPath] },
            set: { session.set($0, for: keyPath, on: output.id) }
        )
    }

    // Round here instead of passing `step`: a stepped slider lays out a tick mark
    // for every step on each meter update, which keeps a CPU core busy.
    private var volume: Binding<Double> {
        Binding(
            get: { settings.volume },
            set: { session.set(($0 * 100).rounded() / 100, for: \.volume, on: output.id) }
        )
    }

    private var delay: Binding<Double> {
        Binding(
            get: { Double(settings.delayMilliseconds) },
            set: { session.set(Int($0.rounded()), for: \.delayMilliseconds, on: output.id) }
        )
    }
}

private struct ToneSlider: View {
    let name: String
    @Binding var value: Int

    var body: some View {
        Slider(value: Binding(get: { Double(value) }, set: { value = Int($0.rounded()) }),
               in: Double(SpeakerSettings.toneRange.lowerBound)...Double(SpeakerSettings.toneRange.upperBound)) {
            Text(name)
        }
        .labelsHidden()
        .accessibilityValue("\(value) decibels")
    }
}

private struct SoundRow<Control: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let control: Control

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            control
        }
    }
}

private struct SettingColumn<Content: View>: View {
    let title: String
    let value: String?
    let content: Content

    init(_ title: String, value: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.value = value
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer(minLength: 4)
                if let value {
                    Text(value).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .font(.caption.weight(.medium))
            .accessibilityHidden(true)
            content
        }
        .frame(maxWidth: .infinity)
    }
}

private struct TransportBar: View {
    let session: BridgeSession

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let failure = session.failure {
                Notice(title: failure.title, message: failure.message)
            } else if let notice = session.notice {
                Notice(title: notice.title, message: notice.message)
            }

            HStack(spacing: 14) {
                SignalMeter(level: session.inputLevel)
                VStack(alignment: .leading, spacing: 2) {
                    Text(statusTitle).font(.subheadline.weight(.semibold))
                    Text(statusDetail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 8)
                if session.isRunning {
                    Button("Stop", systemImage: "stop.fill", action: session.stop)
                        .buttonStyle(.bordered)
                        .keyboardShortcut(".")
                } else {
                    Button(session.isStarting ? "Starting…" : "Start", systemImage: "play.fill", action: session.start)
                        .buttonStyle(.borderedProminent)
                        .disabled(!session.canStart)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .controlSize(.large)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 13)
        .frame(maxWidth: 850)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial)
        .overlay(alignment: .top) { Divider() }
    }

    private var statusTitle: String {
        if session.isRunning {
            return session.inputLevel >= SignalMeter.threshold ? "Signal detected" : "Waiting for audio"
        }
        return "Bridge stopped"
    }

    private var statusDetail: String {
        if session.isRunning {
            let count = session.activeOutputs.count
            let destination = count == 1 ? "1 output" : "\(count) outputs"
            switch session.capturePath {
            case .currentOutput(let name):
                let video = session.videoMode && name == VideoClock.deviceName
                    ? " · Video mode \(session.videoLatencyMilliseconds) ms"
                    : ""
                return "\(destination) · Lower-latency capture from \(name)\(video)"
            case .allOutputs:
                return session.captureAllOutputs
                    ? "\(destination) · Capturing all Mac outputs"
                    : "\(destination) · Using all-output capture; current output did not support direct capture"
            case .videoClock:
                let video = session.videoMode ? " · Video mode \(session.videoLatencyMilliseconds) ms" : ""
                return "\(destination) · Capturing Stereo Bridge Video\(video)"
            case nil: break
            }
            return "\(destination) · Stop to change source or selected outputs."
        }
        if session.isStarting { return "Starting the selected speakers." }
        if session.discoveryError != nil { return "Waiting for the audio device list to refresh." }
        return session.selectedIDs.isEmpty ? "Enable an output to start." : "Ready to route to the selected outputs."
    }
}

private struct SignalMeter: View {
    let level: Double
    var segments: Int = 12
    static let threshold = 0.005

    var body: some View {
        let lit = level < Self.threshold ? 0 : Int((level * Double(segments)).rounded(.up))
        HStack(spacing: 3) {
            ForEach(0..<segments, id: \.self) { segment in
                Capsule()
                    .fill(segment < lit ? Color.accentColor : Color.secondary.opacity(0.24))
                    .frame(width: 4, height: 18)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Input signal level")
        .accessibilityValue("\(Int((level * 100).rounded())) percent")
    }
}

private struct Notice: View {
    let title: String
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.semibold)
                Text(message)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct SettingsLink: View {
    let title: String
    let pane: String
    @Environment(\.openURL) private var openURL

    init(_ title: String, pane: String) {
        self.title = title
        self.pane = pane
    }

    var body: some View {
        Button(title, systemImage: "arrow.up.right") {
            guard let url = URL(string: "x-apple.systempreferences:\(pane)") else { return }
            openURL(url)
        }
        .buttonStyle(.link)
        .font(.callout)
        .fixedSize()
    }
}

private enum BridgePalette {
    static let navy = Color(red: 0.08, green: 0.14, blue: 0.22)
    static let deepTeal = Color(red: 0.09, green: 0.29, blue: 0.30)
    static let mint = Color(red: 0.51, green: 0.94, blue: 0.86)
}

import AVFoundation
import Foundation
import Observation
import StereoBridgeCore

@MainActor
@Observable
final class BridgeSession {
    struct Failure {
        let title: String
        let message: String
    }

    private(set) var source: BridgeSource = .systemAudio
    private(set) var captureAllOutputs = false
    private(set) var capturePath: MacAudioCapturePath?
    private(set) var connectedOutputs: [AudioOutput] = []
    private(set) var selectedIDs: Set<String> = []
    private(set) var activeOutputs: [AudioOutput] = []
    private(set) var discoveryError: String?
    private(set) var failure: Failure?
    private(set) var inputLevel = 0.0
    private(set) var signals: [String: SpeakerSignal] = [:]
    private(set) var soloID: String?
    private(set) var movieEnabled: Bool
    private(set) var movieStrength: Double
    private(set) var syncsOnStart: Bool
    private(set) var isSyncing = false
    private(set) var syncReport: SyncReport?
    private(set) var syncFailure: Failure?

    private static let settingsKey = "stereoBridge.speakerSettings.v1"
    private static let movieEnabledKey = "stereoBridge.movieEnabled"
    private static let movieStrengthKey = "stereoBridge.movieStrength"
    private static let syncsOnStartKey = "stereoBridge.syncsOnStart"
    private let bridge = AudioBridge()
    private let defaults: UserDefaults
    private var speakerSettings: [String: SpeakerSettings]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        movieEnabled = defaults.object(forKey: Self.movieEnabledKey) as? Bool ?? true
        let strength = defaults.object(forKey: Self.movieStrengthKey) as? Double ?? 0.7
        movieStrength = strength.isFinite ? min(max(strength, 0.1), 1) : 0.7
        syncsOnStart = defaults.bool(forKey: Self.syncsOnStartKey)
        if let data = defaults.data(forKey: Self.settingsKey),
           let saved = try? JSONDecoder().decode([String: SpeakerSettings].self, from: data) {
            speakerSettings = saved.mapValues(Self.normalized)
        } else {
            speakerSettings = [:]
        }
    }

    var isRunning: Bool { !activeOutputs.isEmpty }
    var canStart: Bool { !isRunning && !selectedIDs.isEmpty && discoveryError == nil }
    var hasAddedDelay: Bool { selectedIDs.contains { settings(for: $0).delayMilliseconds != 0 } }

    var canSync: Bool { isRunning && activeOutputs.count > 1 && !isSyncing }

    /// The slowest speaker, when the Mac's sound output is a different device.
    /// Players hold video back by the latency of the selected output only, and
    /// Auto Sync makes every speaker as late as the slowest one.
    var preferredVideoOutput: AudioOutput? {
        guard let report = syncReport, report.delays != nil, case .currentOutput(let current) = capturePath,
              let slowest = report.timings.max(by: { $0.value.latencyMilliseconds < $1.value.latencyMilliseconds })?.key,
              let output = activeOutputs.first(where: { $0.id == slowest }), output.name != current else { return nil }
        return output
    }

    /// Always returns a line, so the speaker list does not move as outputs are enabled.
    var layoutHint: String {
        let channels = Set(selectedIDs.map { settings(for: $0).channel })
        if selectedIDs.count < 2 { return "Enable a second output to give dialogue its own speaker." }
        if !channels.contains(.center) {
            return "Set the middle speaker to Center to give dialogue its own place."
        }
        if channels.isDisjoint(with: [.both, .left, .right]) {
            return "The stereo sides are missing. Set a speaker to Left, Right, or Both."
        }
        if !channels.contains(.both), channels.contains(.left) != channels.contains(.right) {
            return "One stereo side is missing. Use Both for a linked pair that shows up as one output."
        }
        return "Center plays dialogue. The other speakers play the stereo sides and ambience."
    }

    // Keep an active output visible if it drops off the device list mid-session.
    var visibleOutputs: [AudioOutput] {
        let connectedIDs = Set(connectedOutputs.map(\.id))
        return connectedOutputs + activeOutputs.filter { !connectedIDs.contains($0.id) }
    }

    func isConnected(_ id: String) -> Bool {
        connectedOutputs.contains { $0.id == id }
    }

    func chooseSource(_ source: BridgeSource) {
        guard !isRunning, self.source != source else { return }
        self.source = source
        failure = nil
    }

    func setCaptureAllOutputs(_ enabled: Bool) {
        guard !isRunning else { return }
        captureAllOutputs = enabled
        failure = nil
    }

    func setMovieEnabled(_ enabled: Bool) {
        movieEnabled = enabled
        defaults.set(enabled, forKey: Self.movieEnabledKey)
        bridge.setMovieStrength(effectiveMovieStrength)
    }

    func setMovieStrength(_ strength: Double) {
        movieStrength = min(max(strength, 0.1), 1)
        defaults.set(movieStrength, forKey: Self.movieStrengthKey)
        bridge.setMovieStrength(effectiveMovieStrength)
    }

    private var effectiveMovieStrength: Double { movieEnabled ? movieStrength : 0 }

    func setSyncsOnStart(_ enabled: Bool) {
        syncsOnStart = enabled
        defaults.set(enabled, forKey: Self.syncsOnStartKey)
    }

    func autoSync() {
        guard canSync else { return }
        isSyncing = true
        syncFailure = nil
        syncReport = nil
        Task {
            defer { isSyncing = false }
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                syncFailure = Failure(
                    title: "Auto Sync can’t use the microphone",
                    message: "Allow Stereo Bridge in System Settings → Privacy & Security → Microphone, then try again."
                )
                return
            }
            do {
                let report = try await bridge.measureTiming()
                syncReport = report
                if let delays = report.delays {
                    for (id, delay) in delays { set(delay, for: \.delayMilliseconds, on: id) }
                } else {
                    syncFailure = Failure(title: "Auto Sync left your delays unchanged", message: explanation(for: report))
                }
            } catch is CancellationError {
                // The bridge stopped, so there is nothing left to align.
            } catch {
                syncFailure = Failure(title: "Auto Sync didn’t finish", message: error.localizedDescription)
            }
        }
    }

    private func explanation(for report: SyncReport) -> String {
        func names(_ quality: SpeakerTiming.Quality) -> String {
            activeOutputs.filter { report.timings[$0.id]?.quality == quality }.map(\.name).joined(separator: ", ")
        }
        let silent = names(.notHeard)
        if !silent.isEmpty {
            return "\(report.microphone) didn’t hear \(silent). Turn the speaker up, move the Mac closer, keep the room quiet, and try again."
        }
        let unsteady = names(.unsteady)
        if !unsteady.isEmpty {
            return "The delay of \(unsteady) kept changing, so one fixed setting can’t correct it. Move it closer to the Mac or reconnect it, then try again."
        }
        return "The speakers are more than 500 ms apart, which is beyond the adjustable range."
    }

    func select(_ id: String, enabled: Bool) {
        guard !isRunning, isConnected(id) else { return }
        if enabled {
            selectedIDs.insert(id)
        } else {
            selectedIDs.remove(id)
        }
        failure = nil
    }

    func settings(for id: String) -> SpeakerSettings {
        speakerSettings[id] ?? SpeakerSettings()
    }

    func toggleSolo(_ id: String) {
        guard activeOutputs.count > 1, activeOutputs.contains(where: { $0.id == id }), isConnected(id) else { return }
        soloID = soloID == id ? nil : id
        bridge.setSolo(outputID: soloID)
    }

    func resetDelays() {
        for id in selectedIDs { set(0, for: \.delayMilliseconds, on: id) }
    }

    func set<Value>(_ value: Value, for keyPath: WritableKeyPath<SpeakerSettings, Value>, on id: String) {
        guard selectedIDs.contains(id), isConnected(id) else { return }
        let previous = settings(for: id)
        var updated = previous
        updated[keyPath: keyPath] = value
        updated = Self.normalized(updated)
        guard updated != previous else { return }

        speakerSettings[id] = updated
        if activeOutputs.contains(where: { $0.id == id }) {
            bridge.update(outputID: id, settings: updated)
        }
        if let data = try? JSONEncoder().encode(speakerSettings) {
            defaults.set(data, forKey: Self.settingsKey)
        }
    }

    func refreshOutputs() {
        do {
            var seenIDs: Set<String> = []
            let outputs = try AudioBridge.outputs()
                .filter { $0.channelCount > 0 && seenIDs.insert($0.id).inserted }
                .sorted {
                    if $0.isBluetooth != $1.isBluetooth { return $0.isBluetooth }
                    let order = $0.name.localizedStandardCompare($1.name)
                    return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
                }
            if connectedOutputs != outputs { connectedOutputs = outputs }
            if discoveryError != nil { discoveryError = nil }
            if !isRunning {
                pruneSelection()
            }
        } catch {
            let message = error.localizedDescription
            if discoveryError != message { discoveryError = message }
        }
    }

    func start() {
        guard canStart else { return }
        let outputs = connectedOutputs.filter { selectedIDs.contains($0.id) }
        guard !outputs.isEmpty else { return }
        failure = nil
        syncReport = nil
        syncFailure = nil
        do {
            try bridge.start(source: source, outputs: outputs.map { ($0, settings(for: $0.id)) },
                             movieStrength: effectiveMovieStrength, captureAllOutputs: captureAllOutputs)
            activeOutputs = outputs
            pollStatus()
            if syncsOnStart { autoSync() }
        } catch {
            bridge.stop()
            failure = Failure(title: "Couldn’t start the bridge", message: error.localizedDescription)
            refreshOutputs()
        }
    }

    func pollStatus() {
        guard isRunning, let current = bridge.status() else { return }
        if let issue = current.issue {
            stop()
            failure = Failure(title: "Bridge stopped due to an audio issue", message: issue)
            refreshOutputs()
            return
        }
        let level = current.inputLevel.isFinite ? min(max(current.inputLevel, 0), 1) : 0
        if inputLevel != level { inputLevel = level }
        if signals != current.outputs { signals = current.outputs }
        if capturePath != current.capturePath { capturePath = current.capturePath }
    }

    func stop() {
        guard isRunning else { return }
        bridge.stop()
        activeOutputs = []
        inputLevel = 0
        signals = [:]
        soloID = nil
        capturePath = nil
        syncReport = nil
        syncFailure = nil
        pruneSelection()
    }

    private func pruneSelection() {
        let next = selectedIDs.intersection(connectedOutputs.map(\.id))
        if next != selectedIDs { selectedIDs = next }
    }

    private nonisolated static func normalized(_ settings: SpeakerSettings) -> SpeakerSettings {
        SpeakerSettings(
            channel: settings.channel,
            volume: settings.volume.isFinite ? min(max(settings.volume, 0), 1) : 1,
            delayMilliseconds: min(max(settings.delayMilliseconds, 0), 500),
            bassDecibels: min(max(settings.bassDecibels, SpeakerSettings.toneRange.lowerBound), SpeakerSettings.toneRange.upperBound),
            trebleDecibels: min(max(settings.trebleDecibels, SpeakerSettings.toneRange.lowerBound), SpeakerSettings.toneRange.upperBound)
        )
    }
}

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
    private(set) var notice: Failure?
    private(set) var inputLevel = 0.0
    private(set) var signals: [String: SpeakerSignal] = [:]
    private(set) var soloID: String?
    private(set) var movieEnabled: Bool
    private(set) var movieStrength: Double
    private(set) var syncsOnStart: Bool
    private(set) var isSyncing = false
    private(set) var syncReport: SyncReport?
    private(set) var syncFailure: Failure?
    private(set) var videoMode: Bool
    private(set) var isStarting = false
    private(set) var videoLatencyMilliseconds = 0

    private static let settingsKey = "stereoBridge.speakerSettings.v1"
    private static let movieEnabledKey = "stereoBridge.movieEnabled"
    private static let movieStrengthKey = "stereoBridge.movieStrength"
    private static let syncsOnStartKey = "stereoBridge.syncsOnStart"
    private static let videoModeKey = "stereoBridge.videoMode"
    private static let measuredLatencyKey = "stereoBridge.measuredLatency.v1"
    private static let previousOutputKey = "stereoBridge.previousOutput"
    private let bridge = AudioBridge()
    private let defaults: UserDefaults
    private var speakerSettings: [String: SpeakerSettings]
    private var measuredLatency: [String: Int]
    private var savedOutput: SavedAudioOutput?
    private var recovering = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        movieEnabled = defaults.object(forKey: Self.movieEnabledKey) as? Bool ?? true
        let strength = defaults.object(forKey: Self.movieStrengthKey) as? Double ?? 0.7
        movieStrength = strength.isFinite ? min(max(strength, 0.1), 1) : 0.7
        syncsOnStart = defaults.bool(forKey: Self.syncsOnStartKey)
        videoMode = defaults.object(forKey: Self.videoModeKey) as? Bool ?? true
        if let data = defaults.data(forKey: Self.settingsKey),
           let saved = try? JSONDecoder().decode([String: SpeakerSettings].self, from: data) {
            speakerSettings = saved.mapValues(Self.normalized)
        } else {
            speakerSettings = [:]
        }
        if let data = defaults.data(forKey: Self.measuredLatencyKey),
           let saved = try? JSONDecoder().decode([String: Int].self, from: data) {
            measuredLatency = saved
        } else {
            measuredLatency = [:]
        }
        if let uid = defaults.string(forKey: Self.previousOutputKey) {
            savedOutput = SavedAudioOutput(uid: uid)
            VideoClock.restore(savedOutput)
            defaults.removeObject(forKey: Self.previousOutputKey)
            savedOutput = nil
        }
    }

    var isRunning: Bool { !activeOutputs.isEmpty }
    var canStart: Bool { !isRunning && !isStarting && !selectedIDs.isEmpty && discoveryError == nil }
    var hasAddedDelay: Bool { selectedIDs.contains { settings(for: $0).delayMilliseconds != 0 } }

    var bluetoothWarning: String? {
        let count = connectedOutputs.filter { selectedIDs.contains($0.id) && $0.isBluetooth }.count
        guard count >= 3 else { return nil }
        return "macOS often drops audio when three or more Bluetooth speakers play at once. A linked pair counts as one speaker. If one doesn’t start, the others keep playing."
    }

    var canSync: Bool { isRunning && activeOutputs.count > 1 && !isSyncing }

    /// Shown after Auto Sync when Video mode is off and the Mac output is not the slowest speaker.
    var preferredVideoOutput: AudioOutput? {
        guard !videoMode, let report = syncReport, report.delays != nil, case .currentOutput(let current) = capturePath,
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

    func setVideoMode(_ enabled: Bool) {
        guard !isRunning, !isStarting else { return }
        videoMode = enabled
        defaults.set(enabled, forKey: Self.videoModeKey)
        failure = nil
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
                rememberLatencies(from: report)
                if videoMode, source == .systemAudio {
                    applyVideoLatency()
                }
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
            if isRunning {
                recoverSpeakers()
            } else {
                pruneSelection()
            }
        } catch {
            let message = error.localizedDescription
            if discoveryError != message { discoveryError = message }
        }
    }

    func start() {
        guard canStart else { return }
        isStarting = true
        failure = nil
        notice = nil
        syncReport = nil
        syncFailure = nil
        Task { await startBridge(recovering: false) }
    }

    func pollStatus() {
        guard isRunning, !recovering, let current = bridge.status() else { return }
        if current.outputDisconnected {
            recoverSpeakers()
            return
        }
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
        guard isRunning || savedOutput != nil else { return }
        bridge.stop()
        releaseVideoClock()
        activeOutputs = []
        inputLevel = 0
        signals = [:]
        soloID = nil
        capturePath = nil
        syncReport = nil
        syncFailure = nil
        notice = nil
        pruneSelection()
    }

    private func startBridge(recovering: Bool) async {
        defer { if !recovering { isStarting = false } }
        let outputs = connectedOutputs.filter { selectedIDs.contains($0.id) }
        guard !outputs.isEmpty else {
            if recovering {
                stop()
                failure = Failure(title: "Bridge stopped", message: "The selected speakers disconnected.")
            }
            return
        }
        do {
            if !recovering { try await prepareVideoClock(for: outputs) }
            else if videoMode, source == .systemAudio { applyVideoLatency() }
            if source == .systemAudio, !videoMode, VideoClock.currentOutputUID() == VideoClock.deviceUID {
                try await refreshVideoDriver()
            }
            let started = try bridge.start(source: source, outputs: outputs.map { ($0, settings(for: $0.id)) },
                                           movieStrength: effectiveMovieStrength, captureAllOutputs: captureAllOutputs)
            activeOutputs = started.outputs
            if !started.skipped.isEmpty {
                notice = Failure(
                    title: "Some speakers didn’t start",
                    message: "\(started.skipped.joined(separator: ", ")) couldn’t join. The others are playing. The bridge will try again when a speaker reconnects."
                )
            } else if recovering {
                notice = nil
            }
            pollStatus()
            if !recovering, syncsOnStart { autoSync() }
        } catch {
            bridge.stop()
            releaseVideoClock()
            activeOutputs = []
            failure = Failure(title: recovering ? "Bridge stopped" : "Couldn’t start the bridge",
                              message: error.localizedDescription)
            refreshOutputs()
        }
    }

    private func recoverSpeakers() {
        guard isRunning, !recovering, !isStarting else { return }
        let wanted = Set(connectedOutputs.filter { selectedIDs.contains($0.id) }.map(\.id))
        let playing = Set(activeOutputs.map(\.id))
        guard wanted != playing else { return }
        recovering = true
        isStarting = true
        bridge.stop()
        activeOutputs = []
        signals = [:]
        soloID = nil
        Task {
            defer {
                recovering = false
                isStarting = false
            }
            await startBridge(recovering: true)
        }
    }

    private func bundledVideoDriver() throws -> URL {
        guard let driver = Bundle.main.url(forResource: "StereoBridgeVideo", withExtension: "driver") else {
            throw BridgeStartFailure("This copy of Stereo Bridge doesn’t include the video driver.")
        }
        return driver
    }

    private func refreshVideoDriver() async throws {
        try await VideoClock.install(driver: bundledVideoDriver())
    }

    private func prepareVideoClock(for outputs: [AudioOutput]) async throws {
        guard videoMode, source == .systemAudio else { return }
        let driver = try bundledVideoDriver()
        let previous = VideoClock.currentOutputUID()
        try await VideoClock.install(driver: driver)
        if let previous, previous != VideoClock.deviceUID, savedOutput == nil {
            // Installing reloads Core Audio, which can change the Mac output.
            savedOutput = SavedAudioOutput(uid: previous)
        }
        let latency = videoLatency(for: outputs)
        let replaced = try VideoClock.activate(latencyMilliseconds: latency)
        if savedOutput == nil { savedOutput = replaced }
        if let savedOutput { defaults.set(savedOutput.uid, forKey: Self.previousOutputKey) }
        videoLatencyMilliseconds = latency
    }

    private func applyVideoLatency() {
        let latency = videoLatency(for: activeOutputs.isEmpty ? connectedOutputs.filter { selectedIDs.contains($0.id) } : activeOutputs)
        do {
            try VideoClock.setLatency(milliseconds: latency)
            videoLatencyMilliseconds = latency
        } catch {
            notice = Failure(title: "Video delay wasn’t updated", message: error.localizedDescription)
        }
    }

    private func videoLatency(for outputs: [AudioOutput]) -> Int {
        let measured = outputs.compactMap { measuredLatency[$0.id] }
        let reported = outputs.map(\.reportedLatencyMilliseconds)
        return min(max(measured.max() ?? reported.max() ?? 0, 0), VideoClock.maximumLatencyMilliseconds)
    }

    private func rememberLatencies(from report: SyncReport) {
        for (id, timing) in report.timings where timing.quality == .steady {
            measuredLatency[id] = Int(timing.latencyMilliseconds.rounded())
        }
        if let data = try? JSONEncoder().encode(measuredLatency) {
            defaults.set(data, forKey: Self.measuredLatencyKey)
        }
    }

    private func releaseVideoClock() {
        VideoClock.restore(savedOutput)
        savedOutput = nil
        videoLatencyMilliseconds = 0
        defaults.removeObject(forKey: Self.previousOutputKey)
    }

    private func pruneSelection() {
        let next = selectedIDs.intersection(connectedOutputs.map(\.id))
        if next != selectedIDs { selectedIDs = next }
    }

    private struct BridgeStartFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
        init(_ message: String) { self.message = message }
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

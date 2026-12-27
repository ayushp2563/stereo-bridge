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

    private static let settingsKey = "stereoBridge.speakerSettings.v1"
    private let bridge = AudioBridge()
    private let defaults: UserDefaults
    private var speakerSettings: [String: SpeakerSettings]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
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
        do {
            try bridge.start(source: source, outputs: outputs.map { ($0, settings(for: $0.id)) },
                             captureAllOutputs: captureAllOutputs)
            activeOutputs = outputs
            pollStatus()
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
            delayMilliseconds: min(max(settings.delayMilliseconds, 0), 500)
        )
    }
}

import CoreAudio
import Foundation

public struct AudioOutput: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let isBluetooth: Bool
    public let channelCount: Int
    public let sampleRate: Int?
    /// Delay the device reports to macOS, in milliseconds. Many Bluetooth speakers report 0.
    public let reportedLatencyMilliseconds: Int
}

public enum BridgeSource: String, CaseIterable, Hashable, Sendable {
    case systemAudio, testTone, syncPulse
}

public struct BridgeStatus: Sendable {
    public let inputLevel: Double
    public let issue: String?
    public let outputs: [String: SpeakerSignal]
    public let capturePath: MacAudioCapturePath?
    /// True when a selected speaker left the aggregate. Other faults still stop the bridge.
    public let outputDisconnected: Bool
}

public struct BridgeStart: Sendable {
    public let outputs: [AudioOutput]
    public let skipped: [String]
}

public enum MacAudioCapturePath: Equatable, Sendable {
    case currentOutput(String)
    case allOutputs
    /// Stereo Bridge Video accepts playback, but a tap of that device stays silent.
    case videoClock
}

public struct SpeakerSignal: Equatable, Sendable {
    public enum BufferState: Equatable, Sendable {
        case starting, available, missing
    }

    public let buffers: BufferState
    public let level: Double
}

@MainActor
public final class AudioBridge {
    private var session: BridgeSession?

    public init() {}

    public static func outputs() throws -> [AudioOutput] {
        try discover().map(\.output).sorted {
            if $0.isBluetooth != $1.isBluetooth { return $0.isBluetooth }
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    /// Starts every selected speaker that Core Audio will play together.
    /// If the full set fails, the largest working subset starts and the rest are reported as skipped.
    @discardableResult
    public func start(source: BridgeSource, outputs: [(AudioOutput, SpeakerSettings)], movieStrength: Double = 0,
                      captureAllOutputs: Bool = false) throws -> BridgeStart {
        guard session == nil else { throw AudioFailure("Stop the current session before starting another.") }
        guard !outputs.isEmpty else { throw AudioFailure("Select at least one speaker.") }
        let uids = outputs.map { $0.0.id }
        guard Set(uids).count == uids.count else { throw AudioFailure("Each output can only be selected once.") }
        let available = try Self.discover()
        var ready: [(AudioOutput, SpeakerSettings)] = []
        var skipped: [String] = []
        for item in outputs {
            if let device = available.first(where: { $0.output.id == item.0.id }),
               device.output.channelCount == item.0.channelCount {
                ready.append(item)
            } else {
                skipped.append(item.0.name)
            }
        }
        guard !ready.isEmpty else {
            throw AudioFailure("None of the selected speakers are connected. Reconnect them and try again.")
        }

        var lastError: Error?
        for subset in OutputSubsets.largestFirst(ready) {
            do {
                try startExact(source: source, outputs: subset, movieStrength: movieStrength,
                               captureAllOutputs: captureAllOutputs, available: available)
                let started = Set(subset.map(\.0.id))
                skipped += ready.filter { !started.contains($0.0.id) }.map(\.0.name)
                return BridgeStart(outputs: subset.map(\.0), skipped: skipped)
            } catch {
                session = nil
                lastError = error
            }
        }
        throw lastError ?? AudioFailure("Could not start the selected speakers.")
    }

    private func startExact(source: BridgeSource, outputs: [(AudioOutput, SpeakerSettings)], movieStrength: Double,
                            captureAllOutputs: Bool, available: [Device]) throws {
        let devices = try outputs.map { output, _ in
            guard let device = available.first(where: { $0.output.id == output.id }) else {
                throw AudioFailure("\(output.name) changed or disconnected. Reconnect it and try again.")
            }
            return device
        }
        let settings = outputs.map { $0.1 }
        func startSession(tapping route: TapRoute?, capturePath: MacAudioCapturePath?) throws -> BridgeSession {
            let candidate = BridgeSession(devices: devices)
            try candidate.start(source: source, settings: settings, movieStrength: movieStrength,
                                route: route, capturePath: capturePath)
            return candidate
        }
        let route = HAL.defaultStereoOutput()
        // A device tap of Stereo Bridge Video starts and then delivers zeros,
        // even while apps are playing to it. The global tap hears that audio.
        let clockOutput = route?.uid == VideoClock.deviceUID
        if source == .systemAudio, !captureAllOutputs, !clockOutput, let route,
           let scoped = try? startSession(tapping: route, capturePath: .currentOutput(route.name)) {
            session = scoped
        } else {
            // Some output layouts, drivers, and macOS versions cannot use a
            // native stereo tap. The global tap also covers explicit per-app
            // routes. The failed scoped session is torn down before this retry.
            let path: MacAudioCapturePath? = source == .systemAudio ? (clockOutput ? .videoClock : .allOutputs) : nil
            session = try startSession(tapping: nil, capturePath: path)
        }
    }

    public func update(outputID: String, settings: SpeakerSettings) {
        session?.update(uid: outputID, settings: settings)
    }

    public func setSolo(outputID: String?) {
        session?.setSolo(uid: outputID)
    }

    /// 0 plays plain stereo. Higher values separate dialogue and add width and ambience.
    public func setMovieStrength(_ strength: Double) {
        session?.setMovieStrength(strength)
    }

    /// Plays chirps through each speaker in turn and times them with the Mac's
    /// microphone. Program audio is muted meanwhile. The caller must have
    /// microphone access. Throws `CancellationError` if the session stops.
    public func measureTiming() async throws -> SyncReport {
        guard let active = session else { throw AudioFailure("Start the bridge before running Auto Sync.") }
        return try await active.measureTiming { [weak self] in self?.session === active }
    }

    public func status() -> BridgeStatus? {
        session?.status()
    }

    public func stop() {
        session = nil
    }

    private static func discover() throws -> [Device] {
        try HAL.ids(HAL.system, kAudioHardwarePropertyDevices).compactMap { object in
            guard let transport = try? HAL.value(object, kAudioDevicePropertyTransportType, UInt32(0)),
                  transport != kAudioDeviceTransportTypeAggregate, transport != kAudioDeviceTransportTypeAirPlay,
                  (try? HAL.value(object, kAudioDevicePropertyDeviceIsAlive, UInt32(0))) == 1,
                  let channels = try? HAL.bufferChannels(object, kAudioDevicePropertyScopeOutput).reduce(0, +),
                  (1...2).contains(channels),
                  let name = try? HAL.value(object, kAudioObjectPropertyName, "" as CFString),
                  let uid = try? HAL.value(object, kAudioDevicePropertyDeviceUID, "" as CFString),
                  (uid as String) != VideoClock.deviceUID else { return nil }
            return Device(object: object, output: AudioOutput(id: uid as String, name: name as String,
                                                              isBluetooth: HAL.isBluetooth(object), channelCount: channels,
                                                              sampleRate: HAL.playbackSampleRate(object),
                                                              reportedLatencyMilliseconds: HAL.reportedLatencyMilliseconds(object)))
        }
    }
}

private struct Device {
    let object: AudioObjectID
    let output: AudioOutput
}

private final class BridgeSession {
    private let devices: [Device]
    private var renderDevices: [Device] = []
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var proc: AudioDeviceIOProcID?
    private var renderer: RenderBlock?
    private var didStart = false
    private var lastCallbackCount: UInt64 = 0
    private var lastCallbackAt = ContinuousClock.now
    private var startedAt = ContinuousClock.now
    private var speakerActivity: [ProbeActivity] = []
    private var rate: Double = 0
    private var capturePath: MacAudioCapturePath?
    private var tappedDevice: AudioObjectID?

    private struct ProbeActivity {
        var cycles: UInt64 = 0
        var lastBufferedAt: ContinuousClock.Instant?
    }

    init(devices: [Device]) { self.devices = devices }

    deinit {
        if let proc {
            if didStart { AudioDeviceStop(aggregate, proc) }
            AudioDeviceDestroyIOProcID(aggregate, proc)
        }
        if aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregate) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
    }

    func start(source: BridgeSource, settings: [SpeakerSettings], movieStrength: Double, route: TapRoute?,
               capturePath: MacAudioCapturePath?) throws {
        let hardwareInputStreams = try devices.reduce(0) { count, device in
            count + (try HAL.ids(device.object, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)).count
        }
        let primary = devices[0].output.id
        let members: [[String: Any]] = devices.enumerated().map { index, device in
            [
                kAudioSubDeviceUIDKey: device.output.id,
                kAudioSubDeviceDriftCompensationKey: index != 0
            ]
        }
        var composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Stereo Bridge Outputs",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            // Stacked aggregates mirror the first stereo pair. Our outputs
            // need to be independently addressable.
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceMainSubDeviceKey: primary,
            kAudioAggregateDeviceSubDeviceListKey: members
        ]
        if source == .systemAudio {
            let process = try HAL.processID()
            let description: CATapDescription
            if let route {
                // Do not request stereo mixdown here: using the selected
                // stream's native format avoids Core Audio's global mix buffer.
                description = CATapDescription(excludingProcesses: [process], deviceUID: route.uid, stream: 0)
                tappedDevice = route.object
            } else {
                description = CATapDescription(stereoGlobalTapButExcludeProcesses: [process])
            }
            self.capturePath = capturePath
            description.name = "Stereo Bridge System Audio"
            description.isPrivate = true
            description.muteBehavior = .mutedWhenTapped
            try HAL.check(AudioHardwareCreateProcessTap(description, &tap),
                          "Could not capture Mac audio. Allow Stereo Bridge in System Settings → Privacy & Security → Screen & System Audio Recording")
            let uid = try HAL.value(tap, kAudioTapPropertyUID, "" as CFString)
            composition[kAudioAggregateDeviceTapAutoStartKey] = false
            composition[kAudioAggregateDeviceTapListKey] = [[
                kAudioSubTapUIDKey: uid,
                kAudioSubTapDriftCompensationKey: true
            ]]
        }

        try HAL.check(AudioHardwareCreateAggregateDevice(composition as CFDictionary, &aggregate),
                      "Could not combine the selected outputs. Try enabling fewer speakers")
        let active = try HAL.ids(aggregate, kAudioAggregateDevicePropertyActiveSubDeviceList)
        guard Set(active) == Set(devices.map(\.object)) else {
            let missing = devices.filter { !active.contains($0.object) }.map(\.output.name).joined(separator: ", ")
            throw AudioFailure(missing.isEmpty
                ? "Core Audio added unexpected outputs to the audio session."
                : "Core Audio could not start these outputs: \(missing). Reconnect them and try again.")
        }
        let order = try HAL.value(aggregate, kAudioAggregateDevicePropertyFullSubDeviceList, nil as CFArray?) as? [String]
        guard let order, order.count == devices.count, Set(order) == Set(devices.map(\.output.id)),
              let clockSpeaker = order.firstIndex(of: primary) else {
            throw AudioFailure("Core Audio returned an unexpected speaker order. Stop playback and reconnect the speakers.")
        }
        let byUID = Dictionary(uniqueKeysWithValues: zip(devices.map(\.output.id), zip(devices, settings)))
        let ordered = order.compactMap { byUID[$0] }
        renderDevices = ordered.map { $0.0 }

        rate = try HAL.value(aggregate, kAudioDevicePropertyNominalSampleRate, 0.0)
        guard (8_000...192_000).contains(rate) else { throw AudioFailure("The speaker sample rate is unsupported.") }
        let outputStreams = try HAL.ids(aggregate, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput)
        guard !outputStreams.isEmpty else { throw AudioFailure("No audio output streams are available.") }
        let outputBuffers = try HAL.pcmBuffers(outputStreams) { offset in
            var remaining = offset
            for device in renderDevices {
                if remaining < device.output.channelCount { return device.output.name }
                remaining -= device.output.channelCount
            }
            return "Output stream at channel \(offset + 1)"
        }
        guard outputBuffers.map(\.channels) == (try HAL.bufferChannels(aggregate, kAudioDevicePropertyScopeOutput)) else {
            throw AudioFailure("Core Audio returned a different speaker buffer layout from its stream formats.")
        }
        let inputStreams = try HAL.ids(aggregate, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
        let inputBuffers = try HAL.bufferChannels(aggregate, kAudioDevicePropertyScopeInput)
        let tapStreams = inputStreams.count - hardwareInputStreams
        let tapBuffers: [PCMBuffer]
        if source == .systemAudio {
            guard tapStreams > 0 else { throw AudioFailure("macOS did not provide a system audio stream.") }
            tapBuffers = try HAL.pcmBuffers(Array(inputStreams.suffix(tapStreams))) { _ in "Mac system audio" }
            let tapChannels = tapBuffers.map(\.channels)
            // Hardware inputs precede the tap. Stream usage takes stream IDs,
            // which aren't necessarily one-to-one with planar PCM buffers.
            guard (tapChannels == [2] || tapChannels == [1, 1]),
                  Array(inputBuffers.suffix(tapBuffers.count)) == tapChannels else {
                throw AudioFailure("macOS did not provide stereo PCM system audio.")
            }
        } else {
            tapBuffers = []
        }

        let renderer = try RenderBlock(rate: rate, tapBuffers: tapBuffers, totalInputBuffers: inputBuffers.count,
                                       speakerChannels: renderDevices.map(\.output.channelCount),
                                       outputBuffers: outputBuffers,
                                       settings: ordered.map { $0.1 }, movieStrength: movieStrength,
                                       clockSpeaker: clockSpeaker,
                                       syncPulse: source == .syncPulse)
        self.renderer = renderer
        speakerActivity = Array(repeating: ProbeActivity(), count: renderDevices.count)
        let queue = DispatchQueue(label: "com.stereobridge.mac.audio", qos: .userInteractive)
        try HAL.check(AudioDeviceCreateIOProcIDWithBlock(&proc, aggregate, queue) { _, input, _, output, outputTime in
            renderer.render(input: input, output: output, hostTime: outputTime.pointee.mHostTime)
        }, "Could not open the speaker audio streams")
        guard let proc else { throw AudioFailure("macOS did not open an audio callback.") }
        try HAL.useOnlyTapInputs(aggregate, proc: proc, streamCount: inputStreams.count,
                                 tapStreams: source == .systemAudio ? tapStreams : 0)
        try HAL.check(AudioDeviceStart(aggregate, proc), "Could not start playback. Check the speaker connections and audio permissions")
        didStart = true
        lastCallbackAt = .now
        startedAt = lastCallbackAt
    }

    func update(uid: String, settings: SpeakerSettings) {
        guard let renderer, let index = renderDevices.firstIndex(where: { $0.output.id == uid }) else { return }
        renderer.mixer.routes[index].settings.store(settings.packed, ordering: .relaxed)
    }

    func setMovieStrength(_ strength: Double) {
        renderer?.mixer.setMovieStrength(strength)
    }

    @MainActor
    func measureTiming(isCurrent: () -> Bool) async throws -> SyncReport {
        guard let renderer else { throw AudioFailure("No audio renderer is available.") }
        guard renderDevices.count > 1 else { throw AudioFailure("Auto Sync needs at least two speakers.") }
        let probe = renderer.syncProbe
        guard !probe.isRunning else { throw AudioFailure("Auto Sync is already running.") }
        let deadline = probe.duration + 4
        let microphone = try MicrophoneRecorder(maximumDuration: deadline + 2)
        // Reset even on failure, or a later run would read this run's schedule.
        defer { if !probe.isRunning { probe.reset() } }
        try await Task.sleep(for: .milliseconds(300))
        guard isCurrent() else { throw CancellationError() }
        probe.begin()
        let started = ContinuousClock.now
        while probe.isRunning {
            try await Task.sleep(for: .milliseconds(50))
            guard isCurrent() else { throw CancellationError() }
            guard ContinuousClock.now - started < .seconds(deadline) else {
                throw AudioFailure("The speakers stopped receiving audio during Auto Sync. Restart the bridge and try again.")
            }
        }
        guard let emitted = probe.finishedEmissions() else { throw AudioFailure("Auto Sync did not finish.") }
        try await Task.sleep(for: .milliseconds(300))
        guard isCurrent() else { throw CancellationError() }
        let recording = try microphone.finish(emissions: emitted)
        let rate = microphone.sampleRate
        let count = renderDevices.count
        let timings = await Task.detached {
            SyncAnalysis.timings(recording: recording.recording, sampleRate: rate,
                                 emissions: recording.emissions, speakerCount: count)
        }.value
        guard isCurrent() else { throw CancellationError() }
        return SyncReport(timings: Dictionary(uniqueKeysWithValues: zip(renderDevices.map(\.output.id), timings)),
                          microphone: microphone.name)
    }

    func setSolo(uid: String?) {
        let index = uid.flatMap { id in renderDevices.firstIndex(where: { $0.output.id == id }) }
        renderer?.soloIndex.store(index ?? -1, ordering: .relaxed)
    }

    func status() -> BridgeStatus {
        guard let renderer else {
            return BridgeStatus(inputLevel: 0, issue: "No audio renderer is available.", outputs: [:], capturePath: nil,
                                outputDisconnected: false)
        }
        let now = ContinuousClock.now
        let active = try? HAL.ids(aggregate, kAudioAggregateDevicePropertyActiveSubDeviceList)
        let currentRate = try? HAL.value(aggregate, kAudioDevicePropertyNominalSampleRate, 0.0)
        let callbacks = renderer.callbacks.load(ordering: .relaxed)
        if callbacks != lastCallbackCount {
            lastCallbackCount = callbacks
            lastCallbackAt = now
        }
        let issue: String?
        let outputDisconnected = active.map(Set.init) != Set(devices.map(\.object))
        if outputDisconnected {
            issue = "An output disconnected."
        } else if let tappedDevice, let current = try? HAL.defaultOutputDevice(), current != tappedDevice {
            issue = "The Mac’s sound output changed. Start again to capture the new output."
        } else if let currentRate, !currentRate.isFinite || abs(currentRate - rate) >= 1 {
            issue = "The Mac changed the speaker sample rate. Select your outputs and start again."
        } else if renderer.fault.load(ordering: .relaxed) != 0 {
            issue = "The Mac changed the speaker buffer layout. Select your outputs and start again."
        } else if now - lastCallbackAt > .seconds(4) {
            issue = "The Mac stopped sending audio buffers. Reconnect your outputs and try again."
        } else {
            issue = nil
        }
        let peak = Float(bitPattern: renderer.level.load(ordering: .relaxed))
        var outputs: [String: SpeakerSignal] = [:]
        for (index, device) in renderDevices.enumerated() {
            let probe = renderer.outputProbes[index]
            let cycles = probe.cycles.load(ordering: .relaxed)
            if cycles != speakerActivity[index].cycles {
                speakerActivity[index].cycles = cycles
                speakerActivity[index].lastBufferedAt = now
            }
            let buffers: SpeakerSignal.BufferState
            if let last = speakerActivity[index].lastBufferedAt, now - last < .seconds(2) {
                buffers = .available
            } else if now - startedAt < .seconds(2) {
                buffers = .starting
            } else {
                buffers = .missing
            }
            let level = Float(bitPattern: probe.level.load(ordering: .relaxed))
            outputs[device.output.id] = SpeakerSignal(buffers: buffers, level: buffers == .available ? Double(level) : 0)
        }
        return BridgeStatus(inputLevel: Double(peak), issue: issue, outputs: outputs, capturePath: capturePath,
                            outputDisconnected: outputDisconnected)
    }

}

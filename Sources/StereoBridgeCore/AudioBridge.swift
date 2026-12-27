import CoreAudio
import Foundation

public struct AudioOutput: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let isBluetooth: Bool
    public let channelCount: Int
}

public enum BridgeSource: String, CaseIterable, Hashable, Sendable {
    case systemAudio, testTone
}

public struct BridgeStatus: Sendable {
    public let inputLevel: Double
    public let issue: String?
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

    public func start(source: BridgeSource, outputs: [(AudioOutput, SpeakerSettings)]) throws {
        guard session == nil else { throw AudioFailure("Stop the current session before starting another.") }
        guard !outputs.isEmpty else { throw AudioFailure("Select at least one speaker.") }
        let uids = outputs.map { $0.0.id }
        guard Set(uids).count == uids.count else { throw AudioFailure("Each output can only be selected once.") }
        let available = try Self.discover()
        let devices = try outputs.map { output, _ in
            guard let device = available.first(where: { $0.output.id == output.id }),
                  device.output.channelCount == output.channelCount else {
                throw AudioFailure("\(output.name) changed or disconnected. Reconnect it and try again.")
            }
            return device
        }
        let candidate = BridgeSession(devices: devices)
        try candidate.start(source: source, settings: outputs.map { $0.1 })
        session = candidate
    }

    public func update(outputID: String, settings: SpeakerSettings) {
        session?.update(uid: outputID, settings: settings)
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
                  let uid = try? HAL.value(object, kAudioDevicePropertyDeviceUID, "" as CFString) else { return nil }
            let bluetooth = transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
            return Device(object: object, output: AudioOutput(id: uid as String, name: name as String,
                                                              isBluetooth: bluetooth, channelCount: channels))
        }
    }
}

private struct Device {
    let object: AudioObjectID
    let output: AudioOutput
}

private final class BridgeSession {
    private let devices: [Device]
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var proc: AudioDeviceIOProcID?
    private var renderer: RenderBlock?
    private var didStart = false
    private var lastCallbackCount: UInt64 = 0
    private var lastCallbackAt = ContinuousClock.now
    private var rate: Double = 0

    init(devices: [Device]) { self.devices = devices }

    deinit {
        if let proc {
            if didStart { AudioDeviceStop(aggregate, proc) }
            AudioDeviceDestroyIOProcID(aggregate, proc)
        }
        if aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregate) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
    }

    func start(source: BridgeSource, settings: [SpeakerSettings]) throws {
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
            let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [try HAL.processID()])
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
            throw AudioFailure("Some of the selected outputs could not join the audio session. Reconnect and try again.")
        }

        rate = try HAL.value(aggregate, kAudioDevicePropertyNominalSampleRate, 0.0)
        guard (8_000...192_000).contains(rate) else { throw AudioFailure("The speaker sample rate is unsupported.") }
        let outputStreams = try HAL.ids(aggregate, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput)
        guard !outputStreams.isEmpty else { throw AudioFailure("No audio output streams are available.") }
        try validate(outputStreams, expectedRate: rate)
        let inputStreams = try HAL.ids(aggregate, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
        let inputBuffers = try HAL.bufferChannels(aggregate, kAudioDevicePropertyScopeInput)
        let tapStreams = inputStreams.count - hardwareInputStreams
        let tapBuffers: [Int]
        if source == .systemAudio {
            guard tapStreams > 0 else { throw AudioFailure("macOS did not provide a system audio stream.") }
            try validate(Array(inputStreams.suffix(tapStreams)), expectedRate: rate)
            // All subdevice inputs precede the tap. Check their count and the
            // expected stereo shape before enabling any input for this IOProc.
            guard inputBuffers.count == inputStreams.count else {
                throw AudioFailure("The selected outputs have an unsupported input layout.")
            }
            tapBuffers = Array(inputBuffers.suffix(tapStreams))
            guard tapBuffers == [2] || tapBuffers == [1, 1] else {
                throw AudioFailure("macOS did not provide stereo PCM system audio.")
            }
        } else {
            tapBuffers = []
        }

        let renderer = try RenderBlock(rate: rate, tapBuffers: tapBuffers, totalInputBuffers: inputBuffers.count,
                                       speakerChannels: devices.map(\.output.channelCount),
                                       outputBuffers: HAL.bufferChannels(aggregate, kAudioDevicePropertyScopeOutput),
                                       settings: settings)
        self.renderer = renderer
        let queue = DispatchQueue(label: "com.stereobridge.mac.audio", qos: .userInteractive)
        try HAL.check(AudioDeviceCreateIOProcIDWithBlock(&proc, aggregate, queue) { _, input, _, output, _ in
            renderer.render(input: input, output: output)
        }, "Could not open the speaker audio streams")
        guard let proc else { throw AudioFailure("macOS did not open an audio callback.") }
        try HAL.useOnlyTapInputs(aggregate, proc: proc, streamCount: inputStreams.count, tapStreams: tapBuffers.count)
        try HAL.check(AudioDeviceStart(aggregate, proc), "Could not start playback. Check the speaker connections and audio permissions")
        didStart = true
        lastCallbackAt = .now
    }

    func update(uid: String, settings: SpeakerSettings) {
        guard let renderer, let index = devices.firstIndex(where: { $0.output.id == uid }) else { return }
        renderer.mixer.routes[index].settings.store(settings.packed, ordering: .relaxed)
    }

    func status() -> BridgeStatus {
        guard let renderer else { return BridgeStatus(inputLevel: 0, issue: "No audio renderer is available.") }
        let active = try? HAL.ids(aggregate, kAudioAggregateDevicePropertyActiveSubDeviceList)
        let currentRate = try? HAL.value(aggregate, kAudioDevicePropertyNominalSampleRate, 0.0)
        let callbacks = renderer.callbacks.load(ordering: .relaxed)
        if callbacks != lastCallbackCount {
            lastCallbackCount = callbacks
            lastCallbackAt = .now
        }
        let issue: String?
        if active.map(Set.init) != Set(devices.map(\.object)) {
            issue = "An output disconnected. Reconnect your speakers and start again."
        } else if let currentRate, !currentRate.isFinite || abs(currentRate - rate) >= 1 {
            issue = "The Mac changed the speaker sample rate. Select your outputs and start again."
        } else if renderer.fault.load(ordering: .relaxed) != 0 {
            issue = "The Mac changed the speaker buffer layout. Select your outputs and start again."
        } else if ContinuousClock.now - lastCallbackAt > .seconds(4) {
            issue = "The Mac stopped sending audio buffers. Reconnect your outputs and try again."
        } else {
            issue = nil
        }
        let peak = Float(bitPattern: renderer.level.load(ordering: .relaxed))
        return BridgeStatus(inputLevel: Double(peak), issue: issue)
    }

    private func validate(_ streams: [AudioObjectID], expectedRate: Double) throws {
        for stream in streams {
            let format = try HAL.value(stream, kAudioStreamPropertyVirtualFormat, AudioStreamBasicDescription())
            guard HAL.isFloatPCM(format), abs(format.mSampleRate - expectedRate) < 1 else {
                throw AudioFailure("A device has an incompatible sample format or rate. Try a different output or align sample rates in Audio MIDI Setup.")
            }
        }
    }
}

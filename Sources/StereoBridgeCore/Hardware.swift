import CoreAudio
import Foundation

struct AudioFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }

    init(_ message: String) { self.message = message }
}

enum HAL {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func check(_ status: OSStatus, _ operation: String) throws {
        guard status == noErr else { throw AudioFailure("\(operation) (Core Audio \(status)).") }
    }

    static func value<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T,
                         scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) throws -> T {
        var property = address(selector, scope)
        var result = initial
        let expected = UInt32(MemoryLayout<T>.size)
        var size = expected
        try withUnsafeMutableBytes(of: &result) { buffer in
            try check(AudioObjectGetPropertyData(id, &property, 0, nil, &size, buffer.baseAddress!),
                      "Could not read the audio device property")
        }
        guard size == expected else { throw AudioFailure("Core Audio returned an unexpected property size.") }
        return result
    }

    static func ids(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                    scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) throws -> [AudioObjectID] {
        var property = address(selector, scope)
        var bytes: UInt32 = 0
        try check(AudioObjectGetPropertyDataSize(id, &property, 0, nil, &bytes), "Could not query audio devices")
        let stride = MemoryLayout<AudioObjectID>.stride
        guard bytes > 0 else { return [] }
        guard Int(bytes).isMultiple(of: stride) else { throw AudioFailure("Core Audio returned an invalid device list.") }
        var list = [AudioObjectID](repeating: 0, count: Int(bytes) / stride)
        try list.withUnsafeMutableBytes { buffer in
            try check(AudioObjectGetPropertyData(id, &property, 0, nil, &bytes, buffer.baseAddress!),
                      "Could not read the audio device list")
        }
        return Array(list.prefix(Int(bytes) / stride))
    }

    static func bufferChannels(_ id: AudioObjectID, _ scope: AudioObjectPropertyScope) throws -> [Int] {
        var property = address(kAudioDevicePropertyStreamConfiguration, scope)
        var bytes: UInt32 = 0
        try check(AudioObjectGetPropertyDataSize(id, &property, 0, nil, &bytes), "Could not query audio channels")
        guard bytes >= MemoryLayout<UInt32>.size else { return [] }
        let storage = UnsafeMutableRawPointer.allocate(byteCount: Int(bytes), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { storage.deallocate() }
        try check(AudioObjectGetPropertyData(id, &property, 0, nil, &bytes, storage), "Could not read audio channels")
        let list = storage.assumingMemoryBound(to: AudioBufferList.self)
        return UnsafeMutableAudioBufferListPointer(list).map { Int($0.mNumberChannels) }
    }

    static func processID() throws -> AudioObjectID {
        var property = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = getpid()
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout.size(ofValue: object))
        try check(AudioObjectGetPropertyData(system, &property, UInt32(MemoryLayout.size(ofValue: pid)), &pid,
                                             &size, &object), "Could not identify Stereo Bridge to Core Audio")
        guard object != kAudioObjectUnknown else { throw AudioFailure("Core Audio did not identify Stereo Bridge.") }
        return object
    }

    static func defaultOutputDevice() throws -> AudioObjectID {
        try value(system, kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(kAudioObjectUnknown))
    }

    static func defaultStereoOutput() -> TapRoute? {
        guard let device = try? defaultOutputDevice(),
              device != kAudioObjectUnknown,
              let streams = try? ids(device, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput),
              streams.count == 1,
              let format = try? value(streams[0], kAudioStreamPropertyVirtualFormat, AudioStreamBasicDescription()),
              format.mChannelsPerFrame == 2, PCM(format) != nil,
              let uid = try? value(device, kAudioDevicePropertyDeviceUID, "" as CFString) else { return nil }
        let name = (try? value(device, kAudioObjectPropertyName, "" as CFString)) as String?
        return TapRoute(object: device, uid: uid as String, name: name ?? "Mac output")
    }

    static func isBluetooth(_ device: AudioObjectID) -> Bool {
        let transport = try? value(device, kAudioDevicePropertyTransportType, UInt32(0))
        return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    static func measurementMicrophone() throws -> (device: AudioObjectID, name: String) {
        func hasInput(_ device: AudioObjectID) -> Bool {
            (try? bufferChannels(device, kAudioObjectPropertyScopeInput).reduce(0, +)) ?? 0 > 0
        }
        let builtIn = try ids(system, kAudioHardwarePropertyDevices).first {
            (try? value($0, kAudioDevicePropertyTransportType, UInt32(0))) == kAudioDeviceTransportTypeBuiltIn && hasInput($0)
        }
        let current = try? value(system, kAudioHardwarePropertyDefaultInputDevice, AudioObjectID(kAudioObjectUnknown))
        guard let device = builtIn ?? current, device != kAudioObjectUnknown, hasInput(device), !isBluetooth(device) else {
            throw AudioFailure("Auto Sync needs the Mac’s built-in microphone or a wired one. Choose one in System Settings → Sound → Input.")
        }
        let name = (try? value(device, kAudioObjectPropertyName, "" as CFString)) as String?
        return (device, name ?? "Mac microphone")
    }

    static func pcmBuffers(_ streams: [AudioObjectID], label: (Int) -> String) throws -> [PCMBuffer] {
        var channelOffset = 0
        var buffers: [PCMBuffer] = []
        for stream in streams {
            let format = try value(stream, kAudioStreamPropertyVirtualFormat, AudioStreamBasicDescription())
            let channels = Int(format.mChannelsPerFrame)
            guard (1...2).contains(channels), let pcm = PCM(format) else {
                let rate = format.mSampleRate.formatted(.number.precision(.fractionLength(0)))
                let id = String(format.mFormatID, radix: 16)
                let flags = String(format.mFormatFlags, radix: 16)
                throw AudioFailure("\(label(channelOffset)) has an unsupported audio format: \(rate) Hz, \(format.mBitsPerChannel)-bit, \(channels) channel(s), format 0x\(id), flags 0x\(flags).")
            }
            if format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0 {
                buffers += Array(repeating: PCMBuffer(channels: 1, pcm: pcm), count: channels)
            } else {
                buffers.append(PCMBuffer(channels: channels, pcm: pcm))
            }
            channelOffset += channels
        }
        return buffers
    }

    static func reportedLatencyMilliseconds(_ device: AudioObjectID) -> Int {
        let frames = (try? value(device, kAudioDevicePropertyLatency, UInt32(0), scope: kAudioDevicePropertyScopeOutput)) ?? 0
        let rate = playbackSampleRate(device) ?? 0
        guard frames > 0, rate > 0 else { return 0 }
        return Int((Double(frames) / Double(rate) * 1_000).rounded())
    }

    static func playbackSampleRate(_ device: AudioObjectID) -> Int? {
        // Prefer the hardware stream descriptor; a device's aggregate or
        // nominal clock rate can differ from the rate on the playback link.
        if let streams = try? ids(device, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput),
           let stream = streams.first,
           let format = try? value(stream, kAudioStreamPropertyPhysicalFormat, AudioStreamBasicDescription()),
           (8_000...192_000).contains(format.mSampleRate) {
            return Int(format.mSampleRate.rounded())
        }
        guard let rate = try? value(device, kAudioDevicePropertyNominalSampleRate, 0.0),
              (8_000...192_000).contains(rate) else { return nil }
        return Int(rate.rounded())
    }

    static func useOnlyTapInputs(_ id: AudioObjectID, proc: AudioDeviceIOProcID,
                                 streamCount: Int, tapStreams: Int) throws {
        guard streamCount > tapStreams else { return }
        let headerSize = MemoryLayout<AudioHardwareIOProcStreamUsage>.size - MemoryLayout<UInt32>.stride
        let size = headerSize + streamCount * MemoryLayout<UInt32>.stride
        let storage = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment)
        defer { storage.deallocate() }
        let usage = storage.bindMemory(to: AudioHardwareIOProcStreamUsage.self, capacity: 1)
        usage.initialize(to: AudioHardwareIOProcStreamUsage(
            mIOProc: unsafeBitCast(proc, to: UnsafeMutableRawPointer.self), mNumberStreams: UInt32(streamCount), mStreamIsOn: 0
        ))
        for index in 0..<streamCount {
            storage.storeBytes(of: UInt32(index >= streamCount - tapStreams ? 1 : 0),
                               toByteOffset: headerSize + index * MemoryLayout<UInt32>.stride, as: UInt32.self)
        }
        var property = address(kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeInput)
        try check(AudioObjectSetPropertyData(id, &property, 0, nil, UInt32(size), storage),
                  "Could not isolate system audio from hardware inputs")
    }
}

struct TapRoute {
    let object: AudioObjectID
    let uid: String
    let name: String
}

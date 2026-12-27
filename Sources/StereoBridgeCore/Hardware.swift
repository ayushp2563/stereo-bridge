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

    static func isFloatPCM(_ format: AudioStreamBasicDescription) -> Bool {
        let planar = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let storedChannels = planar ? 1 : format.mChannelsPerFrame
        return format.mFormatID == kAudioFormatLinearPCM
            && format.mFormatFlags & kAudioFormatFlagIsFloat != 0
            && format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0
            && format.mBitsPerChannel == 32
            && format.mBytesPerFrame == 4 * storedChannels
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

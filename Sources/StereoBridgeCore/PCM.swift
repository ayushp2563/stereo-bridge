import CoreAudio
import Foundation

// Description of samples in a HAL virtual stream, not the Bluetooth codec or
// the physical stream format. A device may expose integer PCM to its clients.
struct PCM: Equatable {
    private enum Storage: Equatable {
        case float32, float64, signed(bytes: Int, bits: Int, shift: Int)
    }

    static let float32 = PCM(.float32)
    private let storage: Storage

    private init(_ storage: Storage) { self.storage = storage }

    init?(_ format: AudioStreamBasicDescription) {
        let flags = format.mFormatFlags
        let planar = flags & kAudioFormatFlagIsNonInterleaved != 0
        let channels = planar ? 1 : format.mChannelsPerFrame
        guard format.mFormatID == kAudioFormatLinearPCM,
              flags & kAudioFormatFlagIsBigEndian == 0,
              channels > 0, format.mBytesPerFrame % channels == 0 else { return nil }
        let bytes = Int(format.mBytesPerFrame / channels)
        let bits = Int(format.mBitsPerChannel)
        if flags & kAudioFormatFlagIsFloat != 0 {
            switch (bytes, bits) {
            case (4, 32): storage = .float32
            case (8, 64): storage = .float64
            default: return nil
            }
        } else {
            guard flags & kAudioFormatFlagIsSignedInteger != 0, (1...4).contains(bytes),
                  (2...(bytes * 8)).contains(bits) else { return nil }
            let shift = flags & kAudioFormatFlagIsAlignedHigh != 0 ? bytes * 8 - bits : 0
            storage = .signed(bytes: bytes, bits: bits, shift: shift)
        }
    }

    var bytes: Int {
        switch storage {
        case .float32: 4
        case .float64: 8
        case .signed(let bytes, _, _): bytes
        }
    }

    func read(_ data: UnsafeRawPointer, at index: Int) -> Float {
        let sample = data.advanced(by: index * bytes)
        switch storage {
        case .float32:
            return sample.loadUnaligned(as: Float.self)
        case .float64:
            return Float(sample.loadUnaligned(as: Double.self))
        case .signed(let bytes, let bits, let shift):
            var raw: UInt32 = 0
            for byte in 0..<bytes {
                raw |= UInt32(sample.load(fromByteOffset: byte, as: UInt8.self)) << (byte * 8)
            }
            let signed = Int32(bitPattern: (raw >> shift) << (32 - bits)) >> (32 - bits)
            return Float(signed) / Float(Int64(1) << (bits - 1))
        }
    }

    func write(_ value: Float, to data: UnsafeMutableRawPointer, at index: Int) {
        let sample = data.advanced(by: index * bytes)
        switch storage {
        case .float32:
            sample.storeBytes(of: value, as: Float.self)
        case .float64:
            sample.storeBytes(of: Double(value), as: Double.self)
        case .signed(let bytes, let bits, let shift):
            let scale = Int64(1) << (bits - 1)
            let bounded = value.isFinite ? min(max(value, -1), 1) : 0
            let rounded = Int64((Double(bounded) * Double(scale)).rounded())
            let scaled = min(max(rounded, -scale), scale - 1)
            let raw = UInt32(truncatingIfNeeded: scaled) << shift
            for byte in 0..<bytes {
                sample.storeBytes(of: UInt8(truncatingIfNeeded: raw >> (byte * 8)), toByteOffset: byte, as: UInt8.self)
            }
        }
    }
}

struct PCMBuffer: Equatable {
    let channels: Int
    let pcm: PCM
}

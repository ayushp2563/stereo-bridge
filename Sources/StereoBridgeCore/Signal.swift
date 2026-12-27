import Foundation
import Synchronization

public enum SpeakerChannel: String, CaseIterable, Codable, Hashable, Sendable {
    case left, right, both, center
}

public struct SpeakerSettings: Codable, Equatable, Sendable {
    public var channel: SpeakerChannel
    public var volume: Double
    public var delayMilliseconds: Int

    public init(channel: SpeakerChannel = .both, volume: Double = 1, delayMilliseconds: Int = 0) {
        self.channel = channel
        self.volume = volume
        self.delayMilliseconds = delayMilliseconds
    }

    var packed: UInt64 {
        let gain = Float(volume.isFinite ? min(max(volume, 0), 1) : 0)
        let delay = UInt64(min(max(delayMilliseconds, 0), 500))
        let mode: UInt64 = switch channel {
        case .left: 0
        case .right: 1
        case .both: 2
        case .center: 3
        }
        return UInt64(gain.bitPattern) | (delay << 32) | (mode << 41)
    }
}

struct StereoFrame: Equatable {
    var left: Float = 0
    var right: Float = 0

    func interpolated(to next: StereoFrame, fraction: Float) -> StereoFrame {
        let remaining = 1 - fraction
        return StereoFrame(
            left: left * remaining + next.left * fraction,
            right: right * remaining + next.right * fraction
        )
    }
}

// Streams share an aggregate I/O period, but can have different frame counts
// in that period. Align the last frame of each buffer and carry the preceding
// sample over the boundary for interpolation (no look-ahead into the next I/O).
struct CyclePosition {
    let lower: Int
    let upper: Int
    let fraction: Float

    init(_ frame: Int, from frames: Int, to count: Int) {
        let numerator = (frame + 1) * count
        lower = numerator / frames - 1
        let remainder = numerator % frames
        upper = remainder == 0 ? lower : lower + 1
        fraction = Float(remainder) / Float(frames)
    }
}

func meterPeak(previous: Float, blockPeak: Float, frames: Int, sampleRate: Double) -> Float {
    // A fixed time constant keeps the meter responsive even when Core Audio
    // supplies large buffers. About 1.3 seconds to decay from full scale to 0.5%.
    let decay = Float(exp(-Double(frames) / (sampleRate * 0.25)))
    return max(min(blockPeak, 1), previous * decay)
}

struct Route: Equatable {
    let mode: UInt64
    let gain: Float
    let delay: Int

    init(_ packed: UInt64, sampleRate: Double) {
        gain = Float(bitPattern: UInt32(truncatingIfNeeded: packed))
        delay = Int((Double((packed >> 32) & 0x1ff) * sampleRate / 1_000).rounded())
        mode = packed >> 41
    }

    func sample(_ frame: StereoFrame, channel: Int, count: Int) -> Float {
        let value: Float = switch mode {
        case 0: frame.left
        case 1: frame.right
        case 3: frame.left * 0.5 + frame.right * 0.5
        default: count == 1 ? (frame.left + frame.right) * 0.5 : (channel == 0 ? frame.left : frame.right)
        }
        return min(max(value * gain, -1), 1)
    }
}

// Each slot has a single atomic configuration word. Only the HAL callback touches
// the history, tone counter and transition state.
final class RouteSlot {
    let settings: Atomic<UInt64>
    var current: Route
    var previous: Route

    init(_ setting: SpeakerSettings, sampleRate: Double) {
        settings = Atomic(setting.packed)
        current = Route(setting.packed, sampleRate: sampleRate)
        previous = current
    }
}

final class SignalMixer {
    let routes: [RouteSlot]
    let sampleRate: Double
    private let history: UnsafeMutablePointer<StereoFrame>
    private let capacity: Int
    private var cursor = 0
    private var toneFrame = 0
    private let tonePeriod: Int

    init(sampleRate: Double, settings: [SpeakerSettings], maximumBlockFrames: Int) {
        self.sampleRate = sampleRate
        routes = settings.map { RouteSlot($0, sampleRate: sampleRate) }
        capacity = Int(ceil(sampleRate * 0.5)) + maximumBlockFrames + 2
        history = .allocate(capacity: capacity)
        history.initialize(repeating: StereoFrame(), count: capacity)
        tonePeriod = Int((sampleRate * 2).rounded())
    }

    deinit {
        history.deinitialize(count: capacity)
        history.deallocate()
    }

    func beginBlock(soloSpeaker: Int? = nil) {
        for (index, route) in routes.enumerated() {
            route.previous = route.current
            let settings = route.settings.load(ordering: .relaxed)
            let effective = soloSpeaker == nil || soloSpeaker == index ? settings : settings & 0xFFFF_FFFF_0000_0000
            route.current = Route(effective, sampleRate: sampleRate)
        }
    }

    func write(_ signal: StereoFrame, at offset: Int) {
        history[(cursor + offset) % capacity] = StereoFrame(
            left: signal.left.isFinite ? signal.left : 0,
            right: signal.right.isFinite ? signal.right : 0
        )
    }

    func testSignal(syncPulse: Bool = false) -> StereoFrame {
        let elapsed = Double(toneFrame) / sampleRate
        toneFrame += 1
        if toneFrame == tonePeriod { toneFrame = 0 }

        if syncPulse {
            // A short, shaped pulse is easier to distinguish from an echo
            // than a sustained tone. Identical channels keep every routing
            // assignment (including a Center mix) at the same level.
            guard elapsed < 0.012 else { return StereoFrame() }
            let window = 0.5 - 0.5 * cos(2 * .pi * elapsed / 0.012)
            let sample = Float(0.22 * window * sin(2 * .pi * 1_600 * elapsed))
            return StereoFrame(left: sample, right: sample)
        }
        let isLeft = elapsed < 1
        let t = isLeft ? elapsed : elapsed - 1
        let envelope = max(0, min(1, t / 0.01, (0.32 - t) / 0.02))
        let sample = Float(0.22 * envelope * sin(2 * .pi * (isLeft ? 523.25 : 783.99) * t))
        return isLeft ? StereoFrame(left: sample) : StereoFrame(right: sample)
    }

    func sample(speaker: Int, channel: Int, count: Int, offset: Int, blockFrames: Int) -> Float {
        sample(speaker: speaker, channel: channel, count: count,
               position: CyclePosition(offset, from: blockFrames, to: blockFrames), blockFrames: blockFrames)
    }

    func sample(speaker: Int, channel: Int, count: Int, position: CyclePosition, blockFrames: Int) -> Float {
        let route = routes[speaker]
        let rampFrames = min(blockFrames, 128)
        let current = route.current
        let updatedValue = current.sample(frame(position, delay: current.delay), channel: channel, count: count)
        if position.lower >= rampFrames || route.previous == current { return updatedValue }

        let previous = route.previous
        let oldValue = previous.sample(frame(position, delay: previous.delay), channel: channel, count: count)
        let mix = min(1, (Float(position.lower + 1) + position.fraction) / Float(rampFrames))
        return oldValue + (updatedValue - oldValue) * mix
    }

    func endBlock(frames: Int) {
        cursor = (cursor + frames) % capacity
    }

    private func frame(_ offset: Int) -> StereoFrame {
        history[(cursor + offset + capacity) % capacity]
    }

    private func frame(_ position: CyclePosition, delay: Int) -> StereoFrame {
        let lower = frame(position.lower - delay)
        if position.fraction == 0 { return lower }
        return lower.interpolated(to: frame(position.upper - delay), fraction: position.fraction)
    }
}

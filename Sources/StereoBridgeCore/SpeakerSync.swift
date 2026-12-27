import Accelerate
import CoreAudio
import Foundation
import Synchronization

public struct SpeakerTiming: Equatable, Sendable {
    public enum Quality: Equatable, Sendable {
        case steady
        /// Arrivals moved by more than a fixed delay can correct.
        case unsteady
        case notHeard
    }

    public let quality: Quality
    /// Time from the Mac's output clock to the microphone.
    public let latencyMilliseconds: Double
    public let spreadMilliseconds: Double
}

public struct SyncReport: Equatable, Sendable {
    public let timings: [String: SpeakerTiming]
    public let microphone: String

    /// Delays that line every speaker up with the slowest one, or nil unless
    /// all speakers were measured reliably and fit in the adjustable range.
    public var delays: [String: Int]? {
        guard timings.count > 1, timings.values.allSatisfy({ $0.quality == .steady }),
              let slowest = timings.values.map(\.latencyMilliseconds).max() else { return nil }
        let result = timings.mapValues { Int((slowest - $0.latencyMilliseconds).rounded()) }
        return result.values.allSatisfy { $0 <= 500 } ? result : nil
    }
}

enum SyncChirp {
    static let duration = 0.12
    static let amplitude: Float = 0.4

    static func waveform(sampleRate: Double) -> [Float] {
        // Stay inside what small speakers and Bluetooth codecs reproduce.
        let start = 600.0
        let end = min(7_000, sampleRate * 0.4)
        let count = Int(duration * sampleRate)
        let sweep = (end - start) / duration
        return (0..<count).map { index in
            let time = Double(index) / sampleRate
            let edge = min(1, time / 0.01, (duration - time) / 0.01)
            let window = 0.5 - 0.5 * cos(.pi * edge)
            return Float(window * sin(2 * .pi * (start * time + 0.5 * sweep * time * time)))
        }
    }
}

// The render callback plays this schedule and records when each chirp left the
// Mac. `phase` hands ownership of `emissions` between threads.
final class SyncProbe: @unchecked Sendable {
    static let repeats = 3
    static let leadIn = 0.5
    /// Must exceed the longest latency searched for, so chirps never overlap.
    static let spacing = 0.8

    enum Phase { static let idle = 0, running = 1, finished = 2 }

    let phase = Atomic<Int>(Phase.idle)
    let speakerCount: Int
    let duration: Double
    private let waveform: UnsafeMutablePointer<Float>
    private let waveformCount: Int
    private let emissions: UnsafeMutablePointer<UInt64>
    private let emissionCount: Int
    private let sampleRate: Double
    private let leadInFrames: Int
    private let spacingFrames: Int
    private let hostTicksPerFrame: Double
    private var position = 0

    init(sampleRate: Double, speakerCount: Int) {
        self.sampleRate = sampleRate
        self.speakerCount = speakerCount
        let samples = SyncChirp.waveform(sampleRate: sampleRate).map { $0 * SyncChirp.amplitude }
        waveformCount = samples.count
        waveform = .allocate(capacity: samples.count)
        waveform.initialize(from: samples, count: samples.count)
        emissionCount = speakerCount * Self.repeats
        emissions = .allocate(capacity: emissionCount)
        emissions.initialize(repeating: 0, count: emissionCount)
        leadInFrames = Int(Self.leadIn * sampleRate)
        spacingFrames = Int(Self.spacing * sampleRate)
        duration = Self.leadIn + Double(emissionCount) * Self.spacing
        hostTicksPerFrame = Double(AudioConvertNanosToHostTime(1_000_000_000)) / sampleRate
    }

    deinit {
        waveform.deallocate()
        emissions.deallocate()
    }

    var isRunning: Bool { phase.load(ordering: .acquiring) == Phase.running }

    func begin() {
        phase.store(Phase.running, ordering: .releasing)
    }

    /// Host times indexed by repeat, then speaker. Valid once the schedule finishes.
    func finishedEmissions() -> [UInt64]? {
        guard phase.load(ordering: .acquiring) == Phase.finished else { return nil }
        return Array(UnsafeBufferPointer(start: emissions, count: emissionCount))
    }

    func reset() { phase.store(Phase.idle, ordering: .releasing) }

    // MARK: Render thread

    func beginBlock(frames: Int, hostTime: UInt64) {
        let end = position + frames
        for index in 0..<emissionCount {
            let start = leadInFrames + index * spacingFrames
            if start >= position, start < end {
                emissions[index] = hostTime + UInt64(Double(start - position) * hostTicksPerFrame)
            }
        }
    }

    func sample(speaker: Int, position cycle: CyclePosition) -> Float {
        let lower = value(speaker: speaker, at: position + cycle.lower)
        if cycle.fraction == 0 { return lower }
        return lower + (value(speaker: speaker, at: position + cycle.upper) - lower) * cycle.fraction
    }

    func endBlock(frames: Int) {
        position += frames
        if position >= leadInFrames + emissionCount * spacingFrames {
            position = 0
            phase.store(Phase.finished, ordering: .releasing)
        }
    }

    private func value(speaker: Int, at frame: Int) -> Float {
        let elapsed = frame - leadInFrames
        guard elapsed >= 0 else { return 0 }
        let index = elapsed / spacingFrames
        let offset = elapsed % spacingFrames
        guard index < emissionCount, index % speakerCount == speaker, offset < waveformCount else { return 0 }
        return waveform[offset]
    }
}

enum SyncAnalysis {
    static let maximumLatency = 0.75
    /// Codec framing jitters by a few milliseconds; more than this is not a fixed offset.
    static let steadySpread = 6.0
    private static let minimumPeakToNoise: Float = 7

    /// `emissions` holds recording positions (in samples) by repeat, then speaker.
    static func timings(recording: [Float], sampleRate: Double, emissions: [Double], speakerCount: Int) -> [SpeakerTiming] {
        let chirp = SyncChirp.waveform(sampleRate: sampleRate)
        return (0..<speakerCount).map { speaker in
            let arrivals = stride(from: speaker, to: emissions.count, by: speakerCount).compactMap { index in
                arrival(of: chirp, in: recording, after: emissions[index], sampleRate: sampleRate)
            }.sorted()
            // Two agreeing chirps out of three can outvote a cough or a dropout.
            guard arrivals.count >= 2 else {
                return SpeakerTiming(quality: .notHeard, latencyMilliseconds: 0, spreadMilliseconds: 0)
            }
            let pairs = zip(arrivals, arrivals.dropFirst())
            let closest = pairs.min { $0.1 - $0.0 < $1.1 - $1.0 }!
            let spread = closest.1 - closest.0
            let median = arrivals.count == 3 && arrivals[2] - arrivals[0] <= steadySpread
                ? arrivals[1] : (closest.0 + closest.1) / 2
            return SpeakerTiming(quality: spread <= steadySpread ? .steady : .unsteady,
                                 latencyMilliseconds: median, spreadMilliseconds: arrivals.last! - arrivals[0])
        }
    }

    static func arrival(of chirp: [Float], in recording: [Float], after start: Double, sampleRate: Double) -> Double? {
        let first = Int(start.rounded())
        let lags = Int(maximumLatency * sampleRate)
        guard first >= 0, first + lags + chirp.count <= recording.count else { return nil }
        var correlation = [Float](repeating: 0, count: lags)
        recording.withUnsafeBufferPointer { samples in
            vDSP_conv(samples.baseAddress! + first, 1, chirp, 1, &correlation, 1, vDSP_Length(lags), vDSP_Length(chirp.count))
        }
        // Some speakers invert polarity.
        vDSP.absolute(correlation, result: &correlation)
        let peak = vDSP.maximum(correlation)
        let noise = vDSP.rootMeanSquare(correlation)
        guard peak > 0, noise > 0, peak / noise >= minimumPeakToNoise else { return nil }

        // A wall reflection can beat the direct sound, but always arrives later.
        let strongest = correlation.firstIndex(of: peak)!
        let earliest = max(0, strongest - Int(0.012 * sampleRate))
        var index = (earliest...strongest).first { correlation[$0] >= peak * 0.5 } ?? strongest
        while index + 1 < lags, correlation[index + 1] > correlation[index] { index += 1 }
        return (Double(first + index) - start) / sampleRate * 1_000
    }
}

// Records one input directly through the HAL. It never opens a Bluetooth
// microphone, which would switch that speaker to low-quality call audio.
final class MicrophoneRecorder {
    let name: String
    let sampleRate: Double
    private let device: AudioObjectID
    private let capture: Capture
    private var proc: AudioDeviceIOProcID?
    private var didStart = false

    // Written only by the input callback; read only after AudioDeviceStop returns.
    private final class Capture: @unchecked Sendable {
        struct Anchor {
            var hostTime: UInt64
            var index: Int
        }

        let samples: UnsafeMutablePointer<Float>
        let capacity: Int
        let anchors: UnsafeMutablePointer<Anchor>
        let anchorCapacity: Int
        var anchorCount = 0
        var firstSampleTime: Double?
        let format: PCMBuffer

        init(capacity: Int, format: PCMBuffer) {
            self.capacity = capacity
            self.format = format
            samples = .allocate(capacity: capacity)
            samples.initialize(repeating: 0, count: capacity)
            anchorCapacity = capacity / 16
            anchors = .allocate(capacity: anchorCapacity)
        }

        deinit {
            samples.deallocate()
            anchors.deallocate()
        }

        func append(_ list: UnsafePointer<AudioBufferList>, at time: AudioTimeStamp) {
            let buffer = list.pointee.mBuffers
            let frameBytes = format.channels * format.pcm.bytes
            guard list.pointee.mNumberBuffers > 0, Int(buffer.mNumberChannels) == format.channels,
                  let data = buffer.mData, anchorCount < anchorCapacity else { return }
            // Position by device time so a missed callback leaves a gap instead
            // of shifting everything after it.
            let origin = firstSampleTime ?? time.mSampleTime
            firstSampleTime = origin
            let index = Int(time.mSampleTime - origin)
            let frames = Int(buffer.mDataByteSize) / frameBytes
            guard index >= 0, index + frames <= capacity else { return }
            for frame in 0..<frames {
                let value = format.pcm.read(data, at: frame * format.channels)
                samples[index + frame] = value.isFinite ? value : 0
            }
            anchors[anchorCount] = Anchor(hostTime: time.mHostTime, index: index)
            anchorCount += 1
        }
    }

    init(maximumDuration: Double) throws {
        let input = try HAL.measurementMicrophone()
        device = input.device
        name = input.name
        let streams = try HAL.ids(device, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
        guard let stream = streams.first else { throw AudioFailure("The Mac’s microphone has no input stream.") }
        let description = try HAL.value(stream, kAudioStreamPropertyVirtualFormat, AudioStreamBasicDescription())
        guard let pcm = PCM(description), description.mChannelsPerFrame > 0 else {
            throw AudioFailure("The Mac’s microphone uses an unsupported audio format.")
        }
        sampleRate = description.mSampleRate
        guard (16_000...192_000).contains(sampleRate) else {
            throw AudioFailure("The Mac’s microphone sample rate is too low to measure speakers.")
        }
        let planar = description.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        capture = Capture(capacity: Int(maximumDuration * sampleRate),
                          format: PCMBuffer(channels: planar ? 1 : Int(description.mChannelsPerFrame), pcm: pcm))
        let queue = DispatchQueue(label: "com.stereobridge.mac.microphone", qos: .userInteractive)
        let capture = capture
        try HAL.check(AudioDeviceCreateIOProcIDWithBlock(&proc, device, queue) { _, input, inputTime, _, _ in
            capture.append(input, at: inputTime.pointee)
        }, "Could not open the Mac’s microphone")
        guard let proc else { throw AudioFailure("Could not open the Mac’s microphone.") }
        try HAL.check(AudioDeviceStart(device, proc), "Could not start the Mac’s microphone")
        didStart = true
    }

    deinit { close() }

    private func close() {
        guard let proc else { return }
        if didStart { AudioDeviceStop(device, proc) }
        AudioDeviceDestroyIOProcID(device, proc)
        self.proc = nil
    }

    /// Stops recording and maps output host times to recording positions.
    func finish(emissions: [UInt64]) throws -> (recording: [Float], emissions: [Double]) {
        close()
        guard capture.anchorCount > 0 else { throw AudioFailure("The Mac’s microphone did not deliver any audio.") }
        let anchors = UnsafeBufferPointer(start: capture.anchors, count: capture.anchorCount)
        let recording = Array(UnsafeBufferPointer(start: capture.samples, count: capture.capacity))
        guard recording.contains(where: { $0 != 0 }) else {
            throw AudioFailure("The Mac’s microphone is silent. Allow Stereo Bridge in System Settings → Privacy & Security → Microphone, then try again.")
        }
        let samplesPerTick = sampleRate / Double(AudioConvertNanosToHostTime(1_000_000_000))
        let positions = emissions.map { time in
            let anchor = anchors.last { $0.hostTime <= time } ?? anchors[0]
            return Double(anchor.index) + (Double(time) - Double(anchor.hostTime)) * samplesPerTick
        }
        return (recording, positions)
    }
}

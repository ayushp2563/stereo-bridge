import CoreAudio
import Foundation
import Synchronization

final class OutputProbe {
    let level = Atomic<UInt32>(0)
    let cycles = Atomic<UInt64>(0)
    // Scratch touched only by the single HAL render callback.
    var pendingBuffers = 0
    var bufferCount = 0
    var peak: Float = 0
}

// Immutable topology; only the one HAL IOProc calls render. Settings and
// diagnostics cross to the UI through atomics.
final class RenderBlock: @unchecked Sendable {
    let mixer: SignalMixer
    let level = Atomic<UInt32>(0)
    let fault = Atomic<Int>(0)
    let callbacks = Atomic<UInt64>(0)
    let soloIndex = Atomic<Int>(-1)
    let outputProbes: [OutputProbe]
    let syncProbe: SyncProbe
    private let usesTap: Bool
    private let syncPulse: Bool
    private let tapBuffers: [PCMBuffer]
    private let totalInputBuffers: Int
    private let bufferMap: [OutputBuffer]
    private let clockBuffer: Int
    private var previousInput = StereoFrame()
    private var programGain: Float = 1
    private static let maximumFrames = 16_384

    private struct OutputBuffer {
        let speaker: Int
        let firstChannel: Int
        let format: PCMBuffer
        let speakerChannels: Int
    }

    init(rate: Double, tapBuffers: [PCMBuffer], totalInputBuffers: Int, speakerChannels: [Int], outputBuffers: [PCMBuffer],
         settings: [SpeakerSettings], movieStrength: Double = 0, clockSpeaker: Int = 0, syncPulse: Bool = false) throws {
        usesTap = !tapBuffers.isEmpty
        self.syncPulse = syncPulse
        self.tapBuffers = tapBuffers
        self.totalInputBuffers = totalInputBuffers
        mixer = SignalMixer(sampleRate: rate, settings: settings, movieStrength: syncPulse ? 0 : movieStrength,
                            maximumBlockFrames: Self.maximumFrames)
        syncProbe = SyncProbe(sampleRate: rate, speakerCount: speakerChannels.count)

        var index = 0
        var firstChannel = 0
        bufferMap = try outputBuffers.map { format in
            let channels = format.channels
            guard index < speakerChannels.count, channels > 0,
                  firstChannel + channels <= speakerChannels[index] else {
                throw AudioFailure("macOS did not expose separate channels for the selected outputs.")
            }
            let result = OutputBuffer(speaker: index, firstChannel: firstChannel, format: format,
                                      speakerChannels: speakerChannels[index])
            firstChannel += channels
            if firstChannel == speakerChannels[index] {
                index += 1
                firstChannel = 0
            }
            return result
        }
        guard index == speakerChannels.count else {
            throw AudioFailure("macOS did not expose all selected speaker channels.")
        }
        guard let clockBuffer = bufferMap.firstIndex(where: { $0.speaker == clockSpeaker }) else {
            throw AudioFailure("Core Audio did not expose buffers for the clock speaker.")
        }
        self.clockBuffer = clockBuffer
        let probes = speakerChannels.map { _ in OutputProbe() }
        for mapping in bufferMap { probes[mapping.speaker].bufferCount += 1 }
        outputProbes = probes
    }

    func render(input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>, hostTime: UInt64 = 0) {
        let outputs = UnsafeMutableAudioBufferListPointer(output)
        if fault.load(ordering: .relaxed) != 0 {
            silence(outputs)
            return
        }
        guard outputs.count == bufferMap.count else {
            fail(outputs, reason: 1)
            return
        }
        var frames = 0
        for index in outputs.indices {
            let buffer = outputs[index]
            let format = bufferMap[index].format
            let frameBytes = format.channels * format.pcm.bytes
            guard format.channels == Int(buffer.mNumberChannels),
                  Int(buffer.mDataByteSize).isMultiple(of: frameBytes) else {
                fail(outputs, reason: 2)
                return
            }
            let count = Int(buffer.mDataByteSize) / frameBytes
            guard count <= Self.maximumFrames else {
                fail(outputs, reason: 3)
                return
            }
            if index == clockBuffer { frames = count }
        }
        // The clock speaker's stream defines
        // the timebase for tones, delay, and metering. It can be empty while
        // Core Audio primes a link; other speakers resume on the next cycle.
        guard frames > 0, outputs.contains(where: { $0.mData != nil && $0.mDataByteSize > 0 }) else {
            silence(outputs)
            return
        }
        _ = callbacks.wrappingAdd(1, ordering: .relaxed)

        // Hardware inputs are disabled. The tap provides the trailing
        // interleaved stereo buffer (or two planar mono buffers).
        var left: UnsafeRawPointer?
        var right: UnsafeRawPointer?
        let stride = tapBuffers.count == 1 ? 2 : 1
        let rightChannel = stride - 1
        var available = 0
        if usesTap {
            let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            if inputs.count == totalInputBuffers {
                let first = inputs[inputs.count - tapBuffers.count]
                let last = inputs[inputs.count - 1]
                let firstFormat = tapBuffers[0]
                let lastFormat = tapBuffers[tapBuffers.count - 1]
                let firstFrameBytes = firstFormat.channels * firstFormat.pcm.bytes
                let lastFrameBytes = lastFormat.channels * lastFormat.pcm.bytes
                if first.mNumberChannels == firstFormat.channels, last.mNumberChannels == lastFormat.channels,
                   Int(first.mDataByteSize).isMultiple(of: firstFrameBytes),
                   Int(last.mDataByteSize).isMultiple(of: lastFrameBytes) {
                    available = min(Int(first.mDataByteSize) / firstFrameBytes, Int(last.mDataByteSize) / lastFrameBytes)
                    left = first.mData.map { UnsafeRawPointer($0) }
                    right = last.mData.map { UnsafeRawPointer($0) }
                }
            }
        }

        let input: StereoInput?
        if let left, let right, (1...Self.maximumFrames).contains(available) {
            input = StereoInput(left: left, right: right, leftPCM: tapBuffers[0].pcm,
                                rightPCM: tapBuffers[tapBuffers.count - 1].pcm, stride: stride,
                                rightChannel: rightChannel, frames: available, previous: previousInput)
        } else {
            input = nil
        }
        let solo = soloIndex.load(ordering: .relaxed)
        mixer.beginBlock(soloSpeaker: solo >= 0 ? solo : nil)
        var peak: Float = 0
        for offset in 0..<frames {
            let signal: StereoFrame
            if !usesTap {
                signal = mixer.testSignal(syncPulse: syncPulse)
            } else if let input {
                signal = input.sample(at: offset, outputFrames: frames)
            } else {
                signal = StereoFrame()
            }
            mixer.write(signal, at: offset)
            if signal.left.isFinite, signal.right.isFinite {
                peak = max(peak, abs(signal.left), abs(signal.right))
            }
        }
        previousInput = input?.frame(at: available - 1) ?? StereoFrame()
        let lastLevel = Float(bitPattern: level.load(ordering: .relaxed))
        let nextLevel = meterPeak(previous: lastLevel, blockPeak: peak, frames: frames, sampleRate: mixer.sampleRate)
        level.store(nextLevel.bitPattern, ordering: .relaxed)

        for probe in outputProbes {
            probe.pendingBuffers = probe.bufferCount
            probe.peak = 0
        }
        // Program audio is muted while measuring, so only the chirp reaches the
        // microphone. Ramp over the block to avoid a click at either end.
        let measuring = syncProbe.isRunning
        if measuring { syncProbe.beginBlock(frames: frames, hostTime: hostTime) }
        let startGain = programGain
        let endGain: Float = measuring ? 0 : 1
        programGain = endGain
        for index in outputs.indices {
            let buffer = outputs[index]
            let mapping = bufferMap[index]
            guard let samples = buffer.mData, buffer.mDataByteSize > 0 else { continue }
            let probe = outputProbes[mapping.speaker]
            probe.pendingBuffers -= 1
            let format = mapping.format
            let outputFrames = Int(buffer.mDataByteSize) / (format.channels * format.pcm.bytes)
            for frame in 0..<outputFrames {
                let position = CyclePosition(frame, from: outputFrames, to: frames)
                let gain = startGain == endGain ? endGain
                    : startGain + (endGain - startGain) * Float(frame + 1) / Float(outputFrames)
                let chirp = measuring ? syncProbe.sample(speaker: mapping.speaker, position: position) : 0
                for channel in 0..<format.channels {
                    let program = mixer.sample(
                        speaker: mapping.speaker, channel: mapping.firstChannel + channel,
                        count: mapping.speakerChannels, position: position, blockFrames: frames
                    )
                    let value = program * gain + chirp
                    format.pcm.write(value, to: samples, at: frame * format.channels + channel)
                    probe.peak = max(probe.peak, abs(value))
                }
            }
        }
        for probe in outputProbes {
            let previous = Float(bitPattern: probe.level.load(ordering: .relaxed))
            let measured = meterPeak(previous: previous, blockPeak: probe.peak, frames: frames, sampleRate: mixer.sampleRate)
            probe.level.store(measured.bitPattern, ordering: .relaxed)
            if probe.pendingBuffers == 0 { _ = probe.cycles.wrappingAdd(1, ordering: .relaxed) }
        }
        if measuring { syncProbe.endBlock(frames: frames) }
        mixer.endBlock(frames: frames)
    }

    private func fail(_ outputs: UnsafeMutableAudioBufferListPointer, reason: Int) {
        fault.store(reason, ordering: .relaxed)
        silence(outputs)
    }

    private func silence(_ outputs: UnsafeMutableAudioBufferListPointer) {
        for output in outputs {
            if let data = output.mData { memset(data, 0, Int(output.mDataByteSize)) }
        }
    }
}

private struct StereoInput {
    let left: UnsafeRawPointer
    let right: UnsafeRawPointer
    let leftPCM: PCM
    let rightPCM: PCM
    let stride: Int
    let rightChannel: Int
    let frames: Int
    let previous: StereoFrame

    func sample(at index: Int, outputFrames: Int) -> StereoFrame {
        let position = CyclePosition(index, from: outputFrames, to: frames)
        let lower = frame(at: position.lower)
        if position.fraction == 0 { return lower }
        return lower.interpolated(to: frame(at: position.upper), fraction: position.fraction)
    }

    func frame(at index: Int) -> StereoFrame {
        if index < 0 { return previous }
        let l = leftPCM.read(left, at: index * stride)
        let r = rightPCM.read(right, at: index * stride + rightChannel)
        return StereoFrame(left: l.isFinite ? l : 0, right: r.isFinite ? r : 0)
    }
}

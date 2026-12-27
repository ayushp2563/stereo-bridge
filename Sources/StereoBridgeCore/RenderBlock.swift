import CoreAudio
import Foundation
import Synchronization

// Immutable topology; only the one HAL IOProc calls render. Settings and
// diagnostics cross to the UI through atomics.
final class RenderBlock: @unchecked Sendable {
    let mixer: SignalMixer
    let level = Atomic<UInt32>(0)
    let fault = Atomic<Int>(0)
    let callbacks = Atomic<UInt64>(0)
    private let usesTap: Bool
    private let tapBuffers: [Int]
    private let totalInputBuffers: Int
    private let bufferMap: [OutputBuffer]
    private static let maximumFrames = 16_384

    private struct OutputBuffer {
        let speaker: Int
        let firstChannel: Int
        let bufferChannels: Int
        let speakerChannels: Int
    }

    init(rate: Double, tapBuffers: [Int], totalInputBuffers: Int, speakerChannels: [Int], outputBuffers: [Int],
         settings: [SpeakerSettings]) throws {
        usesTap = !tapBuffers.isEmpty
        self.tapBuffers = tapBuffers
        self.totalInputBuffers = totalInputBuffers
        mixer = SignalMixer(sampleRate: rate, settings: settings, maximumBlockFrames: Self.maximumFrames)

        var index = 0
        var firstChannel = 0
        bufferMap = try outputBuffers.map { channels in
            guard index < speakerChannels.count, channels > 0,
                  firstChannel + channels <= speakerChannels[index] else {
                throw AudioFailure("macOS did not expose separate channels for the selected outputs.")
            }
            let result = OutputBuffer(speaker: index, firstChannel: firstChannel, bufferChannels: channels,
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
    }

    func render(input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>) {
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
            let channels = bufferMap[index].bufferChannels
            let frameBytes = channels * MemoryLayout<Float>.stride
            guard channels == Int(buffer.mNumberChannels),
                  Int(buffer.mDataByteSize).isMultiple(of: frameBytes) else {
                fail(outputs, reason: 2)
                return
            }
            let count = Int(buffer.mDataByteSize) / frameBytes
            // Some devices occasionally provide a zero-sized or unavailable
            // buffer (e.g. while priming or changing I/O scheduling). This
            // is not a channel layout change; let the next valid block play.
            guard count > 0, buffer.mData != nil else {
                silence(outputs)
                return
            }
            guard count <= Self.maximumFrames, index == 0 || count == frames else {
                fail(outputs, reason: 3)
                return
            }
            frames = count
        }
        guard frames > 0 else { return }
        _ = callbacks.wrappingAdd(1, ordering: .relaxed)

        // Hardware inputs are disabled. The tap provides the trailing
        // interleaved stereo buffer (or two planar mono buffers).
        var left: UnsafePointer<Float>?
        var right: UnsafePointer<Float>?
        var stride = 1
        var available = 0
        if usesTap {
            let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            if inputs.count == totalInputBuffers {
                let first = inputs[inputs.count - tapBuffers.count]
                let last = inputs[inputs.count - 1]
                if first.mNumberChannels == tapBuffers[0], last.mNumberChannels == tapBuffers[tapBuffers.count - 1] {
                    stride = tapBuffers.count == 1 ? 2 : 1
                    available = min(Int(first.mDataByteSize), Int(last.mDataByteSize)) / (4 * stride)
                    left = first.mData.map { UnsafePointer($0.assumingMemoryBound(to: Float.self)) }
                    right = last.mData.map { UnsafePointer($0.assumingMemoryBound(to: Float.self) + (stride - 1)) }
                }
            }
        }

        mixer.beginBlock()
        var peak: Float = 0
        for offset in 0..<frames {
            let signal: StereoFrame
            if !usesTap {
                signal = mixer.testSignal()
            } else if let left, let right, offset < available {
                signal = StereoFrame(left: left[offset * stride], right: right[offset * stride])
            } else {
                signal = StereoFrame()
            }
            mixer.write(signal, at: offset)
            if signal.left.isFinite, signal.right.isFinite {
                peak = max(peak, abs(signal.left), abs(signal.right))
            }
        }
        let lastLevel = Float(bitPattern: level.load(ordering: .relaxed))
        let nextLevel = meterPeak(previous: lastLevel, blockPeak: peak, frames: frames, sampleRate: mixer.sampleRate)
        level.store(nextLevel.bitPattern, ordering: .relaxed)

        for index in outputs.indices {
            let buffer = outputs[index]
            let mapping = bufferMap[index]
            let samples = buffer.mData!.assumingMemoryBound(to: Float.self)
            for frame in 0..<frames {
                for channel in 0..<mapping.bufferChannels {
                    samples[frame * mapping.bufferChannels + channel] = mixer.sample(
                        speaker: mapping.speaker, channel: mapping.firstChannel + channel,
                        count: mapping.speakerChannels, offset: frame, blockFrames: frames
                    )
                }
            }
        }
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

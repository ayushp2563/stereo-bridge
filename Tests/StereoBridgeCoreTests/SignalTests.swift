import CoreAudio
import Testing
@testable import StereoBridgeCore

@Test func bothPreservesStereoAndAveragesToMono() {
    let route = Route(SpeakerSettings().packed, sampleRate: 48_000)
    let frame = MixFrame(StereoFrame(left: 0.75, right: -0.25))
    #expect(route.sample(frame, channel: 0, count: 2) == 0.75)
    #expect(route.sample(frame, channel: 1, count: 2) == -0.25)
    #expect(route.sample(frame, channel: 0, count: 1) == 0.25)
}

@Test func centerMixBlendsStereoAndDuplicatesItOnStereoSpeakers() {
    let route = Route(SpeakerSettings(channel: .center, volume: 0.5).packed, sampleRate: 48_000)
    let asymmetric = MixFrame(StereoFrame(left: 0.75, right: -0.25))
    #expect(route.sample(asymmetric, channel: 0, count: 2) == 0.125)
    #expect(route.sample(asymmetric, channel: 1, count: 2) == 0.125)
    #expect(route.sample(asymmetric, channel: 0, count: 1) == 0.125)
    #expect(route.sample(MixFrame(StereoFrame(left: 0.8, right: -0.8)), channel: 0, count: 2) == 0)
}

@Test func unchangedStereoRoutePreservesEveryInRangeSample() {
    let mixer = SignalMixer(sampleRate: 48_000, settings: [SpeakerSettings()], maximumBlockFrames: 128)
    for block in 0..<4 {
        mixer.beginBlock()
        for offset in 0..<128 {
            let frame = Float(1 + offset + block * 128) / 512
            mixer.write(StereoFrame(left: frame, right: -frame), at: offset)
        }
        for offset in 0..<128 {
            let frame = Float(1 + offset + block * 128) / 512
            #expect(mixer.sample(speaker: 0, channel: 0, count: 2, offset: offset, blockFrames: 128) == frame)
            #expect(mixer.sample(speaker: 0, channel: 1, count: 2, offset: offset, blockFrames: 128) == -frame)
        }
        mixer.endBlock(frames: 128)
    }
}

@Test func assignedChannelPlaysOnBothSidesOfBluetoothEndpoint() {
    let frame = MixFrame(StereoFrame(left: 0.75, right: -0.25))
    let right = Route(SpeakerSettings(channel: .right, volume: 0.5).packed, sampleRate: 48_000)
    #expect(right.sample(frame, channel: 0, count: 2) == -0.125)
    #expect(right.sample(frame, channel: 1, count: 2) == -0.125)
    let left = Route(SpeakerSettings(channel: .left).packed, sampleRate: 48_000)
    #expect(left.sample(frame, channel: 0, count: 1) == 0.75)
}

@Test func delayAndGainAreBounded() {
    let capped = Route(SpeakerSettings(volume: 4, delayMilliseconds: 10_000).packed, sampleRate: 44_100)
    let muted = Route(SpeakerSettings(volume: .nan, delayMilliseconds: -1).packed, sampleRate: 44_100)
    #expect(capped.gain == 1)
    #expect(capped.delay == 22_050)
    #expect(muted.gain == 0)
    #expect(muted.delay == 0)
}

@Test func meterReleaseUsesElapsedTimeRatherThanCallbackCount() {
    let rate = 48_000.0
    let oneBlock = meterPeak(previous: 1, blockPeak: 0, frames: 72_000, sampleRate: rate)
    var manyBlocks: Float = 1
    for _ in 0..<150 {
        manyBlocks = meterPeak(previous: manyBlocks, blockPeak: 0, frames: 480, sampleRate: rate)
    }
    #expect(oneBlock < 0.005)
    #expect(abs(oneBlock - manyBlocks) < 0.00001)
    #expect(meterPeak(previous: 0, blockPeak: 0.2, frames: 480, sampleRate: rate) == 0.2)
}

@Test func delayCrossesRenderBlocksWithoutAffectingOtherSpeakers() {
    let mixer = SignalMixer(sampleRate: 1_000, settings: [
        SpeakerSettings(channel: .left),
        SpeakerSettings(channel: .right, delayMilliseconds: 3)
    ], maximumBlockFrames: 2)
    mixer.beginBlock()
    mixer.write(StereoFrame(left: 0.5, right: 0.75), at: 0)
    mixer.write(StereoFrame(), at: 1)
    #expect(mixer.sample(speaker: 0, channel: 0, count: 1, offset: 0, blockFrames: 2) == 0.5)
    #expect(mixer.sample(speaker: 1, channel: 0, count: 1, offset: 0, blockFrames: 2) == 0)
    mixer.endBlock(frames: 2)
    mixer.beginBlock()
    mixer.write(StereoFrame(), at: 0)
    mixer.write(StereoFrame(), at: 1)
    #expect(mixer.sample(speaker: 0, channel: 0, count: 1, offset: 1, blockFrames: 2) == 0)
    #expect(mixer.sample(speaker: 1, channel: 0, count: 1, offset: 1, blockFrames: 2) == 0.75)
}

@Test func delayHistorySurvivesRingWrap() {
    let mixer = SignalMixer(sampleRate: 10, settings: [SpeakerSettings(delayMilliseconds: 500)], maximumBlockFrames: 2)
    for frame in 0..<24 {
        mixer.beginBlock()
        mixer.write(StereoFrame(left: Float(frame) / 32), at: 0)
        #expect(mixer.sample(speaker: 0, channel: 0, count: 2, offset: 0, blockFrames: 1) == Float(max(0, frame - 5)) / 32)
        mixer.endBlock(frames: 1)
    }
}

@Test func liveRoutingChangesCrossfade() {
    let mixer = SignalMixer(sampleRate: 48_000, settings: [SpeakerSettings(channel: .left)], maximumBlockFrames: 2)
    mixer.routes[0].settings.store(SpeakerSettings(channel: .right).packed, ordering: .relaxed)
    mixer.beginBlock()
    mixer.write(StereoFrame(left: 1), at: 0)
    mixer.write(StereoFrame(left: 1), at: 1)
    #expect(mixer.sample(speaker: 0, channel: 0, count: 2, offset: 0, blockFrames: 2) == 0.5)
    #expect(mixer.sample(speaker: 0, channel: 0, count: 2, offset: 1, blockFrames: 2) == 0)
}

@Test func soloMutesOtherSpeakersAndRestoresTheirSettings() {
    let mixer = SignalMixer(sampleRate: 48_000, settings: [
        .init(channel: .left, volume: 0.5), .init(channel: .right, volume: 0.75)
    ], maximumBlockFrames: 1)
    mixer.beginBlock(soloSpeaker: 1)
    mixer.write(StereoFrame(left: 0.5, right: -0.5), at: 0)
    #expect(mixer.sample(speaker: 0, channel: 0, count: 1, offset: 0, blockFrames: 1) == 0)
    #expect(mixer.sample(speaker: 1, channel: 0, count: 1, offset: 0, blockFrames: 1) == -0.375)
    mixer.endBlock(frames: 1)

    mixer.beginBlock()
    mixer.write(StereoFrame(left: 0.5, right: -0.5), at: 0)
    #expect(mixer.sample(speaker: 0, channel: 0, count: 1, offset: 0, blockFrames: 1) == 0.25)
    #expect(mixer.sample(speaker: 1, channel: 0, count: 1, offset: 0, blockFrames: 1) == -0.375)
}

@Test func calibrationToneAlternatesWithQuietGaps() {
    let mixer = SignalMixer(sampleRate: 8_000, settings: [], maximumBlockFrames: 1)
    var left: Float = 0
    var right: Float = 0
    for index in 0..<16_000 {
        let frame = mixer.testSignal()
        if index < 8_000 {
            #expect(frame.right == 0)
            left = max(left, abs(frame.left))
        } else {
            #expect(frame.left == 0)
            right = max(right, abs(frame.right))
        }
        if (3_000..<8_000).contains(index) || index >= 11_000 {
            #expect(frame == StereoFrame())
        }
    }
    #expect(left > 0.1)
    #expect(right > 0.1)
}

@Test func syncPulseIsIdenticalAcrossChannelsAndRepeatsWithSilenceBetweenHits() {
    let rate = 8_000.0
    let mixer = SignalMixer(sampleRate: rate, settings: [], maximumBlockFrames: 1)
    var pulse: [StereoFrame] = []
    for frame in 0..<16_000 {
        let value = mixer.testSignal(syncPulse: true)
        if frame < 96 {
            #expect(value.left == value.right)
            pulse.append(value)
        } else {
            #expect(value == StereoFrame())
        }
    }
    #expect(pulse.contains { $0.left > 0.1 })
    for value in pulse {
        #expect(mixer.testSignal(syncPulse: true) == value)
    }
}

@Test func syncPulseSupportsIndependentDelayForThreeChannelAssignments() {
    let rate = 8_000.0
    let mixer = SignalMixer(sampleRate: rate, settings: [
        .init(channel: .left, delayMilliseconds: 10),
        .init(channel: .center),
        .init(channel: .right, delayMilliseconds: 25)
    ], maximumBlockFrames: 240)
    mixer.beginBlock()
    for frame in 0..<240 {
        mixer.write(mixer.testSignal(syncPulse: true), at: frame)
    }
    let firstPulseFrame = (0..<96).first {
        abs(mixer.sample(speaker: 1, channel: 0, count: 2, offset: $0, blockFrames: 240)) > 0.02
    }
    guard let firstPulseFrame else {
        Issue.record("Center output did not receive the sync pulse")
        return
    }
    for (speaker, delay) in [(0, 80), (2, 200)] {
        let first = (0..<240).first {
            abs(mixer.sample(speaker: speaker, channel: 0, count: 2, offset: $0, blockFrames: 240)) > 0.02
        }
        #expect(first == firstPulseFrame + delay)
    }
}

@Test func mirroredAggregateIsRejected() {
    #expect(throws: AudioFailure.self) {
        try RenderBlock(rate: 48_000, tapBuffers: [float(2)], totalInputBuffers: 1,
                        speakerChannels: [2, 2], outputBuffers: [float(2)], settings: [.init(), .init()])
    }
}

@Test func threeIndependentOutputsReceiveDistinctMixes() throws {
    // Simulate a duplex aggregate with a hardware-input buffer ahead of the tap
    // and two planar mono buffers backing the second stereo output.
    let render = try RenderBlock(rate: 48_000, tapBuffers: [float(2)], totalInputBuffers: 2,
                                 speakerChannels: [2, 2, 1], outputBuffers: [2, 1, 1, 1].map(float),
                                 settings: [.init(channel: .left), .init(channel: .right), .init()])
    let input = AudioBufferList.allocate(maximumBuffers: 2)
    let output = AudioBufferList.allocate(maximumBuffers: 4)
    defer {
        free(input.unsafeMutablePointer)
        free(output.unsafeMutablePointer)
    }
    let hardware: [Float] = [-1, -1, -1, -1]
    let stereo: [Float] = [0.8, 0.2, 0.6, -0.4]
    let destinations = [2, 1, 1, 1].map { UnsafeMutablePointer<Float>.allocate(capacity: 2 * $0) }
    defer { destinations.forEach { $0.deallocate() } }
    for (index, channels) in [2, 1, 1, 1].enumerated() {
        destinations[index].initialize(repeating: -1, count: 2 * channels)
        output[index] = AudioBuffer(mNumberChannels: UInt32(channels), mDataByteSize: UInt32(8 * channels),
                                    mData: destinations[index])
    }
    hardware.withUnsafeBytes { hardwareBuffer in
        stereo.withUnsafeBytes { stereoBuffer in
            input[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: 16, mData: UnsafeMutableRawPointer(mutating: hardwareBuffer.baseAddress!))
            input[1] = AudioBuffer(mNumberChannels: 2, mDataByteSize: 16, mData: UnsafeMutableRawPointer(mutating: stereoBuffer.baseAddress!))
            render.render(input: UnsafePointer(input.unsafeMutablePointer), output: output.unsafeMutablePointer)
        }
    }
    #expect(Array(UnsafeBufferPointer(start: destinations[0], count: 4)) == [0.8, 0.8, 0.6, 0.6])
    #expect(Array(UnsafeBufferPointer(start: destinations[1], count: 2)) == [0.2, -0.4])
    #expect(Array(UnsafeBufferPointer(start: destinations[2], count: 2)) == [0.2, -0.4])
    #expect(destinations[3][0] == 0.5)
    #expect(abs(destinations[3][1] - 0.1) < 0.0001)
    let peaks = render.outputProbes.map { Float(bitPattern: $0.level.load(ordering: .relaxed)) }
    #expect(peaks == [0.8, 0.4, 0.5])
    let counts = render.outputProbes.map { $0.cycles.load(ordering: .relaxed) }
    #expect(counts == [1, 1, 1])

    // An unexpected Core Audio layout fails silent instead of swapping channels.
    output[2].mNumberChannels = 2
    render.render(input: UnsafePointer(input.unsafeMutablePointer), output: output.unsafeMutablePointer)
    let didFault = render.fault.load(ordering: .relaxed)
    #expect(didFault != 0)
    #expect(Array(UnsafeBufferPointer(start: destinations[0], count: 4)) == [0, 0, 0, 0])
}

private func float(_ channels: Int) -> PCMBuffer {
    PCMBuffer(channels: channels, pcm: .float32)
}

@Test func integerPCMClampsFullScaleAndPreservesSign() throws {
    for (bytes, bits, high) in [(2, 16, false), (3, 24, false), (4, 24, false), (4, 24, true), (4, 32, false)] {
        let pcm = try #require(PCM(pcmFormat(bytes: bytes, bits: bits, channels: 1, high: high)))
        #expect(pcm.bytes == bytes)
        let data = UnsafeMutableRawPointer.allocate(byteCount: 3 * bytes, alignment: 8)
        defer { data.deallocate() }
        pcm.write(-1, to: data, at: 0)
        pcm.write(0.25, to: data, at: 1)
        pcm.write(1, to: data, at: 2)
        #expect(pcm.read(data, at: 0) == -1)
        #expect(pcm.read(data, at: 1) == 0.25)
        #expect(pcm.read(data, at: 2) > 0.999)
        if bytes == 2 { #expect(data.load(fromByteOffset: 4, as: Int16.self) == Int16.max) }
        if high { #expect(data.load(as: Int32.self) == Int32.min) }
    }
}

@Test func commonSampleRatesCoverTheSameTenMillisecondCycle() {
    for (from, to) in [(480, 441), (441, 480)] {
        let positions = (0..<from).map { CyclePosition($0, from: from, to: to) }
        #expect(positions.allSatisfy { $0.lower >= -1 && $0.upper < to })
        #expect(positions.last?.lower == to - 1)
        #expect(positions.last?.fraction == 0)
    }
}

@Test func mismatchedTapAndSpeakerFramesAreResampledAndKeepTheirChannels() throws {
    let int16 = try #require(PCM(pcmFormat(bytes: 2, bits: 16, channels: 2)))
    let render = try RenderBlock(
        rate: 48_000, tapBuffers: [PCMBuffer(channels: 2, pcm: int16)], totalInputBuffers: 1,
        speakerChannels: [1, 2], outputBuffers: [float(1), PCMBuffer(channels: 2, pcm: int16)],
        settings: [.init(channel: .left), .init(channel: .right)]
    )
    let input = AudioBufferList.allocate(maximumBuffers: 1)
    let output = AudioBufferList.allocate(maximumBuffers: 2)
    defer {
        free(input.unsafeMutablePointer)
        free(output.unsafeMutablePointer)
    }
    var stereo: [Int16] = [8_192, -8_192, 16_384, -16_384]
    var primary = [Float](repeating: 0, count: 4)
    var secondary = [Int16](repeating: 0, count: 6)
    stereo.withUnsafeMutableBytes { source in
        primary.withUnsafeMutableBytes { first in
            secondary.withUnsafeMutableBytes { second in
                input[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: 8, mData: source.baseAddress)
                output[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 16, mData: first.baseAddress)
                output[1] = AudioBuffer(mNumberChannels: 2, mDataByteSize: 12, mData: second.baseAddress)
                render.render(input: UnsafePointer(input.unsafeMutablePointer), output: output.unsafeMutablePointer)
            }
        }
    }
    #expect(primary == [0.125, 0.25, 0.375, 0.5])
    #expect(secondary == [-5461, -5461, -10923, -10923, -16384, -16384])

    // On the next callback the first interpolated sample uses the previous
    // block's last sample, rather than adding a discontinuity at the boundary.
    stereo = [24_576, -24_576, 30_720, -30_720]
    stereo.withUnsafeMutableBytes { source in
        primary.withUnsafeMutableBytes { first in
            input[0].mData = source.baseAddress
            output[0].mData = first.baseAddress
            output[1].mData = nil
            render.render(input: UnsafePointer(input.unsafeMutablePointer), output: output.unsafeMutablePointer)
        }
    }
    #expect(primary == [0.625, 0.75, 0.84375, 0.9375])
    let fault = render.fault.load(ordering: .relaxed)
    #expect(fault == 0)
    let counts = render.outputProbes.map { $0.cycles.load(ordering: .relaxed) }
    #expect(counts == [2, 1])
}

private func pcmFormat(bytes: Int, bits: Int, channels: Int, high: Bool = false) -> AudioStreamBasicDescription {
    AudioStreamBasicDescription(
        mSampleRate: 44_100, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsSignedInteger | (high ? kAudioFormatFlagIsAlignedHigh : 0),
        mBytesPerPacket: UInt32(bytes * channels), mFramesPerPacket: 1,
        mBytesPerFrame: UInt32(bytes * channels), mChannelsPerFrame: UInt32(channels),
        mBitsPerChannel: UInt32(bits), mReserved: 0
    )
}

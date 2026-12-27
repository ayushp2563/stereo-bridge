import CoreAudio
import Testing
@testable import StereoBridgeCore

@Test func bothPreservesStereoAndAveragesToMono() {
    let route = Route(SpeakerSettings().packed, sampleRate: 48_000)
    let frame = StereoFrame(left: 0.75, right: -0.25)
    #expect(route.sample(frame, channel: 0, count: 2) == 0.75)
    #expect(route.sample(frame, channel: 1, count: 2) == -0.25)
    #expect(route.sample(frame, channel: 0, count: 1) == 0.25)
}

@Test func assignedChannelPlaysOnBothSidesOfBluetoothEndpoint() {
    let frame = StereoFrame(left: 0.75, right: -0.25)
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

@Test func mirroredAggregateIsRejected() {
    #expect(throws: AudioFailure.self) {
        try RenderBlock(rate: 48_000, tapBuffers: [2], totalInputBuffers: 1,
                        speakerChannels: [2, 2], outputBuffers: [2], settings: [.init(), .init()])
    }
}

@Test func threeIndependentOutputsReceiveDistinctMixes() throws {
    // Simulate a duplex aggregate with a hardware-input buffer ahead of the tap
    // and two planar mono buffers backing the second stereo output.
    let render = try RenderBlock(rate: 48_000, tapBuffers: [2], totalInputBuffers: 2,
                                 speakerChannels: [2, 2, 1], outputBuffers: [2, 1, 1, 1],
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

    // An unexpected Core Audio layout fails silent instead of swapping channels.
    output[2].mNumberChannels = 2
    render.render(input: UnsafePointer(input.unsafeMutablePointer), output: output.unsafeMutablePointer)
    let didFault = render.fault.load(ordering: .relaxed)
    #expect(didFault != 0)
    #expect(Array(UnsafeBufferPointer(start: destinations[0], count: 4)) == [0, 0, 0, 0])
}

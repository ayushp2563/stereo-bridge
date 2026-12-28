import Foundation
import Testing
@testable import StereoBridgeCore

@Test @MainActor func refusesToStartWithoutAnyOutputs() {
    let bridge = AudioBridge()
    #expect(throws: AudioFailure.self) { try bridge.start(source: .testTone, outputs: []) }
    #expect(bridge.status() == nil)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["STEREO_BRIDGE_TEST_OUTPUT"] != nil))
@MainActor func playsToneAndCanRestart() async throws {
    // Opt in on a real Mac or with a virtual loopback device such as BlackHole.
    // This test plays the calibration tone to the named output.
    let name = try #require(ProcessInfo.processInfo.environment["STEREO_BRIDGE_TEST_OUTPUT"])
    let output = try #require(AudioBridge.outputs().first { $0.name == name })
    if let expectedRate = ProcessInfo.processInfo.environment["STEREO_BRIDGE_TEST_RATE"].flatMap(Int.init) {
        #expect(output.sampleRate == expectedRate)
    }
    let bridge = AudioBridge()
    defer { bridge.stop() }

    #expect(throws: AudioFailure.self) {
        try bridge.start(source: .testTone, outputs: [(output, .init()), (output, .init())])
    }
    let runs: [BridgeSource] = [.testTone, .syncPulse, .testTone]
    for source in runs {
        try bridge.start(source: source, outputs: [(output, .init(channel: .center, volume: 0.1))])
        try await Task.sleep(for: .milliseconds(260))
        let status = try #require(bridge.status())
        #expect(status.issue == nil)
        #expect(status.inputLevel > 0.02)
        let speaker = try #require(status.outputs[output.id])
        #expect(speaker.buffers == .available)
        #expect(speaker.level > 0.002)
        #expect(speaker.level < 0.03)
        bridge.stop()
        #expect(bridge.status() == nil)
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["STEREO_BRIDGE_TEST_OUTPUT"] != nil))
@MainActor func startsTheSpeakersThatAreStillConnected() throws {
    let name = try #require(ProcessInfo.processInfo.environment["STEREO_BRIDGE_TEST_OUTPUT"])
    let output = try #require(AudioBridge.outputs().first { $0.name == name })
    let missing = AudioOutput(id: "missing-speaker", name: "Missing Speaker", isBluetooth: true,
                              channelCount: 2, sampleRate: 48_000, reportedLatencyMilliseconds: 0)
    let bridge = AudioBridge()
    defer { bridge.stop() }
    let started = try bridge.start(source: .testTone, outputs: [(output, .init(volume: 0.1)), (missing, .init())])
    #expect(started.outputs.map(\.id) == [output.id])
    #expect(started.skipped == ["Missing Speaker"])
    #expect(bridge.status()?.issue == nil)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["STEREO_BRIDGE_TEST_VIDEO"] != nil))
@MainActor func videoClockBecomesTheOutputAndReportsItsDelay() throws {
    try #require(VideoClock.isAvailable())
    let previous = VideoClock.currentOutputUID()
    let saved = try VideoClock.activate(latencyMilliseconds: 120)
    defer { VideoClock.restore(saved ?? previous.map(SavedAudioOutput.init(uid:))) }
    #expect(VideoClock.currentOutputUID() == VideoClock.deviceUID)
    #expect(VideoClock.writtenLatencyMilliseconds() == 120)
    #expect(!((try AudioBridge.outputs()).contains { $0.id == VideoClock.deviceUID }))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["STEREO_BRIDGE_TEST_PAIR"] != nil))
@MainActor func playsTwoOutputsTogether() async throws {
    let names = try #require(ProcessInfo.processInfo.environment["STEREO_BRIDGE_TEST_PAIR"])
        .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    let outputs = try AudioBridge.outputs().filter { names.contains($0.name) }
    #expect(outputs.count == names.count)
    let bridge = AudioBridge()
    defer { bridge.stop() }
    let started = try bridge.start(source: .testTone, outputs: outputs.map { ($0, .init(volume: 0.05)) })
    #expect(started.skipped.isEmpty)
    #expect(started.outputs.count == outputs.count)
    try await Task.sleep(for: .milliseconds(400))
    let status = try #require(bridge.status())
    #expect(status.issue == nil)
    #expect(status.outputs.values.allSatisfy { $0.buffers == .available })
}

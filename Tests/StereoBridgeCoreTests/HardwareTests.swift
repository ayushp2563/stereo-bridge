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

import Foundation
import Testing
@testable import StereoBridgeCore

@Test func largestSpeakerSubsetsComeFirst() {
    let subsets = OutputSubsets.largestFirst(["a", "b", "c"])
    #expect(subsets.first == ["a", "b", "c"])
    #expect(subsets.dropFirst().prefix(3).map { $0 } == [["a", "b"], ["a", "c"], ["b", "c"]])
    #expect(subsets.suffix(3).map { $0 } == [["a"], ["b"], ["c"]])
}

@Test func videoLatencyFileStoresMilliseconds() throws {
    let original = VideoClock.latencyFile
    defer { try? VideoClock.setLatency(milliseconds: 0) }
    try VideoClock.setLatency(milliseconds: 240)
    #expect(VideoClock.writtenLatencyMilliseconds() == 240)
    try VideoClock.setLatency(milliseconds: 9_000)
    #expect(VideoClock.writtenLatencyMilliseconds() == VideoClock.maximumLatencyMilliseconds)
    #expect(FileManager.default.fileExists(atPath: original.path))
}

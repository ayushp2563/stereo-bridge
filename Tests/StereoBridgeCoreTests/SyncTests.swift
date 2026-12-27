import Foundation
import Testing
@testable import StereoBridgeCore

private struct Room {
    var latencies: [[Double]]
    var gains: [Float]
    var noise: Float = 0.002
    var reflection: (milliseconds: Double, gain: Float) = (0, 0)

    func timings(rate: Double = 48_000) -> [SpeakerTiming] {
        let chirp = SyncChirp.waveform(sampleRate: rate)
        let speakers = latencies.count
        let emissions = (0..<speakers * SyncProbe.repeats).map { (0.5 + Double($0) * SyncProbe.spacing) * rate }
        var recording = [Float](repeating: 0, count: Int(rate * (2 + Double(emissions.count) * SyncProbe.spacing)))
        var state: UInt64 = 42
        for index in recording.indices {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            recording[index] = Float(Double(state >> 40) / Double(1 << 24) * 2 - 1) * noise
        }
        for (index, start) in emissions.enumerated() {
            let speaker = index % speakers
            for (delay, gain) in [(0.0, Float(1)), (reflection.milliseconds, reflection.gain)] {
                let first = Int(start + (latencies[speaker][index / speakers] + delay) * rate / 1_000)
                for (offset, value) in chirp.enumerated() { recording[first + offset] += value * gains[speaker] * gain }
            }
        }
        return SyncAnalysis.timings(recording: recording, sampleRate: rate, emissions: emissions, speakerCount: speakers)
    }
}

@Test func syncMeasuresEachSpeakerAndDelaysTheEarlierOnes() throws {
    let timings = Room(latencies: [[182, 183, 182], [241, 240, 241], [133, 133, 133]], gains: [0.1, 0.03, -0.08]).timings()
    #expect(timings.map(\.quality) == [.steady, .steady, .steady])
    let report = SyncReport(timings: Dictionary(uniqueKeysWithValues: zip(["a", "b", "c"], timings)), microphone: "Mic")
    let delays = try #require(report.delays)
    #expect(delays["b"] == 0)
    #expect(abs(try #require(delays["a"]) - 59) <= 1)
    #expect(abs(try #require(delays["c"]) - 108) <= 1)
}

@Test func syncUsesDirectSoundWhenAReflectionIsLouder() {
    let timings = Room(latencies: [[150, 150, 150]], gains: [0.05], reflection: (5, 1.4)).timings(rate: 44_100)
    #expect(abs(timings[0].latencyMilliseconds - 150) < 0.5)
}

@Test func syncIgnoresOneOutlierButReportsAnUnstableSpeaker() {
    let timings = Room(latencies: [[180, 320, 181], [100, 140, 190]], gains: [0.1, 0.1]).timings()
    #expect(timings[0].quality == .steady)
    #expect(abs(timings[0].latencyMilliseconds - 180.5) < 1)
    #expect(timings[1].quality == .unsteady)
}

@Test func syncRefusesToGuessWhenASpeakerIsNotHeard() {
    let timings = Room(latencies: [[180, 180, 180], [100, 100, 100]], gains: [0.1, 0], noise: 0.01).timings()
    #expect(timings.map(\.quality) == [.steady, .notHeard])
    #expect(SyncReport(timings: ["a": timings[0], "b": timings[1]], microphone: "Mic").delays == nil)
}

@Test func probePlaysOneSpeakerAtATimeAcrossBlocks() throws {
    let rate = 8_000.0
    let probe = SyncProbe(sampleRate: rate, speakerCount: 2)
    probe.begin()
    var heard: [[Int]] = [[], []]
    var frame = 0
    while probe.isRunning {
        probe.beginBlock(frames: 256, hostTime: 1_000)
        for offset in 0..<256 {
            for speaker in 0..<2 where probe.sample(speaker: speaker, position: CyclePosition(offset, from: 256, to: 256)) != 0 {
                heard[speaker].append(frame + offset)
            }
        }
        frame += 256
        probe.endBlock(frames: 256)
    }
    #expect(Set(heard[0]).isDisjoint(with: heard[1]))
    #expect(abs(try #require(heard[0].first) - 4_000) <= 2)
    #expect(abs(try #require(heard[1].first) - 10_400) <= 2)
    #expect(try #require(probe.finishedEmissions()).count == 6)
}

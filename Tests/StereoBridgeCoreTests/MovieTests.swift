import Foundation
import Testing
@testable import StereoBridgeCore

private let rate = 48_000.0

private struct Noise {
    var state: UInt64
    mutating func next() -> Float {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Float(Double(state >> 40) / Double(1 << 24) * 2 - 1)
    }
}

// Band-limited "voice" so it sits where dialogue does, not in the bass band.
private func voice(_ index: Int) -> Float {
    let time = Double(index) / rate
    return Float(0.12 * (sin(2 * .pi * 430 * time) + sin(2 * .pi * 1_170 * time) + 0.6 * sin(2 * .pi * 3_100 * time)))
}

private func run(strength: Double, channels: [SpeakerChannel], seconds: Double = 1,
                 _ source: (Int) -> StereoFrame) -> [[(Float, Float)]] {
    let mixer = SignalMixer(sampleRate: rate, settings: channels.map { SpeakerSettings(channel: $0) },
                            movieStrength: strength, maximumBlockFrames: 480)
    var result = Array(repeating: [(Float, Float)](), count: channels.count)
    for block in 0..<Int(seconds * rate / 480) {
        mixer.beginBlock()
        for offset in 0..<480 { mixer.write(source(block * 480 + offset), at: offset) }
        for speaker in channels.indices {
            for offset in 0..<480 {
                result[speaker].append((
                    mixer.sample(speaker: speaker, channel: 0, count: 2, offset: offset, blockFrames: 480),
                    mixer.sample(speaker: speaker, channel: 1, count: 2, offset: offset, blockFrames: 480)
                ))
            }
        }
        mixer.endBlock(frames: 480)
    }
    return result.map { Array($0.dropFirst($0.count / 2)) }
}

private func decibels(_ samples: some Collection<Float>) -> Double {
    10 * log10(samples.reduce(0.0) { $0 + Double($1 * $1) } / Double(samples.count) + 1e-20)
}

@Test func dialogueMovesFromTheStereoPairToTheCenterSpeaker() {
    let source = (0..<48_000).map(voice)
    let level = decibels(source.dropFirst(24_000))
    let output = run(strength: 0.7, channels: [.both, .center]) { StereoFrame(left: source[$0], right: source[$0]) }
    #expect(abs(decibels(output[1].map(\.0)) - level) < 0.5)
    #expect(decibels(output[0].map(\.0)) < level - 12)
    #expect(decibels(output[0].map(\.1)) < level - 12)
}

@Test func sidePannedSoundStaysOutOfCenter() {
    let output = run(strength: 0.7, channels: [.both, .center]) { StereoFrame(left: voice($0)) }
    let left = decibels(output[0].map(\.0))
    #expect(decibels(output[1].map(\.0)) < left - 25)
    // Plain Center would carry it only 6 dB down.
    let plain = run(strength: 0, channels: [.both, .center]) { StereoFrame(left: voice($0)) }
    #expect(decibels(plain[1].map(\.0)) > decibels(plain[0].map(\.0)) - 6.5)
}

@Test func centerKeepsBassAndRejectsUncorrelatedSound() {
    let bass = run(strength: 1, channels: [.center]) {
        let value = Float(0.3 * sin(2 * .pi * 60 * Double($0) / rate))
        return StereoFrame(left: value, right: value)
    }
    #expect(decibels(bass[0].map(\.0)) > decibels((0..<48_000).map { Float(0.3 * sin(2 * .pi * 60 * Double($0) / rate)) }) - 1.5)

    var left = Noise(state: 1), right = Noise(state: 99)
    let samples = (0..<48_000).map { _ in StereoFrame(left: left.next() * 0.2, right: right.next() * 0.2) }
    let wide = run(strength: 0.7, channels: [.both, .center]) { samples[$0] }
    #expect(decibels(wide[1].map(\.0)) < decibels(wide[0].map(\.0)) - 10)
}

@Test func dialogueStaysInTheStereoPairWithoutACenterSpeaker() {
    let source = (0..<48_000).map(voice)
    let output = run(strength: 0.7, channels: [.both]) { StereoFrame(left: source[$0], right: source[$0]) }
    #expect(abs(decibels(output[0].map(\.0)) - decibels(source.dropFirst(24_000))) < 0.5)
}

@Test func surroundCarriesAmbienceButNotDialogue() {
    let source = (0..<48_000).map(voice)
    let dialogue = run(strength: 0.7, channels: [.surround]) { StereoFrame(left: source[$0], right: source[$0]) }
    #expect(decibels(dialogue[0].map(\.0)) < decibels(source) - 40)

    var left = Noise(state: 5), right = Noise(state: 77)
    let samples = (0..<48_000).map { _ in StereoFrame(left: left.next() * 0.2, right: right.next() * 0.2) }
    let ambience = run(strength: 0.7, channels: [.surround]) { samples[$0] }[0]
    let level = decibels(ambience.map(\.0))
    #expect(level > decibels(samples.map(\.left)) - 12)
    #expect(level < decibels(samples.map(\.left)) + 3)
}

@Test func ambienceTailDecaysToExactSilence() {
    let output = run(strength: 1, channels: [.both, .center, .surround], seconds: 12) {
        $0 < 4_800 ? StereoFrame(left: voice($0), right: -voice($0)) : StereoFrame()
    }
    for speaker in output {
        #expect(speaker.suffix(4_800).allSatisfy { abs($0.0) < 1e-6 && abs($0.1) < 1e-6 })
    }
}

@Test func movieModeKeepsLoudMaterialWithinFullScale() {
    var left = Noise(state: 3), right = Noise(state: 8)
    let output = run(strength: 1, channels: [.both, .center, .surround]) { _ in
        StereoFrame(left: left.next(), right: right.next())
    }
    for speaker in output {
        #expect(speaker.allSatisfy { abs($0.0) <= 1 && abs($0.1) <= 1 })
    }
}

@Test func turningMovieModeOffRestoresExactStereo() {
    let mixer = SignalMixer(sampleRate: rate, settings: [.init()], movieStrength: 1, maximumBlockFrames: 480)
    mixer.setMovieStrength(0)
    var exact = true
    for block in 0..<100 {
        mixer.beginBlock()
        for offset in 0..<480 { mixer.write(StereoFrame(left: voice(offset), right: 0.1), at: offset) }
        for offset in 0..<480 {
            let left = mixer.sample(speaker: 0, channel: 0, count: 2, offset: offset, blockFrames: 480)
            if block >= 90, left != voice(offset) { exact = false }
        }
        mixer.endBlock(frames: 480)
    }
    #expect(exact)
}

@Test func toneControlsChangeOnlyTheirRange() {
    func level(_ settings: SpeakerSettings, frequency: Double) -> Double {
        let mixer = SignalMixer(sampleRate: rate, settings: [settings], maximumBlockFrames: 480)
        var samples: [Float] = []
        for block in 0..<100 {
            mixer.beginBlock()
            for offset in 0..<480 {
                let value = Float(0.1 * sin(2 * .pi * frequency * Double(block * 480 + offset) / rate))
                mixer.write(StereoFrame(left: value, right: value), at: offset)
            }
            for offset in 0..<480 {
                samples.append(mixer.sample(speaker: 0, channel: 0, count: 2, offset: offset, blockFrames: 480))
            }
            mixer.endBlock(frames: 480)
        }
        return decibels(samples.suffix(24_000))
    }
    let flat = level(.init(), frequency: 60)
    #expect(level(.init(bassDecibels: 6), frequency: 60) - flat > 4.5)
    #expect(abs(level(.init(bassDecibels: 6), frequency: 5_000) - flat) < 0.5)
    #expect(level(.init(trebleDecibels: -6), frequency: 12_000) - flat < -3.5)
    #expect(abs(level(.init(trebleDecibels: -6), frequency: 100) - flat) < 0.5)
}

@Test func settingsPackEveryControlIndependently() {
    let route = Route(SpeakerSettings(channel: .surround, volume: 0.5, delayMilliseconds: 500,
                                      bassDecibels: -12, trebleDecibels: 12).packed, sampleRate: 1_000)
    #expect(route.mode == 4)
    #expect(route.gain == 0.5)
    #expect(route.delay == 500)
    #expect(abs(route.bass - 0.2512) < 0.001)
    #expect(abs(route.treble - 3.981) < 0.001)
}

@Test func settingsSavedByEarlierVersionsStillLoad() throws {
    let saved = Data(#"{"UID":{"channel":"center","volume":0.4,"delayMilliseconds":120}}"#.utf8)
    let decoded = try JSONDecoder().decode([String: SpeakerSettings].self, from: saved)
    #expect(decoded["UID"] == SpeakerSettings(channel: .center, volume: 0.4, delayMilliseconds: 120))
}

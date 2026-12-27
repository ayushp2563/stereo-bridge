import Foundation

struct MixFrame: Equatable {
    var left: Float = 0
    var right: Float = 0
    var center: Float = 0
    var surroundLeft: Float = 0
    var surroundRight: Float = 0

    init() {}

    init(_ stereo: StereoFrame) {
        left = stereo.left
        right = stereo.right
        center = stereo.left * 0.5 + stereo.right * 0.5
        surroundLeft = stereo.left * 0.5 - stereo.right * 0.5
        surroundRight = -surroundLeft
    }

    func interpolated(to next: MixFrame, fraction: Float) -> MixFrame {
        let remaining = 1 - fraction
        var result = MixFrame()
        result.left = left * remaining + next.left * fraction
        result.right = right * remaining + next.right * fraction
        result.center = center * remaining + next.center * fraction
        result.surroundLeft = surroundLeft * remaining + next.surroundLeft * fraction
        result.surroundRight = surroundRight * remaining + next.surroundRight * fraction
        return result
    }
}

// Derives center and ambience feeds from stereo in the time domain, so it adds
// no latency to the direct sound. All storage is allocated up front; only the
// render callback calls `process`.
final class MovieUpmix {
    /// Share of the extracted center removed from the front channels when another
    /// speaker carries it. The remainder keeps voices from collapsing into one box.
    static let frontCenterRemoval: Float = 0.8

    private struct Band {
        var leftPower: Float = 0
        var rightPower: Float = 0
        var cross: Float = 0

        // The correlated, equally loud part of L and R is what a mix places in
        // the center. Side-panned or out-of-phase content gets a gain near zero.
        mutating func centerGain(left: Float, right: Float, smoothing: Float) -> Float {
            leftPower += (left * left - leftPower) * smoothing
            rightPower += (right * right - rightPower) * smoothing
            cross += (left * right - cross) * smoothing
            let total = leftPower + rightPower
            let midPower = (total + 2 * cross) * 0.25
            guard cross > 0, midPower > 1e-10 else { return 0 }
            let balance = 2 * min(leftPower, rightPower) / total
            return min(1, cross / midPower) * balance
        }
    }

    private let lowCoefficient: Float
    private let highCoefficient: Float
    private let powerSmoothing: Float
    private let controlSmoothing: Float
    private var lowStage: (left: Float, right: Float) = (0, 0)
    private var lowLeft: Float = 0
    private var lowRight: Float = 0
    private var highLeft: Float = 0
    private var highRight: Float = 0
    private var mid = Band()
    private var high = Band()
    private var amount: Float
    private var centerPresence: Float
    private var surroundPresence: Float
    private var ambience: AmbienceNetwork

    init(sampleRate: Double, strength: Float, hasCenter: Bool, hasSurround: Bool) {
        lowCoefficient = onePoleCoefficient(140, sampleRate)
        highCoefficient = onePoleCoefficient(2_500, sampleRate)
        powerSmoothing = Float(1 - exp(-1 / (sampleRate * 0.02)))
        controlSmoothing = Float(1 - exp(-1 / (sampleRate * 0.03)))
        amount = strength
        centerPresence = hasCenter ? 1 : 0
        surroundPresence = hasSurround ? 1 : 0
        ambience = AmbienceNetwork(sampleRate: sampleRate)
    }

    func process(_ input: StereoFrame, strength: Float, hasCenter: Bool, hasSurround: Bool) -> MixFrame {
        let plain = MixFrame(input)
        amount = approach(amount, strength, controlSmoothing)
        centerPresence = approach(centerPresence, hasCenter ? 1 : 0, controlSmoothing)
        surroundPresence = approach(surroundPresence, hasSurround ? 1 : 0, controlSmoothing)
        guard amount > 0 else { return plain }

        lowStage.left = settled(lowStage.left + (input.left - lowStage.left) * lowCoefficient)
        lowStage.right = settled(lowStage.right + (input.right - lowStage.right) * lowCoefficient)
        lowLeft = settled(lowLeft + (lowStage.left - lowLeft) * lowCoefficient)
        lowRight = settled(lowRight + (lowStage.right - lowRight) * lowCoefficient)
        let aboveLeft = input.left - lowLeft
        let aboveRight = input.right - lowRight
        highLeft = settled(highLeft + (aboveLeft - highLeft) * highCoefficient)
        highRight = settled(highRight + (aboveRight - highRight) * highCoefficient)
        let trebleLeft = aboveLeft - highLeft
        let trebleRight = aboveRight - highRight

        let midGain = mid.centerGain(left: highLeft, right: highRight, smoothing: powerSmoothing)
        let trebleGain = high.centerGain(left: trebleLeft, right: trebleRight, smoothing: powerSmoothing)
        let voice = 0.5 * (midGain * (highLeft + highRight) + trebleGain * (trebleLeft + trebleRight))
        let side = 0.5 * (aboveLeft - aboveRight)
        let residualMid = 0.5 * (aboveLeft + aboveRight) - voice
        let tail = ambience.process(side + 0.35 * residualMid)

        // Separation reaches full effect by the middle of the control. The
        // upper half mostly adds width and ambience.
        let separation = min(1, amount * 2)
        let removed = Self.frontCenterRemoval * separation * centerPresence * voice
        let width = 0.7 * amount * side
        let front = amount * (1 - 0.65 * surroundPresence)

        var result = MixFrame()
        result.left = input.left - removed + width + front * 0.55 * tail.left
        result.right = input.right - removed - width + front * 0.55 * tail.right
        // Low bass has little direction. Keep it in Center, where it's usually
        // the largest speaker, instead of steering it with the voice detector.
        let center = 0.5 * (lowLeft + lowRight) + voice
        result.center = plain.center + (center - plain.center) * separation
        result.surroundLeft = plain.surroundLeft + (tail.delayedInput + 0.8 * tail.left - plain.surroundLeft) * separation
        result.surroundRight = plain.surroundRight + (0.8 * tail.right - tail.delayedInput - plain.surroundRight) * separation
        return result
    }
}

// A small four-line feedback delay network. Its two outputs are decorrelated,
// which makes the ambience feel wider than the speaker positions.
private struct AmbienceNetwork {
    struct Output {
        let left: Float
        let right: Float
        let delayedInput: Float
    }

    private var preDelay: DelayLine
    private var lineA: DelayLine
    private var lineB: DelayLine
    private var lineC: DelayLine
    private var lineD: DelayLine
    private var damping: SIMD4<Float> = .zero
    private let dampingCoefficient: Float
    private let feedback: SIMD4<Float>

    init(sampleRate: Double) {
        let seconds = [0.0231, 0.0293, 0.0377, 0.0439]
        preDelay = DelayLine(seconds: 0.014, sampleRate: sampleRate)
        lineA = DelayLine(seconds: seconds[0], sampleRate: sampleRate)
        lineB = DelayLine(seconds: seconds[1], sampleRate: sampleRate)
        lineC = DelayLine(seconds: seconds[2], sampleRate: sampleRate)
        lineD = DelayLine(seconds: seconds[3], sampleRate: sampleRate)
        dampingCoefficient = onePoleCoefficient(5_500, sampleRate)
        let decay = seconds.map { Float(pow(10, -3 * $0 / 0.55)) }
        feedback = SIMD4(decay[0], decay[1], decay[2], decay[3])
    }

    mutating func process(_ input: Float) -> Output {
        let delayed = preDelay.exchange(input)
        let taps = SIMD4(lineA.output, lineB.output, lineC.output, lineD.output)
        damping += (taps - damping) * dampingCoefficient
        let lines = damping * feedback
        // An orthogonal (Hadamard) mix keeps the loop stable for any input.
        let sumAB = lines[0] + lines[1], differenceAB = lines[0] - lines[1]
        let sumCD = lines[2] + lines[3], differenceCD = lines[2] - lines[3]
        let source = 0.5 * delayed
        lineA.push(settled(source + 0.5 * (sumAB + sumCD)))
        lineB.push(settled(source + 0.5 * (differenceAB + differenceCD)))
        lineC.push(settled(0.5 * (sumAB - sumCD) - source))
        lineD.push(settled(source + 0.5 * (differenceAB - differenceCD)))
        return Output(left: taps[0] + taps[2], right: taps[1] - taps[3], delayedInput: delayed)
    }
}

private final class DelayLine {
    private let samples: UnsafeMutablePointer<Float>
    private let count: Int
    private var index = 0

    init(seconds: Double, sampleRate: Double) {
        count = max(1, Int((seconds * sampleRate).rounded()))
        samples = .allocate(capacity: count)
        samples.initialize(repeating: 0, count: count)
    }

    deinit { samples.deallocate() }

    var output: Float { samples[index] }

    func push(_ value: Float) {
        samples[index] = value
        index += 1
        if index == count { index = 0 }
    }

    func exchange(_ value: Float) -> Float {
        let result = output
        push(value)
        return result
    }
}

// Per-output-channel bass and treble shelves. At 0 dB the input passes through
// unchanged, including its exact bits.
struct ToneFilter {
    private var low: Float = 0
    private var belowTreble: Float = 0
    private var bassGain: Float = 1
    private var trebleGain: Float = 1

    struct Coefficients {
        let bass: Float
        let treble: Float
        let smoothing: Float

        init(sampleRate: Double) {
            bass = onePoleCoefficient(180, sampleRate)
            treble = onePoleCoefficient(3_500, sampleRate)
            smoothing = Float(1 - exp(-1 / (sampleRate * 0.02)))
        }
    }

    mutating func process(_ input: Float, bass: Float, treble: Float, coefficients: Coefficients) -> Float {
        low = settled(low + (input - low) * coefficients.bass)
        belowTreble = settled(belowTreble + (input - belowTreble) * coefficients.treble)
        bassGain = approach(bassGain, bass, coefficients.smoothing)
        trebleGain = approach(trebleGain, treble, coefficients.smoothing)
        if bassGain == 1, trebleGain == 1 { return input }
        return input + (bassGain - 1) * low + (trebleGain - 1) * (input - belowTreble)
    }
}

/// Leaves normal levels untouched and rounds off peaks that added processing
/// pushed past full scale, instead of clipping them hard.
func softLimited(_ value: Float) -> Float {
    let knee: Float = 0.8
    let magnitude = abs(value)
    guard magnitude > knee else { return value }
    let limited = knee + (1 - knee) * tanh((magnitude - knee) / (1 - knee))
    return value < 0 ? -limited : limited
}

private func onePoleCoefficient(_ frequency: Double, _ sampleRate: Double) -> Float {
    Float(1 - exp(-2 * .pi * min(frequency, sampleRate * 0.45) / sampleRate))
}

private func approach(_ value: Float, _ target: Float, _ coefficient: Float) -> Float {
    let next = value + (target - value) * coefficient
    return abs(next - target) < 0.0005 ? target : next
}

// Denormal arithmetic can stall the render thread once a filter tail decays.
private func settled(_ value: Float) -> Float {
    abs(value) < 1e-15 ? 0 : value
}

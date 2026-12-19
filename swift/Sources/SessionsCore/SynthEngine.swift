import Foundation

/// The built-in sounds, ported from renderer/synth.js. Each recipe returns mono
/// PCM samples instead of scheduling WebAudio nodes. The oscillators, envelopes
/// (linear attack, hold, exponential decay to a floor), exponential pitch glides
/// and RBJ biquad filters follow the WebAudio model the JS relies on.
///
/// Pure: no AVFoundation here. Playback lives in ClaudeSessions/AudioPlayer.swift.
public enum SynthEngine {
    public static let defaultSampleRate: Double = 44100
    /// The level the JS engine plays at when no volume is given.
    public static let defaultVolume: Double = 0.8

    /// Built-in sound ids in catalog order (Sounds.builtIn).
    public static let builtInIds: [String] = Sounds.builtIn.map { $0.id }

    /// Samples for a catalog id such as `synth:cloud`, or nil for anything that
    /// is not a built-in (custom files are decoded by the player, not here).
    public static func samples(forId id: String, sampleRate: Double = defaultSampleRate,
                               volume: Double = defaultVolume) -> [Float]? {
        switch id {
        case "synth:cloud": return cloud(sampleRate: sampleRate, volume: volume)
        case "synth:harp": return harp(sampleRate: sampleRate, volume: volume)
        case "synth:hoot": return hoot(sampleRate: sampleRate, volume: volume)
        case "synth:cello": return cello(sampleRate: sampleRate, volume: volume)
        case "synth:thrum": return thrum(sampleRate: sampleRate, volume: volume)
        case "synth:breeze": return breeze(sampleRate: sampleRate, volume: volume)
        case "synth:lullaby": return lullaby(sampleRate: sampleRate, volume: volume)
        default: return nil
        }
    }

    /// The JS recipe's return value, in seconds: how long the sound lasts as the
    /// JS player schedules it. Lullaby's is 0.08 s short of its real envelope
    /// (see `audibleSeconds`); the player caps repeats at 0.7 s as the JS does.
    public static func jsSeconds(forId id: String) -> Double? {
        switch id {
        case "synth:cloud": return 1.15
        case "synth:harp": return 0.94
        case "synth:hoot": return 0.75
        case "synth:cello": return 0.63
        case "synth:thrum": return 0.59
        case "synth:breeze": return 0.7
        case "synth:lullaby": return 0.72
        default: return nil
        }
    }

    /// How long the samples actually run, from the envelopes in the JS recipe.
    public static func audibleSeconds(forId id: String) -> Double? {
        switch id {
        case "synth:lullaby": return 0.22 + 0.08 + 0.5 // second note: dt + attack + decay
        default: return jsSeconds(forId: id)
        }
    }

    // MARK: recipes

    /// A soft pad: a low G3 and D4 that swell in and fade slowly.
    public static func cloud(sampleRate sr: Double = defaultSampleRate, volume: Double = defaultVolume) -> [Float] {
        var m = Mix(sampleRate: sr)
        m.tone(at: 0, freq: 196, env: Env(attack: 0.15, hold: 0.1, decay: 0.9, peak: 0.18))
        m.tone(at: 0, freq: 294, env: Env(attack: 0.15, hold: 0.1, decay: 0.9, peak: 0.12))
        return m.finish(volume: volume)
    }

    /// Three soft triangle strings, G3 B3 D4, through a lowpass so they stay round.
    public static func harp(sampleRate sr: Double = defaultSampleRate, volume: Double = defaultVolume) -> [Float] {
        var m = Mix(sampleRate: sr)
        for (f, dt) in [(196.0, 0.0), (247.0, 0.1), (294.0, 0.2)] {
            m.tone(at: dt, wave: .triangle, freq: f, env: Env(decay: 0.7, peak: 0.25),
                   filter: .lowpass(freq: 1400, sampleRate: sr))
        }
        return m.finish(volume: volume)
    }

    /// A two-note owl hoot: each note bends down a little and fades.
    public static func hoot(sampleRate sr: Double = defaultSampleRate, volume: Double = defaultVolume) -> [Float] {
        var m = Mix(sampleRate: sr)
        for (f, fEnd, dt) in [(392.0, 330.0, 0.0), (349.0, 294.0, 0.4)] {
            m.tone(at: dt, freq: f, freqEnd: fEnd, glide: 0.2,
                   env: Env(attack: 0.05, hold: 0.1, decay: 0.2, peak: 0.25))
        }
        return m.finish(volume: volume)
    }

    /// A cello-like bowed tone: a triangle at D3 with its octave, lowpassed.
    public static func cello(sampleRate sr: Double = defaultSampleRate, volume: Double = defaultVolume) -> [Float] {
        var m = Mix(sampleRate: sr)
        m.tone(at: 0, wave: .triangle, freq: 147, env: Env(attack: 0.08, hold: 0.15, decay: 0.4, peak: 0.28),
               filter: .lowpass(freq: 500, sampleRate: sr))
        m.tone(at: 0, wave: .triangle, freq: 220, env: Env(attack: 0.08, hold: 0.15, decay: 0.35, peak: 0.1),
               filter: .lowpass(freq: 500, sampleRate: sr))
        return m.finish(volume: volume)
    }

    /// A low thrum, 110 Hz with a quiet fifth above it, like a soft drum.
    public static func thrum(sampleRate sr: Double = defaultSampleRate, volume: Double = defaultVolume) -> [Float] {
        var m = Mix(sampleRate: sr)
        m.tone(at: 0, freq: 110, env: Env(attack: 0.04, hold: 0.1, decay: 0.45, peak: 0.3))
        m.tone(at: 0, freq: 165, env: Env(attack: 0.04, hold: 0.1, decay: 0.4, peak: 0.1))
        return m.finish(volume: volume)
    }

    /// A breath of wind: band-limited noise that swells and fades. The noise
    /// source is cut at 0.75 s, as in the JS.
    public static func breeze(sampleRate sr: Double = defaultSampleRate, volume: Double = defaultVolume) -> [Float] {
        var m = Mix(sampleRate: sr)
        let env = Env(attack: 0.25, hold: 0.05, decay: 0.4, peak: 0.2)
        // The JS source runs to 0.75 s, but the envelope is silent after 0.7 s,
        // so the buffer stops at the envelope's end.
        let total = Int((env.end * sr).rounded(.up))
        let noise = Noise.buffer(count: Int((0.9 * sr).rounded(.up)), seed: 0x5EED)
        var bp = Biquad.bandpass(freq: 600, q: 0.6, sampleRate: sr)
        m.ensure(total)
        for i in 0..<min(total, noise.count) {
            let t = Double(i) / sr
            m.out[i] += bp.process(noise[i]) * env.gain(t)
        }
        return m.finish(volume: volume)
    }

    /// A lullaby: a falling triangle pair, C4 then G3, softened by a lowpass.
    public static func lullaby(sampleRate sr: Double = defaultSampleRate, volume: Double = defaultVolume) -> [Float] {
        var m = Mix(sampleRate: sr)
        for (f, dt) in [(262.0, 0.0), (196.0, 0.22)] {
            m.tone(at: dt, wave: .triangle, freq: f, env: Env(attack: 0.08, decay: 0.5, peak: 0.25),
                   filter: .lowpass(freq: 900, sampleRate: sr))
        }
        return m.finish(volume: volume)
    }
}

// MARK: - building blocks

/// The gain envelope of one note, as the JS envelope() builds it: a linear ramp
/// from 0 to peak over `attack`, a hold at peak, then an exponential fall to
/// 0.0001 * peak over `decay`. Silent after the decay. Times are seconds from the
/// note's start.
struct Env {
    var attack: Double = 0.004
    var hold: Double = 0
    var decay: Double
    var peak: Double

    var end: Double { attack + hold + decay }

    func gain(_ t: Double) -> Double {
        if t < 0 { return 0 }
        if t < attack { return peak * t / attack }
        if t < attack + hold { return peak }
        let x = t - attack - hold
        if x < decay { return peak * pow(0.0001, x / decay) }
        return 0
    }

    init(attack: Double = 0.004, hold: Double = 0, decay: Double, peak: Double) {
        self.attack = attack
        self.hold = hold
        self.decay = decay
        self.peak = peak
    }
}

enum Wave {
    case sine, triangle

    /// The waveform at phase p in [0, 1), starting at 0 as WebAudio's oscillators do.
    func value(_ p: Double) -> Double {
        switch self {
        case .sine: return sin(2 * Double.pi * p)
        case .triangle:
            if p < 0.25 { return 4 * p }
            if p < 0.75 { return 2 - 4 * p }
            return 4 * p - 4
        }
    }
}

/// A two-pole RBJ biquad (the WebAudio BiquadFilterNode formulas), direct form I.
struct Biquad {
    private let b0, b1, b2, a1, a2: Double
    private var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0

    private init(b0: Double, b1: Double, b2: Double, a0: Double, a1: Double, a2: Double) {
        self.b0 = b0 / a0
        self.b1 = b1 / a0
        self.b2 = b2 / a0
        self.a1 = a1 / a0
        self.a2 = a2 / a0
    }

    static func lowpass(freq: Double, q: Double = 1, sampleRate sr: Double) -> Biquad {
        let w0 = 2 * Double.pi * freq / sr
        let cw = cos(w0)
        let alpha = sin(w0) / (2 * q)
        return Biquad(b0: (1 - cw) / 2, b1: 1 - cw, b2: (1 - cw) / 2,
                      a0: 1 + alpha, a1: -2 * cw, a2: 1 - alpha)
    }

    /// Constant 0 dB peak gain, as WebAudio's bandpass.
    static func bandpass(freq: Double, q: Double, sampleRate sr: Double) -> Biquad {
        let w0 = 2 * Double.pi * freq / sr
        let cw = cos(w0)
        let alpha = sin(w0) / (2 * q)
        return Biquad(b0: alpha, b1: 0, b2: -alpha,
                      a0: 1 + alpha, a1: -2 * cw, a2: 1 - alpha)
    }

    mutating func process(_ x: Double) -> Double {
        let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        x2 = x1
        x1 = x
        y2 = y1
        y1 = y
        return y
    }
}

/// Mono accumulator. Each note adds into `out` at its start sample.
struct Mix {
    let sampleRate: Double
    var out: [Double] = []

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
    }

    mutating func ensure(_ count: Int) {
        if out.count < count { out.append(contentsOf: repeatElement(0, count: count - out.count)) }
    }

    /// One oscillator note. A pitch glide runs exponentially from `freq` to
    /// `freqEnd` over `glide` seconds, then holds. An optional lowpass or bandpass
    /// filter (state starts at zero) sits between the oscillator and the envelope.
    mutating func tone(at t0: Double, wave: Wave = .sine, freq: Double, freqEnd: Double? = nil,
                       glide: Double = 0.1, env: Env, filter: Biquad? = nil) {
        let start = Int((t0 * sampleRate).rounded())
        let n = Int((env.end * sampleRate).rounded(.up)) + 1
        ensure(start + n)
        var phase = 0.0
        var fl = filter
        for i in 0..<n {
            let t = Double(i) / sampleRate
            var f = freq
            if let fe = freqEnd {
                f = t <= glide ? freq * pow(fe / freq, t / glide) : fe
            }
            var s = wave.value(phase)
            phase += f / sampleRate
            phase -= phase.rounded(.down)
            if fl != nil { s = fl!.process(s) }
            out[start + i] += s * env.gain(t)
        }
    }

    /// Converts to Float PCM at `volume` (clamped to 0...1; non-finite means the default).
    func finish(volume: Double) -> [Float] {
        let v = volume.isFinite ? min(1, max(0, volume)) : SynthEngine.defaultVolume
        return out.map { Float($0 * v) }
    }
}

/// A seeded noise source, so the breeze is the same on every render.
enum Noise {
    static func buffer(count: Int, seed: UInt64) -> [Double] {
        var state = seed
        var out = [Double](repeating: 0, count: count)
        for i in 0..<count {
            // SplitMix64 step, mapped to -1...1.
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            z ^= z >> 31
            out[i] = Double(z >> 11) / Double(1 << 53) * 2 - 1
        }
        return out
    }
}

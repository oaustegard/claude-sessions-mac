import XCTest
@testable import SessionsCore

final class SynthEngineTests: XCTestCase {
    private let sr = SynthEngine.defaultSampleRate

    func testEveryBuiltInIdRendersNonEmptyFiniteSamples() {
        for id in Sounds.builtIn.map({ $0.id }) {
            let s = SynthEngine.samples(forId: id, volume: 1)
            XCTAssertNotNil(s, id)
            XCTAssertFalse(s?.isEmpty ?? true, id)
            XCTAssertTrue(s?.allSatisfy { $0.isFinite } ?? false, "\(id) has non-finite samples")
        }
    }

    func testPeakIsAudibleAndDoesNotClip() {
        for id in Sounds.builtIn.map({ $0.id }) {
            guard let s = SynthEngine.samples(forId: id, volume: 1) else { return XCTFail(id) }
            let peak = s.map { abs($0) }.max() ?? 0
            XCTAssertGreaterThan(peak, 0, id)
            XCTAssertLessThanOrEqual(peak, 1, "\(id) clips")
        }
    }

    func testDurationMatchesRecipe() {
        for id in Sounds.builtIn.map({ $0.id }) {
            guard let s = SynthEngine.samples(forId: id, volume: 1),
                  let expected = SynthEngine.audibleSeconds(forId: id) else { return XCTFail(id) }
            let seconds = Double(s.count) / sr
            XCTAssertEqual(seconds, expected, accuracy: 0.05, "\(id) length")
        }
    }

    /// The JS return value and the real length differ for lullaby: the JS
    /// reports 0.72 s, but its second note runs 0.22 + 0.08 + 0.5 = 0.80 s.
    /// This pins the audible length, and the JS figure is still 0.72.
    func testLullabyAudibleLengthIsEightyMsPastTheJsReturnValue() {
        XCTAssertEqual(SynthEngine.jsSeconds(forId: "synth:lullaby"), 0.72)
        XCTAssertEqual(SynthEngine.audibleSeconds(forId: "synth:lullaby")!, 0.80, accuracy: 1e-9)
    }

    func testStartsAndEndsNearZeroWithNoClick() {
        for id in Sounds.builtIn.map({ $0.id }) {
            guard let s = SynthEngine.samples(forId: id, volume: 1) else { return XCTFail(id) }
            let peak = s.map { abs($0) }.max() ?? 0
            XCTAssertLessThan(abs(s[0]), 1e-3, "\(id) starts with a click")
            let tail = s.suffix(Int(0.005 * sr)).map { abs($0) }.max() ?? 0
            XCTAssertLessThan(tail, 0.02 * max(peak, 1e-9) + 1e-4, "\(id) ends with a click")
        }
    }

    func testVolumeScalesPeakLinearly() {
        for id in Sounds.builtIn.map({ $0.id }) {
            let full = SynthEngine.samples(forId: id, volume: 1)!.map { abs($0) }.max()!
            let half = SynthEngine.samples(forId: id, volume: 0.5)!.map { abs($0) }.max()!
            XCTAssertEqual(Double(half / full), 0.5, accuracy: 0.001, id)
        }
    }

    func testVolumeIsClampedAndNonFiniteFallsBackToDefault() {
        let full = SynthEngine.cloud(volume: 1)
        XCTAssertEqual(SynthEngine.cloud(volume: 3), full)
        XCTAssertEqual(SynthEngine.cloud(volume: -1), SynthEngine.cloud(volume: 0))
        XCTAssertEqual(SynthEngine.cloud(volume: .nan), SynthEngine.cloud(volume: SynthEngine.defaultVolume))
    }

    func testUnknownIdsHaveNoSamples() {
        XCTAssertNil(SynthEngine.samples(forId: "synth:marimba"))
        XCTAssertNil(SynthEngine.samples(forId: "custom:chime.wav"))
        XCTAssertNil(SynthEngine.jsSeconds(forId: "custom:chime.wav"))
    }

    func testRenderIsDeterministic() {
        XCTAssertEqual(SynthEngine.breeze(volume: 1), SynthEngine.breeze(volume: 1))
    }

    func testSampleRateChangesLengthNotDuration() {
        let a = SynthEngine.harp(sampleRate: 44100, volume: 1)
        let b = SynthEngine.harp(sampleRate: 48000, volume: 1)
        XCTAssertEqual(Double(a.count) / 44100, Double(b.count) / 48000, accuracy: 0.002)
        XCTAssertGreaterThan(b.count, a.count)
    }
}

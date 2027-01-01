import XCTest
@testable import GestureStudio

final class KarplusStrongTests: XCTestCase {
    func testFundamentalWithinFiveCents() throws {
        let sampleRate = 48_000.0
        let targets: [Double] = [
            PitchMapping.midiToFreq(60), // C4
            PitchMapping.midiToFreq(69), // A4
            PitchMapping.midiToFreq(76), // E5
        ]
        for freq in targets {
            let voice = KarplusVoice(sampleRate: sampleRate)
            voice.pluck(frequency: freq, amplitude: 0.9, attackMs: 3)
            // Skip attack transient; analyze a stable window.
            let raw = voice.renderExclusive(frameCount: Int(sampleRate * 1.2))
            let skip = Int(sampleRate * 0.05)
            let slice = Array(raw[skip..<min(raw.count, skip + Int(sampleRate * 0.5))])
            let detected = try XCTUnwrap(
                PitchDetector.autocorrelationFundamental(
                    samples: slice, sampleRate: sampleRate, minHz: freq * 0.5, maxHz: freq * 2.0
                )
            )
            let cents = PitchDetector.centsError(expected: freq, actual: detected)
            XCTAssertLessThan(
                abs(cents), 5.0,
                "freq \(freq) detected \(detected) error \(cents) cents"
            )
        }
    }

    func testAttackRampIsPresent() {
        let voice = KarplusVoice(sampleRate: 48_000)
        voice.pluck(frequency: 440, amplitude: 1.0, attackMs: 4)
        let samples = voice.renderExclusive(frameCount: 256)
        // First sample after trigger should be near silence due to ramp.
        XCTAssertLessThan(abs(samples[0]), 0.15)
        // Later in the attack window energy rises.
        let early = abs(samples[8])
        let later = samples[120...180].map { abs($0) }.max() ?? 0
        XCTAssertGreaterThan(later, early)
    }

    func testPolyphonyDoesNotCutRingingUntilCapSteal() {
        let engine = KarplusPolyEngine(voiceCount: 4, sampleRate: 48_000)
        let i0 = engine.noteOn(frequency: 220)
        _ = engine.render(frameCount: 2048)
        XCTAssertTrue(engine.voices[i0].active)
        let age0 = engine.voices[i0].age

        let i1 = engine.noteOn(frequency: 330)
        let i2 = engine.noteOn(frequency: 440)
        XCTAssertNotEqual(i0, i1)
        XCTAssertNotEqual(i0, i2)
        // Original note still ringing — not cut by newer plucks.
        XCTAssertTrue(engine.voices[i0].active)
        XCTAssertGreaterThanOrEqual(engine.voices[i0].age, age0)
        XCTAssertEqual(engine.activeCount, 3)

        _ = engine.noteOn(frequency: 550)
        XCTAssertEqual(engine.activeCount, 4)
        // Fifth pluck steals oldest.
        let stolen = engine.noteOn(frequency: 660)
        XCTAssertEqual(engine.activeCount, 4)
        XCTAssertEqual(engine.voices[stolen].frequency, 660, accuracy: 0.01)
    }
}

final class HarpToneTests: XCTestCase {
    private func rms(_ x: ArraySlice<Float>) -> Double {
        sqrt(x.reduce(0) { $0 + Double($1 * $1) } / Double(max(x.count, 1)))
    }

    func testLowNotesRingLongerThanHighNotes() {
        XCTAssertGreaterThan(KarplusVoice.decaySeconds(for: 130), KarplusVoice.decaySeconds(for: 1000))
        let low = KarplusVoice(sampleRate: 48_000)
        low.pluck(frequency: 196, amplitude: 0.8, velocity: 0.7)
        let samples = low.renderExclusive(frameCount: 48_000 * 2)
        // Still clearly audible 1.5 s later: within 30 dB of the start, like a harp string.
        let early = rms(samples[2_400..<7_200])
        let late = rms(samples[72_000..<96_000])
        XCTAssertGreaterThan(late, early * 0.0316, "early \(early) late \(late)")
    }

    func testHarderPluckIsBrighter() {
        func brightness(_ velocity: Double) -> Double {
            let v = KarplusVoice(sampleRate: 48_000)
            v.pluck(frequency: 330, amplitude: 0.8, velocity: velocity)
            let s = v.renderExclusive(frameCount: 9_600)
            // Energy of the sample-to-sample difference vs the signal: more highs → larger ratio.
            var diff = 0.0, total = 0.0
            for i in 1..<s.count {
                let d = Double(s[i] - s[i - 1])
                diff += d * d
                total += Double(s[i] * s[i])
            }
            return diff / max(total, 1e-12)
        }
        XCTAssertGreaterThan(brightness(1.0), brightness(0.1))
    }

    func testNoteIsNotCutOffEarly() {
        let engine = KarplusPolyEngine(voiceCount: 2, sampleRate: 48_000)
        let idx = engine.noteOn(frequency: 440, amplitude: 0.6, velocity: 0.6)
        for _ in 0..<40 { _ = engine.render(frameCount: 512) } // ~0.43 s
        XCTAssertTrue(engine.voices[idx].active, "a plucked note should still ring after 0.4 s")
    }
}

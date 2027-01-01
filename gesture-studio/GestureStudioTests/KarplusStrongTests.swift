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

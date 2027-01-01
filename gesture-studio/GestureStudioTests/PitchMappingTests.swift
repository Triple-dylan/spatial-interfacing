import XCTest
@testable import GestureStudio

final class PitchMappingTests: XCTestCase {
    func testLongerIsLower() {
        let short = PitchMapping.lengthToNote(length: 90, minLen: 80, maxLen: 1000, scale: .pentatonic)
        let long = PitchMapping.lengthToNote(length: 900, minLen: 80, maxLen: 1000, scale: .pentatonic)
        XCTAssertLessThan(long.freq, short.freq)
        XCTAssertLessThan(long.midi, short.midi)
        XCTAssertFalse(short.name.isEmpty)
        XCTAssertFalse(long.name.isEmpty)
    }

    func testScalesQuantizeAndCycle() {
        XCTAssertEqual(PitchMapping.nextScale(.pentatonic), .major)
        XCTAssertEqual(PitchMapping.nextScale(.major), .chromatic)
        XCTAssertEqual(PitchMapping.nextScale(.chromatic), .pentatonic)
        let midis = PitchMapping.scaleMidis(.chromatic, rootMIDI: 60, octaves: 1)
        XCTAssertEqual(midis.first, 60)
        XCTAssertTrue(midis.contains(61))
        let note = PitchMapping.lengthToNote(length: 400, minLen: 80, maxLen: 800, scale: .major)
        XCTAssertTrue(PitchMapping.scaleMidis(.major).contains(note.midi))
    }

    func testDiagonalStableMapping() {
        let a = PitchMapping.noteForStringLength(400, viewWidth: 1280, viewHeight: 800, scale: .pentatonic)
        let b = PitchMapping.noteForStringLength(400, viewWidth: 2560, viewHeight: 1600, scale: .pentatonic)
        // Same absolute px on larger display is a smaller fraction → higher pitch.
        XCTAssertGreaterThan(b.freq, a.freq)
    }
}

import XCTest
@testable import GestureStudio

final class DictationTests: XCTestCase {
    func testFillerSoundsGoAndCapitalsComeBack() {
        XCTAssertEqual(TranscriptCleaner.clean("um so i think uh we should ship it"),
                       [.text("So I think we should ship it")])
    }

    func testSpokenPunctuationAndLines() {
        XCTAssertEqual(TranscriptCleaner.clean("hey sam comma are you free tomorrow question mark new line thanks period"),
                       [.text("Hey sam, are you free tomorrow?"), .newLine, .text("Thanks.")])
        XCTAssertEqual(TranscriptCleaner.clean("first point new paragraph second point"),
                       [.text("First point"), .newParagraph, .text("Second point")])
    }

    func testRecognizerPunctuationIsKeptAndNextSentenceCapitalized() {
        XCTAssertEqual(TranscriptCleaner.clean("Sounds good. see you then"), [.text("Sounds good. See you then")])
    }

    func testContinuingAddsASpaceAndKeepsCase() {
        XCTAssertEqual(TranscriptCleaner.clean("and then we left", continuing: true), [.text(" and then we left")])
    }

    func testDeleteThat() {
        XCTAssertEqual(TranscriptCleaner.clean("Delete that."), [.deleteLast])
        XCTAssertEqual(TranscriptCleaner.clean("scratch that"), [.deleteLast])
        XCTAssertEqual(TranscriptCleaner.typedLength([.text("Hello there"), .newLine]), 12)
    }

    func testNothingSaidTypesNothing() {
        XCTAssertEqual(TranscriptCleaner.clean("  "), [])
        XCTAssertEqual(TranscriptCleaner.clean("um uh"), [])
    }

    func testVoiceCommandsOnlyWhenTheWholePhraseIsACommand() {
        XCTAssertEqual(VoiceCommand.parse("Control mode."), .mode(.control))
        XCTAssertEqual(VoiceCommand.parse("Switch to electric"), .instrument(.electricGuitar))
        XCTAssertEqual(VoiceCommand.parse("Throw this to the wall!"), .throwToWall)
        XCTAssertEqual(VoiceCommand.parse("hey spatial clear the board"), .clearBoard)
        XCTAssertEqual(VoiceCommand.parse("Open X-ray"), .toggleXRay)
        XCTAssertNil(VoiceCommand.parse("I want to clear the board after lunch"), "a sentence with the words in it is typed, not run")
        XCTAssertNil(VoiceCommand.parse("electric"))
    }
}

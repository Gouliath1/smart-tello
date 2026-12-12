import XCTest
@testable import SmartTello

final class VoiceParserTests: XCTestCase {
    func testEnglish() {
        let cases: [(String, Intent)] = [
            ("take off", .takeoff), ("Takeoff", .takeoff), ("land", .land),
            ("up", .move(.up)), ("go down please", .move(.down)),
            ("left", .move(.left)), ("turn right", .move(.right)),
            ("forward", .move(.forward)), ("back", .move(.back)), ("stop", .stop),
        ]
        for (text, want) in cases { XCTAssertEqual(VoiceParser.parse(text), want, text) }
    }

    func testFrench() {
        let cases: [(String, Intent)] = [
            ("décolle", .takeoff), ("atterris", .land), ("monte", .move(.up)),
            ("descends", .move(.down)), ("gauche", .move(.left)),
            ("à droite", .move(.right)), ("arrête", .stop),
        ]
        for (text, want) in cases { XCTAssertEqual(VoiceParser.parse(text), want, text) }
    }

    func testSafetyPriority() {
        XCTAssertEqual(VoiceParser.parse("stop going up"), .stop)
        XCTAssertEqual(VoiceParser.parse("emergency land"), .emergency)
    }

    func testNoFalsePositives() {
        XCTAssertNil(VoiceParser.parse("hello there"))
        XCTAssertNil(VoiceParser.parse("update the backup"))
        XCTAssertNil(VoiceParser.parse(""))
    }

    func testSdkStrings() {
        XCTAssertEqual(Intent.takeoff.sdk(step: 30), "takeoff")
        XCTAssertEqual(Intent.move(.up).sdk(step: 30), "up 30")
        XCTAssertEqual(Intent.move(.left).sdk(step: 5), "left 20")
        XCTAssertEqual(Intent.move(.back).sdk(step: 500), "back 100")
    }
}

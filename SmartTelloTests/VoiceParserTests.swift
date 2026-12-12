import XCTest
@testable import SmartTello

final class VoiceParserTests: XCTestCase {
    func testEnglish() {
        let cases: [(String, Intent)] = [
            ("take off", .takeoff), ("Takeoff", .takeoff), ("land", .land),
            ("up", .move(.up)), ("go down please", .move(.down)),
            ("left", .move(.left)), ("turn right", .turn(90)),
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

    func testTurns() {
        let cases: [(String, Intent)] = [
            ("turn around", .turn(180)), ("turn around yourself", .turn(360)), ("turn around you", .turn(360)),
            ("180 degrees", .turn(180)), ("180°", .turn(180)), ("180-", .turn(180)), ("one eighty", .turn(180)),
            ("ninety degrees", .turn(90)), ("rotate left", .turn(-90)), ("turn left 45 degrees", .turn(-45)),
            ("turn right forty five", .turn(45)), ("u-turn", .turn(180)), ("half turn", .turn(180)),
            ("spin", .turn(360)), ("turn counterclockwise", .turn(-90)),
            ("demi-tour", .turn(180)), ("tourne sur toi-même", .turn(360)), ("tourne à gauche", .turn(-90)),
            ("tourne à droite de quatre-vingt-dix degrés", .turn(90)), ("cent quatre-vingts degrés", .turn(180)),
            ("quart de tour", .turn(90)),
        ]
        for (text, want) in cases { XCTAssertEqual(VoiceParser.parse(text), want, text) }
    }

    func testDistances() {
        let cases: [(String, Intent)] = [
            ("forward 2 meters", .go(.forward, cm: 200)), ("go forward two meters", .go(.forward, cm: 200)),
            ("up half a meter", .go(.up, cm: 50)), ("left 50 centimeters", .go(.left, cm: 50)),
            ("back 1 meter", .go(.back, cm: 100)), ("avance de un mètre", .go(.forward, cm: 100)),
            ("monte de cinquante centimètres", .go(.up, cm: 50)), ("forward 10 cm", .go(.forward, cm: 20)),
        ]
        for (text, want) in cases { XCTAssertEqual(VoiceParser.parse(text), want, text) }
    }

    func testMishearAliases() {
        XCTAssertEqual(VoiceParser.parse("Take"), .takeoff)
        XCTAssertEqual(VoiceParser.parse("App"), .move(.up))
        XCTAssertEqual(VoiceParser.parse("Démarre"), .takeoff)
        XCTAssertNil(VoiceParser.parse("take a look"))
    }

    func testCamera() {
        let cases: [(String, Intent)] = [
            ("take a photo", .photo), ("take a picture", .photo), ("snap", .photo), ("prends une photo", .photo),
            ("record", .record(true)), ("start recording", .record(true)), ("enregistre", .record(true)),
            ("stop recording", .record(false)), ("arrête d'enregistrer", .record(false)),
            ("stop", .stop), ("take off", .takeoff),
        ]
        for (text, want) in cases { XCTAssertEqual(VoiceParser.parse(text), want, text) }
    }

    func testNumberWords() {
        XCTAssertEqual(NumberWords.normalize("one hundred and eighty degrees"), "180 degrees")
        XCTAssertEqual(NumberWords.normalize("two seventy"), "270")
        XCTAssertEqual(NumberWords.normalize("trois cent soixante"), "360")
        XCTAssertEqual(NumberWords.normalize("quatre-vingt-dix"), "90")
        XCTAssertEqual(NumberWords.normalize("soixante-quinze"), "75")
        XCTAssertEqual(NumberWords.normalize("twenty one"), "21")
    }

    func testSdkStrings() {
        XCTAssertEqual(Intent.turn(180).sdk(step: 0), "cw 180")
        XCTAssertEqual(Intent.turn(-90).sdk(step: 0), "ccw 90")
        XCTAssertEqual(Intent.go(.forward, cm: 200).sdk(step: 0), "forward 200")
        XCTAssertEqual(Intent.takeoff.sdk(step: 30), "takeoff")
        XCTAssertEqual(Intent.move(.up).sdk(step: 30), "up 30")
        XCTAssertEqual(Intent.move(.left).sdk(step: 5), "left 20")
        XCTAssertEqual(Intent.move(.back).sdk(step: 500), "back 100")
    }
}

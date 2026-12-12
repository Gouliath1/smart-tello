import Foundation

enum Direction: String {
    case up, down, left, right, forward, back
}

enum Intent: Equatable {
    case takeoff, land, stop, emergency
    case move(Direction)

    /// Tello SDK command string.
    func sdk(step: Int) -> String {
        switch self {
        case .takeoff: return "takeoff"
        case .land: return "land"
        case .stop: return "stop"
        case .emergency: return "emergency"
        case .move(let d): return "\(d.rawValue) \(max(20, min(100, step)))"
        }
    }

    var label: String {
        switch self {
        case .takeoff: return "take off"
        case .land: return "land"
        case .stop: return "stop"
        case .emergency: return "emergency"
        case .move(let d): return d.rawValue
        }
    }
}

/// Turns a spoken phrase (English or French) into an Intent. First matching rule wins,
/// so safety words come first.
enum VoiceParser {
    private static let rules: [(Intent, String)] = [
        (.emergency, "emergency|kill|urgence"),
        (.stop, "stop|hover|halt|freeze|pause|arr[eê]te\\w*|stoppe\\w*"),
        (.land, "land(?:ing)?|atterr\\w*"),
        (.takeoff, "take ?off|launch|d[ée]coll\\w*"),
        (.move(.up), "up|rise|raise|higher|monte\\w*|haut"),
        (.move(.down), "down|lower|descend\\w*|bas"),
        (.move(.left), "left|gauche"),
        (.move(.right), "right|droite"),
        (.move(.forward), "forward|ahead|avance\\w*"),
        (.move(.back), "back(?:ward)?|recule\\w*|arri[eè]re"),
    ]

    private static let compiled: [(Intent, NSRegularExpression)] = rules.map { intent, pattern in
        (intent, try! NSRegularExpression(pattern: "\\b(?:\(pattern))\\b", options: [.caseInsensitive]))
    }

    static func parse(_ text: String) -> Intent? {
        let range = NSRange(text.startIndex..., in: text)
        for (intent, rx) in compiled where rx.firstMatch(in: text, range: range) != nil {
            return intent
        }
        return nil
    }
}

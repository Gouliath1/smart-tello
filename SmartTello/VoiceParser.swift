import Foundation

enum Direction: String {
    case up, down, left, right, forward, back
}

enum Intent: Equatable {
    case takeoff, land, stop, emergency
    case move(Direction)            // short burst
    case go(Direction, cm: Int)     // "forward two meters"
    case turn(Int)                  // degrees, positive = clockwise
    case photo
    case record(Bool)               // start / stop recording

    /// Tello SDK command string.
    func sdk(step: Int) -> String {
        switch self {
        case .takeoff: return "takeoff"
        case .land: return "land"
        case .stop: return "stop"
        case .emergency: return "emergency"
        case .move(let d): return "\(d.rawValue) \(max(20, min(100, step)))"
        case .go(let d, let cm): return "\(d.rawValue) \(max(20, min(500, cm)))"
        case .turn(let deg): return "\(deg < 0 ? "ccw" : "cw") \(max(1, min(360, abs(deg))))"
        case .photo, .record: return ""  // handled on the phone, not sent to the drone
        }
    }

    var label: String {
        switch self {
        case .takeoff: return "take off"
        case .land: return "land"
        case .stop: return "hold"
        case .emergency: return "emergency"
        case .move(let d): return d.rawValue
        case .go(let d, let cm): return "\(d.rawValue) \(cm) cm"
        case .turn(let deg): return "turn \(deg < 0 ? "left" : "right") \(abs(deg))°"
        case .photo: return "photo"
        case .record(let on): return on ? "record" : "stop recording"
        }
    }

    /// Moves and turns may still get an amount ("…two meters", "…180 degrees"), so the listener waits a beat for them.
    var takesAmount: Bool {
        switch self {
        case .move, .go, .turn: return true
        default: return false
        }
    }
}

/// Turns a spoken phrase (English or French) into an Intent. Safety words come first, then turns,
/// then moves (with an optional distance).
enum VoiceParser {
    private static func rx(_ p: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: p, options: [.caseInsensitive])
    }

    // Camera words come right after emergency and before "stop", so "stop recording" doesn't make the drone hover.
    private static let stopRecording = rx("\\b(?:stop|end|finish|arr[eê]te\\w*|stoppe\\w*)\\W+(?:\\w+\\W+){0,2}?(?:record\\w*|video|vid[ée]o|enregistr\\w*|film\\w*)\\b")
    private static let startRecording = rx("\\b(?:record\\w*|film\\w*|enregistr\\w*)\\b")
    private static let photoWords = rx("\\b(?:photo\\w*|pictures?|snap\\w*|selfie|screenshot|cheese|cliché)\\b")

    private static let flightRules: [(Intent, NSRegularExpression)] = [
        (.emergency, rx("\\b(?:emergency|kill|urgence)\\b")),
        (.stop, rx("\\b(?:stop|hold|hover|halt|freeze|pause|immobile|arr[eê]te\\w*|stoppe\\w*)\\b")),
        (.land, rx("\\b(?:land(?:ing)?|atterr\\w*)\\b")),
        (.takeoff, rx("\\b(?:take ?off|launch|d[ée]coll\\w*)\\b")),
    ]

    private static let moveRules: [(Direction, NSRegularExpression)] = [
        (.up, rx("\\b(?:up|rise|raise|higher|monte\\w*|haut)\\b")),
        (.down, rx("\\b(?:down|lower|descend\\w*|bas)\\b")),
        (.left, rx("\\b(?:left|gauche)\\b")),
        (.right, rx("\\b(?:right|droite)\\b")),
        (.forward, rx("\\b(?:forward|ahead|avance\\w*)\\b")),
        (.back, rx("\\b(?:back(?:ward)?|recule\\w*|arri[eè]re)\\b")),
    ]

    /// Words the recognizer often produces for a command when it only catches part of it. Whole utterance only.
    private static let aliases: [String: Intent] = [
        "take": .takeoff, "démarre": .takeoff, "demarre": .takeoff,
        "app": .move(.up), "front": .move(.forward),
        "derrière": .move(.back), "derriere": .move(.back), "behind": .move(.back),
    ]

    // Turns
    private static let turnWord = rx("\\b(?:turn|rotate|spin|pivot|swivel|tourne\\w*|pivote\\w*|demi[- ]tour|quart de tour|u[- ]?turn|about[- ]?face|tour complet|full (?:turn|circle|rotation))\\b|°|\\bdegr\\w*|\\bdeg\\b")
    private static let fullSpin = rx("\\b(?:yourself|around you|on the spot|full|spin|twirl|sur toi|autour de toi|complet|360)\\b")
    private static let halfTurn = rx("\\b(?:half|demi|u[- ]?turn|about|around|back|behind|derri\\w+)\\b")
    private static let quarterTurn = rx("\\b(?:quarter|quart)\\b")
    private static let counterClockwise = rx("\\b(?:left|gauche|counter\\w*|anti\\w*|inverse)\\b")
    private static let lengthAmount = rx("(\\d+(?:[.,]\\d+)?)\\s*(meters?|metres?|mètres?|m|centim\\w*|cm|feet|foot|ft)\\b")
    private static let anyNumber = rx("(\\d{1,4})")
    private static let bareAngle = rx("^\\W*(\\d{2,3})\\W*$")

    static func parse(_ raw: String) -> Intent? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty else { return nil }
        let whole = text.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        if let a = aliases[whole] { return a }

        let range = { (s: String) in NSRange(s.startIndex..., in: s) }
        if let first = flightRules.first, first.1.firstMatch(in: text, range: range(text)) != nil { return first.0 }
        if stopRecording.firstMatch(in: text, range: range(text)) != nil { return .record(false) }
        if startRecording.firstMatch(in: text, range: range(text)) != nil { return .record(true) }
        if photoWords.firstMatch(in: text, range: range(text)) != nil { return .photo }
        for (intent, r) in flightRules where r.firstMatch(in: text, range: range(text)) != nil { return intent }

        let t = NumberWords.normalize(text)
        if let turn = parseTurn(t) { return turn }

        for (d, r) in moveRules where r.firstMatch(in: t, range: range(t)) != nil {
            if let cm = distanceCm(in: t) { return .go(d, cm: cm) }
            return .move(d)
        }
        return nil
    }

    private static func int(_ m: NSTextCheckingResult, _ i: Int, in s: String) -> Int? {
        guard let r = Range(m.range(at: i), in: s) else { return nil }
        return Int(s[r].replacingOccurrences(of: ",", with: ".").split(separator: ".")[0])
    }

    /// Distance in cm from "2 meters", "50 cm", "3 feet".
    private static func distanceCm(in t: String) -> Int? {
        let t = t.replacingOccurrences(of: "(?:half (?:a |an )?(?:meter|metre)|(?:un )?demi[- ]m[eè]tre)", with: "50 cm", options: .regularExpression)
        guard let m = lengthAmount.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
              let nr = Range(m.range(at: 1), in: t), let ur = Range(m.range(at: 2), in: t),
              let v = Double(t[nr].replacingOccurrences(of: ",", with: ".")) else { return nil }
        let unit = t[ur].lowercased()
        let cm = unit.hasPrefix("c") ? v : (unit.hasPrefix("f") ? v * 30 : v * 100)
        return max(20, min(500, Int(cm.rounded())))
    }

    private static func parseTurn(_ t: String) -> Intent? {
        let full = NSRange(t.startIndex..., in: t)
        // A bare "180" or "ninety" counts as a turn; other bare numbers don't.
        var bare: Int?
        if let m = bareAngle.firstMatch(in: t, range: full), let v = int(m, 1, in: t), [45, 90, 135, 180, 270, 360].contains(v) { bare = v }
        guard turnWord.firstMatch(in: t, range: full) != nil || bare != nil else { return nil }

        // The first number that is not a distance is the angle.
        var degrees = bare
        if degrees == nil {
            let t2 = lengthAmount.stringByReplacingMatches(in: t, range: full, withTemplate: " ")
            if let m = anyNumber.firstMatch(in: t2, range: NSRange(t2.startIndex..., in: t2)), let v = int(m, 1, in: t2), v >= 1 {
                degrees = min(v, 360)
            }
        }
        if degrees == nil {
            if fullSpin.firstMatch(in: t, range: full) != nil { degrees = 360 }
            else if halfTurn.firstMatch(in: t, range: full) != nil { degrees = 180 }
            else { degrees = 90 }  // "turn left", "quarter turn"
        }
        let ccw = counterClockwise.firstMatch(in: t, range: full) != nil
        return .turn(ccw ? -(degrees ?? 90) : (degrees ?? 90))
    }

    /// Phrases that bias the recognizer toward the words we care about.
    static func contextualStrings(locale: String) -> [String] {
        if locale.hasPrefix("fr") {
            return ["décolle", "atterris", "arrête", "urgence", "avance", "recule", "gauche", "droite", "monte", "descends",
                    "demi-tour", "quart de tour", "tourne à gauche", "tourne à droite", "tourne sur toi-même",
                    "cent quatre-vingts degrés", "quatre-vingt-dix degrés", "trois cent soixante degrés",
                    "avance de un mètre", "recule de deux mètres", "monte de cinquante centimètres",
                    "prends une photo", "enregistre", "arrête d'enregistrer"]
        }
        return ["take off", "land", "stop", "emergency", "forward", "backward", "left", "right", "up", "down",
                "turn around", "turn left", "turn right", "turn around yourself", "rotate", "spin", "u-turn", "half turn",
                "180 degrees", "90 degrees", "360 degrees", "forward one meter", "back two meters", "up half a meter",
                "take a photo", "take a picture", "start recording", "stop recording"]
    }
}

/// Spoken numbers to digits ("one eighty" → "180", "quatre-vingt-dix" → "90"), English and French.
enum NumberWords {
    private static let units: [String: Int] = [
        "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9,
        "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16,
        "seventeen": 17, "eighteen": 18, "nineteen": 19,
        "un": 1, "une": 1, "deux": 2, "trois": 3, "quatre": 4, "cinq": 5, "sept": 7, "huit": 8, "neuf": 9,
        "onze": 11, "douze": 12, "treize": 13, "quatorze": 14, "quinze": 15, "seize": 16,
    ]
    private static let tens: [String: Int] = [
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
        "dix": 10, "vingt": 20, "vingts": 20, "trente": 30, "quarante": 40, "cinquante": 50, "soixante": 60,
    ]
    private static let hundreds: Set<String> = ["hundred", "cent", "cents"]
    private static let filler: Set<String> = ["and", "et"]

    static func normalize(_ text: String) -> String {
        let tokens = text.split(whereSeparator: { $0 == " " || $0 == "-" }).map(String.init)
        var out: [String] = []
        var i = 0
        while i < tokens.count {
            let (value, used) = number(at: i, in: tokens)
            if used > 0 { out.append(String(value)); i += used } else { out.append(tokens[i]); i += 1 }
        }
        return out.joined(separator: " ")
    }

    /// Reads one number starting at `start`; returns its value and how many tokens it used (0 = none).
    private static func number(at start: Int, in tokens: [String]) -> (Int, Int) {
        func word(_ k: Int) -> String { tokens[k].trimmingCharacters(in: .punctuationCharacters) }
        var cur = 0, used = 0, k = start
        var last = ""            // last word consumed
        var sawHundred = false
        while k < tokens.count {
            let w = word(k)
            if let u = units[w] {
                if units[last] != nil { break }  // "one two" are two numbers
                cur += u
            } else if let t = tens[w] {
                if (w == "vingt" || w == "vingts"), last == "quatre" {
                    cur = cur - 4 + 80
                } else if cur >= 1 && cur <= 3 && units[last] != nil && !sawHundred && t >= 40 {
                    cur = cur * 100 + t             // "one eighty" = 180
                } else if tens[last] != nil && !(w == "dix" && (last == "soixante" || last == "vingt" || last == "vingts")) {
                    break
                } else {
                    cur += t
                }
            } else if hundreds.contains(w) {
                cur = cur == 0 ? 100 : (cur < 10 ? cur * 100 : cur + 100)
                sawHundred = true
            } else if filler.contains(w), used > 0, k + 1 < tokens.count, units[word(k + 1)] != nil || tens[word(k + 1)] != nil {
                used += 1; k += 1; continue
            } else {
                break
            }
            last = w
            used += 1
            k += 1
        }
        return (cur, used)
    }
}

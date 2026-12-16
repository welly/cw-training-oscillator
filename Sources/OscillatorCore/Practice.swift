import Foundation

/// Something for the operator to send: characters (letters, figures, prosigns), split into words.
public struct PracticeTarget: Equatable, Sendable {
    public struct Token: Equatable, Sendable {
        /// As the decoder shows it: "G", "3", or "A̅R̅" for a prosign.
        public var text: String
        /// True when a word space comes before this character.
        public var startsWord: Bool
    }

    public var tokens: [Token]

    /// Parses text like "CQ DE G3AJM <AR>". Characters with no Morse code are dropped.
    public init(_ text: String) {
        var tokens: [Token] = []
        var newWord = false
        let chars = Array(text.uppercased())
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c.isWhitespace {
                newWord = !tokens.isEmpty
                i += 1
                continue
            }
            var token: String?
            if c == "<", let close = chars[(i + 1)...].firstIndex(of: ">"),
               MorseCode.prosigns[String(chars[(i + 1)..<close])] != nil {
                token = MorseCode.overlined(String(chars[(i + 1)..<close]))
                i = close + 1
            } else {
                if MorseCode.characters[c] != nil { token = String(c) }
                i += 1
            }
            if let token {
                tokens.append(Token(text: token, startsWord: newWord))
                newWord = false
            }
        }
        self.tokens = tokens
    }

    public var isEmpty: Bool { tokens.isEmpty }
    public var count: Int { tokens.count }

    /// The target as it should copy, e.g. "CQ DE G3AJM".
    public var text: String {
        tokens.map { ($0.startsWord ? " " : "") + $0.text }.joined()
    }

    /// How long a silence, in seconds, means the operator has finished an attempt. Once the last
    /// character has been sent correctly it's a word gap. If something went wrong it's clearly
    /// longer than that, so a character that breaks up doesn't end things early. Nil when
    /// everything is right so far: stopping to think is fine, and they carry on from there.
    public func endPause(after sent: [DecodedCharacter], timing: MorseTiming) -> Double? {
        let progress = AttemptProgress(target: self, sent: sent)
        if progress.isComplete { return Decoder.wordGapUnits * timing.spacingUnit }
        return progress.isRight ? nil : Self.longPause(timing)
    }

    /// A silence that's clearly a stop rather than spacing.
    public static func longPause(_ timing: MorseTiming) -> Double {
        max(20 * timing.unit, 12 * timing.spacingUnit)
    }
}

/// How much the spacing counts towards getting a target right.
public enum SpacingRule: String, CaseIterable, Identifiable, Sendable {
    /// Only the characters count. Spacing is scored and shown, but never fails an attempt.
    case relaxed
    /// Spaces have to be where they belong, with some give: a quick word gap passes if it stands
    /// out, and a long phrase may have a slip.
    case standard
    /// Every gap has to copy as the right kind at the speed that's set.
    case strict

    public var id: String { rawValue }
    public var label: String { rawValue.capitalized }
}

/// How an attempt at a target went, character by character and gap by gap.
public struct AttemptResult: Equatable, Sendable {
    public enum CharacterStatus: Equatable, Sendable {
        case correct
        /// Sent as something else (what was copied).
        case wrong(String)
        case missing
    }

    public enum GapStatus: Equatable, Sendable {
        /// The right kind of gap.
        case good
        /// A letter gap of 4 to 5 units: copies correctly but is drifting towards a word space.
        case long
        /// A letter gap of 5 units or more: copies as a word space.
        case unwantedSpace
        /// A word gap shorter than the Farnsworth speed asks for, but clearly longer than the
        /// operator's letter gaps: a listener still hears a new word.
        case quickWord
        /// A word gap too close to the letter gaps: the words run together.
        case missingSpace
        /// A word gap that drags, but isn't so long that the operator had clearly stopped. Worth
        /// saying, never a mistake.
        case longWord
    }

    /// One per target character.
    public var characters: [CharacterStatus]
    /// One per target character: the gap before it (nil for the first, or when it can't be
    /// judged because a neighbour was missing or extra characters came between).
    public var gaps: [GapStatus?]
    /// The gap lengths in units, alongside `gaps`.
    public var gapUnits: [Double?]
    /// Characters copied that aren't in the target.
    public var extra: [String]
    /// Indexes of the sent characters that a listener hears starting a new word.
    public var wordStarts: Set<Int>
    /// How much the spacing counts towards `isCorrect`.
    public var rule: SpacingRule

    public var characterErrors: Int {
        characters.filter { $0 != .correct }.count + extra.count
    }
    public var spacingErrors: Int {
        gaps.filter { $0 == .unwantedSpace || $0 == .missingSpace }.count
    }
    public var longGaps: Int { gaps.filter { $0 == .long }.count }
    public var quickWordGaps: Int { gaps.filter { $0 == .quickWord }.count }
    /// Every character right, and the spacing good enough for the rule. Standard allows one unwanted
    /// or missing space for every 10 characters, or a long phrase would hardly ever pass.
    public var isCorrect: Bool {
        guard characterErrors == 0 else { return false }
        switch rule {
        case .relaxed: return true
        case .standard: return spacingErrors <= characters.count / 10
        case .strict: return spacingErrors == 0
        }
    }

    /// What to watch when sending it again, in a few words: the one letter that
    /// went wrong, or what to do about the spacing. Nil when there isn't one thing to say.
    public func hint(for target: PracticeTarget) -> String? {
        guard !isCorrect else { return nil }
        let wrong = characters.indices.filter { characters[$0] != .correct }
        if wrong.count == 1 { return "Watch the \(target.tokens[wrong[0]].text)" }
        if wrong.count > 1 { return nil }
        if !extra.isEmpty { return extra.count == 1 ? "One letter too many" : nil }
        return spacingComment(in: target)
    }

    /// How good the spacing was, 0 to 1: each gap counts fully when it's the right kind, half when
    /// it's a long letter gap or a quick word gap. Nil when there was no gap to judge.
    public var spacingScore: Double? {
        let judged = gaps.compactMap { $0 }
        guard !judged.isEmpty else { return nil }
        let marks = judged.reduce(0.0) { sum, gap in
            switch gap {
            case .good: sum + 1
            case .long, .quickWord, .longWord: sum + 0.5
            case .unwantedSpace, .missingSpace: sum
            }
        }
        return marks / Double(judged.count)
    }

    /// How many times the typical letter gap a word gap must be to stand out from it.
    public static let wordGapRatio = 1.4

    /// Word gaps longer than this many units drag.
    public static let longestWordGap = 9.0

    /// Judges the gap before each target character, given its length in spacing units.
    ///
    /// A word gap of 5 units is always good. With Farnsworth that can be several times a normal
    /// word gap, so a shorter one passes as quick when it stands out from the letter gaps around
    /// it (`wordGapRatio`) and is at least 5 dits long. The strict rule doesn't allow that.
    public static func gapStatuses(units: [Double?], target: PracticeTarget, timing: MorseTiming,
                                   rule: SpacingRule) -> [GapStatus?] {
        let letterGaps = zip(units, target.tokens)
            .compactMap { units, token in token.startsWord ? nil : units }
            .filter { $0 < Decoder.wordGapUnits }
            .sorted()
        let middle = letterGaps.count / 2
        let typical = letterGaps.isEmpty ? 0
            : letterGaps.count % 2 == 1 ? letterGaps[middle] : (letterGaps[middle - 1] + letterGaps[middle]) / 2
        let shortestWord = rule == .strict ? Decoder.wordGapUnits : max(Decoder.wordGapUnits * timing.unit / timing.spacingUnit,
                               typical * wordGapRatio)
        return zip(units, target.tokens).map { units, token in
            guard let units else { return nil }
            switch CharacterGap.Kind(units: units) {
            case .word where !token.startsWord: return .unwantedSpace
            case .word: return units > longestWordGap && units <= Decoder.longestMeasuredGap ? .longWord : .good
            case _ where token.startsWord: return units >= shortestWord ? .quickWord : .missingSpace
            case .longLetter: return .long
            case .letter: return .good
            }
        }
    }

    /// Whether a gap is worth telling the operator about. (Near misses only count in the score.)
    public static func isOff(_ gap: GapStatus?) -> Bool {
        gap == .unwantedSpace || gap == .missingSpace || gap == .longWord
    }

    /// Where the spacing went wrong, in a few words: the place if it was one gap, otherwise the
    /// kind. Nil if there's nothing worth saying.
    public func spacingComment(in target: PracticeTarget) -> String? {
        let off = gaps.indices.filter { Self.isOff(gaps[$0]) }
        guard let k = off.first else { return nil }
        if off.count == 1 {
            // The word before the gap, or the part of it sent so far.
            var first = k - 1
            while first > 0 && !target.tokens[first].startsWord { first -= 1 }
            let before = target.tokens[first..<k].map(\.text).joined()
            switch gaps[k] {
            case .missingSpace: return "Word gap too short after " + before
            case .longWord: return "Word gap too long after " + before
            default: return "Letter gap too long after " + before
            }
        }
        let short = gaps.contains(.missingSpace), long = gaps.contains(.longWord)
        let words = short && long ? "uneven" : short ? "short" : long ? "long" : nil
        guard gaps.contains(.unwantedSpace) else {
            return words == "uneven" ? "Word gaps uneven" : "Word gaps too " + (words ?? "")
        }
        return words.map { "Letter gaps long, word gaps \($0)" } ?? "Letter gaps too long"
    }

    /// What was copied, with the spaces a listener would hear.
    public func copied(_ sent: [DecodedCharacter]) -> String {
        sent.enumerated().map { i, c in (wordStarts.contains(i) ? " " : "") + c.text }.joined()
    }

    /// What went wrong in a few words, e.g. "Word gap too short after WX" or
    /// "2 characters wrong, 3 gaps too long, 1 too short". Nil when nothing did; a correct attempt
    /// can still have a spacing slip.
    public func problems(in target: PracticeTarget) -> String? {
        // When spacing doesn't count, a wrong attempt is about the characters alone.
        let spacingErrors = rule == .relaxed && characterErrors > 0 ? 0 : spacingErrors
        if characterErrors == 0 && spacingErrors == 0 { return nil }
        if characterErrors == 0, spacingErrors == 1, !gaps.contains(.longWord) { return spacingComment(in: target) }
        var parts: [String] = []
        if characterErrors > 0 { parts.append("\(characterErrors) character\(characterErrors == 1 ? "" : "s") wrong") }
        for (status, name) in [(GapStatus.unwantedSpace, "too long"), (.missingSpace, "too short")] where spacingErrors > 0 {
            let n = gaps.filter { $0 == status }.count
            guard n > 0 else { continue }
            let saidGaps = parts.last?.contains("gap") == true
            parts.append("\(n) " + (saidGaps ? "" : n == 1 ? "gap " : "gaps ") + name)
        }
        return parts.joined(separator: ", ")
    }

    /// Lines what was sent up against the target and judges each character and gap.
    public init(target: PracticeTarget, sent: [DecodedCharacter], timing: MorseTiming, rule: SpacingRule) {
        self.rule = rule
        let n = target.count
        let alignment = Alignment(target: target, sent: sent)
        let matched = alignment.match()
        let used = Set(matched.compactMap { $0 })
        extra = sent.indices.filter { !used.contains($0) }.map { sent[$0].text }
        characters = (0..<n).map { k in
            guard let j = matched[k] else { return .missing }
            return sent[j].text == target.tokens[k].text ? .correct : .wrong(sent[j].text)
        }
        gapUnits = alignment.gapUnits(matched)
        gaps = Self.gapStatuses(units: gapUnits, target: target, timing: timing, rule: rule)
        // A gap with no length was a pause too long to measure.
        wordStarts = Set(sent.indices.filter {
            $0 > 0 && (sent[$0].gapBefore ?? .infinity) >= Decoder.wordGapUnits
        })
        for k in 0..<n where gaps[k] == .quickWord {
            if let j = matched[k] { wordStarts.insert(j) }
        }
    }
}

/// Where practice targets come from.
public enum PracticeSource: String, CaseIterable, Identifiable, Sendable {
    case myCallsign, callsigns, words, exchanges

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .myCallsign: "My callsign"
        case .callsigns: "Callsigns"
        case .words: "Words"
        case .exchanges: "QSO phrases"
        }
    }
}

/// Makes practice targets.
public struct PracticeGenerator {
    /// The operator's own callsign, used by `.myCallsign` and in QSO phrases.
    public var myCallsign: String

    public init(myCallsign: String) {
        self.myCallsign = myCallsign
    }

    public func next<R: RandomNumberGenerator>(_ source: PracticeSource, avoiding previous: String? = nil,
                                               using rng: inout R) -> PracticeTarget {
        for _ in 0..<5 {
            let target = PracticeTarget(make(source, using: &rng))
            if target.text != previous || source == .myCallsign { return target }
        }
        return PracticeTarget(make(source, using: &rng))
    }

    public func next(_ source: PracticeSource, avoiding previous: String? = nil) -> PracticeTarget {
        var rng = SystemRandomNumberGenerator()
        return next(source, avoiding: previous, using: &rng)
    }

    /// The callsign, or nothing when it isn't set (the app then asks for one). QSO phrases
    /// fall back to a placeholder.
    private var call: String { myCallsign.trimmingCharacters(in: .whitespaces).uppercased() }
    private var callForPhrases: String { call.isEmpty ? "M0ABC" : call }

    private func make<R: RandomNumberGenerator>(_ source: PracticeSource, using rng: inout R) -> String {
        switch source {
        case .myCallsign:
            return call
        case .callsigns:
            return Self.randomCallsign(using: &rng)
        case .words:
            return Self.words.randomElement(using: &rng)!
        case .exchanges:
            let phrase = Self.exchanges.randomElement(using: &rng)!
            return phrase
                .replacingOccurrences(of: "{CALL}", with: callForPhrases)
                .replacingOccurrences(of: "{OTHER}", with: Self.randomCallsign(using: &rng))
                .replacingOccurrences(of: "{RST}", with: ["599", "579", "559", "449", "5NN"].randomElement(using: &rng)!)
        }
    }

    /// A plausible callsign: prefix, figure, then one to three letters, sometimes /P.
    public static func randomCallsign<R: RandomNumberGenerator>(using rng: inout R) -> String {
        let prefixes = ["G", "G", "G", "M", "M", "2E", "GM", "GW", "GI", "EI", "F", "DL", "DK", "ON", "PA",
                        "EA", "I", "OH", "SM", "LA", "OZ", "SP", "OK", "HA", "S5", "9A", "K", "W", "N",
                        "AA", "VE", "VK", "ZL", "JA", "ZS"]
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        let prefix = prefixes.randomElement(using: &rng)!
        let figure = Int.random(in: 0...9, using: &rng)
        let length = [1, 2, 2, 3, 3, 3, 3].randomElement(using: &rng)!
        let suffix = String((0..<length).map { _ in letters.randomElement(using: &rng)! })
        let portable = Int.random(in: 0..<10, using: &rng) == 0 ? "/P" : ""
        return "\(prefix)\(figure)\(suffix)\(portable)"
    }

    public static let words = [
        "THE", "AND", "NAME", "RIG", "ANT", "POWER", "HERE", "THERE", "GOOD", "VERY", "NICE", "SIGNAL",
        "STRONG", "WEAK", "FADING", "NOISE", "BAND", "OPEN", "CONDX", "QSB", "QRM", "QRN", "WEATHER",
        "SUNNY", "RAIN", "CLOUDY", "COLD", "WARM", "WIND", "TODAY", "MORNING", "EVENING", "NIGHT",
        "CALL", "THANKS", "AGAIN", "HOPE", "MEET", "SOON", "BEST", "WISHES", "ABOUT", "WORK", "HOME",
        "RADIO", "KEY", "PADDLE", "SPEED", "TONE", "COPY", "SOLID", "LOUD", "CLEAR", "DIPOLE", "VERTICAL",
        "BEAM", "WIRE", "TOWER", "METRES", "WATTS", "QRP", "CONTEST", "LOG", "CARD", "QSL", "BUREAU",
        "DIRECT", "SUMMIT", "PORTABLE", "FIELD", "CLUB", "MEMBER", "LICENCE", "YEARS", "FIRST", "TIME",
        "LONDON", "MANCHESTER", "EDINBURGH", "CARDIFF", "BELFAST", "DUBLIN", "PARIS", "BERLIN",
        "QUICK", "BROWN", "FOX", "JUMPS", "OVER", "LAZY", "DOG", "MORSE", "CODE", "PRACTICE", "SEND",
        "RECEIVE", "LISTEN", "RHYTHM", "SPACING", "LETTER", "WORD", "NUMBER", "MINUTE", "HOUR",
    ]

    /// Typical ragchew and contest phrases. {CALL} is the operator, {OTHER} a random station.
    public static let exchanges = [
        "CQ CQ DE {CALL} {CALL} K",
        "CQ TEST {CALL}",
        "{OTHER} DE {CALL} K",
        "{OTHER} DE {CALL} <KN>",
        "GM OM TNX FER CALL",
        "GA ES TNX FER CALL",
        "UR RST {RST} {RST}",
        "UR {RST} {RST} BK",
        "NAME AL AL",
        "QTH LONDON LONDON",
        "RIG IC7300 PWR 100W",
        "ANT DIPOLE UP 10M",
        "WX SUNNY TEMP 15C",
        "HW CPY? <BK>",
        "TNX FER QSO 73 <SK>",
        "73 ES GUD DX",
        "QRZ? DE {CALL}",
        "R R TU {RST} 001",
        "5NN 14",
        "<BT> HR SIG RPT IS {RST} <BT>",
    ]
}

/// Spots the error signal in an attempt, including the way beginners often send it: eight dits
/// that break up into I, S, H or E.
public enum ErrorSignal {
    /// Dits needed, whether as one character or a run of dit-only characters.
    public static let minimumDits = 6

    public struct Found: Equatable, Sendable {
        /// Index in `sent` just after the error signal: where the attempt starts again.
        public var restartAt: Int
        /// True when the error signal is the burst of dits at the very end of what was sent.
        /// It may not be over yet (more dits can follow), so wait for a pause before restarting
        /// rather than counting the rest of the burst as a new attempt.
        public var atEnd: Bool
    }

    /// Finds the error signal in an attempt, or nil.
    ///
    /// The error signal is a burst of six or more dits sent without a word gap: one character
    /// ending in six or more dits (perhaps run straight on from a fumbled character), and/or
    /// dit-only characters (E I S H 5) that the dits broke up into. A burst of dit-only
    /// characters that is exactly what the target asks for at that point (HIS, SHE) isn't one.
    public static func find(in sent: [DecodedCharacter], target: PracticeTarget) -> Found? {
        if let last = sent.indices.last {
            // Walk back over the burst of dits at the end.
            var start = last
            var dits = 0
            var i = last
            while i >= 0 {
                let character = sent[i]
                if let n = ditCount(character.text) {
                    dits += n
                    start = i
                } else {
                    // A fumbled character (*) or error signal (⌫) the dits ran on from: count
                    // its trailing dits, and the burst starts there.
                    if character.text == "*" || character.text == MorseCode.errorSignal {
                        dits += MorseCode.trailingDits(character.code)
                        start = i
                    }
                    break
                }
                // Stop at a word gap: the burst must be continuous.
                if i == 0 || (character.gapBefore ?? .infinity) >= Decoder.wordGapUnits { break }
                i -= 1
            }
            if dits >= minimumDits {
                let run = sent[start...].map(\.text)
                // Where that could be in the target: straight after what was sent before it, or,
                // if that went wrong, the same number of characters in.
                let next = AttemptProgress(target: target, sent: Array(sent[..<start])).next
                let isTarget = [next, start].compactMap { $0 }.contains { position in
                    let expected = target.tokens.dropFirst(position).prefix(run.count)
                    return expected.map(\.text).elementsEqual(run)
                        && !expected.dropFirst().contains(where: \.startsWord)
                }
                if !isTarget { return Found(restartAt: last + 1, atEnd: true) }
            }
        }
        // An error signal earlier on, followed by a fresh start without a pause.
        if let single = sent.lastIndex(where: { $0.text == MorseCode.errorSignal }) {
            return Found(restartAt: single + 1, atEnd: false)
        }
        return nil
    }

    /// The number of dits in a character made only of dits (E 1, I 2, S 3, H 4, 5 5), else nil.
    static func ditCount(_ text: String) -> Int? {
        guard text.count == 1, let code = MorseCode.characters[Character(text)],
              code.allSatisfy({ $0 == "." }) else { return nil }
        return code.count
    }
}

import Foundation
import Testing
@testable import OscillatorCore

/// Sent characters with the given gaps (units) before each; nil for the first.
private func sent(_ items: [(String, Double?)]) -> [DecodedCharacter] {
    var t = 0
    return items.map { text, gap in
        t += Int((gap ?? 0) * 100)
        defer { t += 300 }
        return DecodedCharacter(text: text, start: t, end: t + 300, gapBefore: gap)
    }
}

@Suite struct PracticeTargetTests {
    @Test func parsesWordsAndProsigns() {
        let target = PracticeTarget("cq de  g3ajm <ar>")
        #expect(target.tokens.map(\.text) == ["C", "Q", "D", "E", "G", "3", "A", "J", "M", "A\u{0305}R\u{0305}"])
        #expect(target.tokens.map(\.startsWord) == [false, false, true, false, true, false, false, false, false, true])
        #expect(target.text == "CQ DE G3AJM A\u{0305}R\u{0305}")
    }

    @Test func randomCallsignsLookRight() {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let call = PracticeGenerator.randomCallsign(using: &rng)
            #expect(call.range(of: #"^[A-Z0-9]{1,2}[0-9][A-Z]{1,3}(/P)?$"#, options: .regularExpression) != nil, "\(call)")
        }
    }

    @Test func everyBuiltInPhraseIsSendable() {
        let generator = PracticeGenerator(myCallsign: "G3AJM")
        for source in PracticeSource.allCases {
            for _ in 0..<30 { #expect(!generator.next(source).isEmpty) }
        }
        for phrase in PracticeGenerator.exchanges + PracticeGenerator.words {
            let raw = phrase.replacingOccurrences(of: "{CALL}", with: "").replacingOccurrences(of: "{OTHER}", with: "")
                .replacingOccurrences(of: "{RST}", with: "")
            let letters = raw.filter { !$0.isWhitespace && $0 != "<" && $0 != ">" }
            let target = PracticeTarget(raw)
            #expect(target.tokens.map(\.text).joined().count >= letters.count - 4, "\(phrase)")
        }
    }
}

@Suite struct AttemptResultTests {
    let target = PracticeTarget("G3 AB")

    @Test func perfect() {
        let result = AttemptResult(target: target, sent: sent([("G", nil), ("3", 3), ("A", 7), ("B", 3)]), timing: MorseTiming(wpm: 20), rule: .standard)
        #expect(result.isCorrect)
        #expect(result.gaps == [nil, .good, .good, .good])
    }

    @Test func longLetterGapIsAllowedButFlagged() {
        let result = AttemptResult(target: target, sent: sent([("G", nil), ("3", 4.5), ("A", 7), ("B", 3)]), timing: MorseTiming(wpm: 20), rule: .standard)
        #expect(result.isCorrect)
        #expect(result.longGaps == 1)
    }

    @Test func unwantedAndMissingSpaces() {
        let result = AttemptResult(target: target, sent: sent([("G", nil), ("3", 5.4), ("A", 3), ("B", 3)]), timing: MorseTiming(wpm: 20), rule: .standard)
        #expect(!result.isCorrect)
        #expect(result.gaps == [nil, .unwantedSpace, .missingSpace, .good])
        #expect(result.spacingErrors == 2)
    }

    @Test func wrongCharacter() {
        let result = AttemptResult(target: target, sent: sent([("G", nil), ("3", 3), ("N", 7), ("B", 3)]), timing: MorseTiming(wpm: 20), rule: .standard)
        #expect(result.characters == [.correct, .correct, .wrong("N"), .correct])
        #expect(result.characterErrors == 1)
    }

    @Test func missedCharacterDoesNotShiftTheRest() {
        let result = AttemptResult(target: target, sent: sent([("G", nil), ("A", 7), ("B", 3)]), timing: MorseTiming(wpm: 20), rule: .standard)
        #expect(result.characters == [.correct, .missing, .correct, .correct])
        #expect(result.gaps == [nil, nil, nil, .good])
    }

    @Test func extraCharacterIsCounted() {
        let result = AttemptResult(target: target, sent: sent([("G", nil), ("E", 3), ("3", 3), ("A", 7), ("B", 3)]), timing: MorseTiming(wpm: 20), rule: .standard)
        #expect(result.characters == [.correct, .correct, .correct, .correct])
        #expect(result.extra == ["E"])
        #expect(!result.isCorrect)
    }
}

@Suite struct DecodedCharacterTests {
    @Test func decoderKeepsCharactersWithTimes() {
        var decoder = Decoder(sampleRate: 1000, timing: MorseTiming(wpm: 12))
        decoder.add(Mark(start: 0, end: 300, element: .dah))
        decoder.add(Mark(start: 400, end: 500, element: .dit))
        decoder.add(Mark(start: 850, end: 950, element: .dit))
        decoder.update(now: 2000)
        #expect(decoder.characters == [
            DecodedCharacter(text: "N", code: "-.", start: 0, end: 500, gapBefore: nil),
            DecodedCharacter(text: "E", code: ".", start: 850, end: 950, gapBefore: 3.5),
        ])
    }
}

@Suite struct FarnsworthTests {
    @Test func spacingUnitFitsPARISAtTheEffectiveSpeed() {
        let t = MorseTiming(wpm: 18, effectiveWPM: 10)
        #expect(t.isFarnsworth)
        #expect(t.dit == 1.2 / 18)
        // PARIS takes 60 / 10 = 6 s: 31 character units plus 19 spacing units.
        #expect(abs(31 * t.unit + 19 * t.spacingUnit - 6.0) < 1e-9)
        #expect(t.letterGap == 3 * t.spacingUnit)
    }

    @Test func effectiveAtOrAboveCharacterSpeedIsPlain() {
        let t = MorseTiming(wpm: 15, effectiveWPM: 25)
        #expect(!t.isFarnsworth)
        #expect(t.spacingUnit == t.unit)
    }

    @Test func decoderMeasuresGapsInSpacingUnits() {
        // 12/6 WPM at 1 kHz: a dit is 100 samples, a spacing unit about 363.
        let timing = MorseTiming(wpm: 12, effectiveWPM: 6)
        let spacing = timing.spacingUnit * 1000
        var decoder = Decoder(sampleRate: 1000, timing: timing)
        decoder.add(Mark(start: 0, end: 100, element: .dit))
        // A 3-spacing-unit gap: a letter gap, not a word space, though it's ~11 dits long.
        let start = 100 + Int(3 * spacing)
        decoder.add(Mark(start: start, end: start + 300, element: .dah))
        decoder.update(now: start + 300 + Int(8 * spacing))
        #expect(decoder.text == "ET ")
        #expect(abs((decoder.characters[1].gapBefore ?? 0) - 3) < 0.01)
    }

    @Test func autospaceHoldsToTheFarnsworthLetterGap() {
        let timing = MorseTiming(wpm: 12, effectiveWPM: 6)
        var keyer = Keyer(sampleRate: 1000, settings: .init(mode: .iambicA, timing: timing, autospace: true))
        var marks: [Mark] = []
        for (dit, n) in [(true, 50), (false, 300), (true, 50), (false, 3000)] {
            for _ in 0..<n { if let m = keyer.tick(dit: dit, dah: false).mark { marks.append(m) } }
        }
        #expect(marks.count == 2)
        #expect(marks[1].start - marks[0].end == Int((timing.letterGap * 1000).rounded()))
    }
}

@Suite struct ErrorSignalTests {
    @Test func sixOrMoreDitsIsTheErrorSignal() {
        #expect(MorseCode.decode("........") == MorseCode.errorSignal)
        #expect(MorseCode.decode("......") == MorseCode.errorSignal)
        #expect(MorseCode.decode(".....") == "5")
        #expect(MorseCode.decode("....") == "H")
    }
}

@Suite struct ErrorRunTests {
    /// Characters with letter gaps (3) between them, or word gaps where `word` is set.
    private func chars(_ texts: [String], wordBefore: Set<Int> = []) -> [DecodedCharacter] {
        texts.enumerated().map { i, t in
            DecodedCharacter(text: t, start: i * 1000, end: i * 1000 + 500,
                             gapBefore: i == 0 ? nil : (wordBefore.contains(i) ? 7 : 3))
        }
    }

    @Test func eightCleanDits() {
        let target = PracticeTarget("DOG")
        #expect(ErrorSignal.find(in: chars(["D", MorseCode.errorSignal]), target: target)?.restartAt == 2)
    }

    @Test func ditsBrokenIntoLetters() {
        let target = PracticeTarget("DOG")
        #expect(ErrorSignal.find(in: chars(["D", "O", "S", "I", "E"]), target: target)?.restartAt == 5)
        #expect(ErrorSignal.find(in: chars(["D", "H", "I"]), target: target)?.restartAt == 3)
        #expect(ErrorSignal.find(in: chars(["D", "S", "I"]), target: target)?.restartAt == nil) // only 5 dits
    }

    @Test func realWordsMadeOfDitsAreNotErrors() {
        #expect(ErrorSignal.find(in: chars(["H", "I", "S"]), target: PracticeTarget("HIS"))?.restartAt == nil)
        #expect(ErrorSignal.find(in: chars(["S", "H", "E"]), target: PracticeTarget("SHE"))?.restartAt == nil)
        #expect(ErrorSignal.find(in: chars(["7", "3", "E", "S"]), target: PracticeTarget("73 ES"))?.restartAt == nil)
        // ...but the same dits where the target doesn't have them are.
        #expect(ErrorSignal.find(in: chars(["H", "I", "S", "S"]), target: PracticeTarget("HIS"))?.restartAt == 4)
    }

    @Test func aWordGapSplitsTheRun() {
        let target = PracticeTarget("DOG")
        #expect(ErrorSignal.find(in: chars(["S", "S"], wordBefore: [1]), target: target)?.restartAt == nil)
    }
}

@Suite struct ErrorRunOnTests {
    @Test func ditsRunOnFromAFumbledCharacter() {
        // "--." then eight dits with no letter gap: one long character.
        #expect(MorseCode.decode("--.........") == MorseCode.errorSignal)
        #expect(MorseCode.decode("-....") == "6") // a real character ending in four dits
        let target = PracticeTarget("DOG")
        let run = [
            DecodedCharacter(text: "D", code: "-..", start: 0, end: 500, gapBefore: nil),
            DecodedCharacter(text: "*", code: "---....", start: 1000, end: 1500, gapBefore: 3),
            DecodedCharacter(text: "I", code: "..", start: 2000, end: 2300, gapBefore: 3),
        ]
        #expect(ErrorSignal.find(in: run, target: target)?.restartAt == 3)
    }

    @Test func realKeyerAndDecoderEndToEnd() {
        let rate = 1000.0
        let timing = MorseTiming(wpm: 12)
        var keyer = Keyer(sampleRate: rate, settings: .init(mode: .iambicB, timing: timing))
        var decoder = Decoder(sampleRate: rate, timing: timing)
        // A dah, then the dit paddle held straight away for ten dits.
        for (dit, dah, n) in [(false, true, 50), (false, false, 300), (true, false, 1900), (false, false, 1000)] {
            for _ in 0..<n {
                let out = keyer.tick(dit: dit, dah: dah)
                if let m = out.mark { decoder.add(m) }
                decoder.update(now: keyer.clock, keyDown: out.keyDown && out.mark == nil)
            }
        }
        #expect(decoder.characters.last?.text == MorseCode.errorSignal)
        #expect(ErrorSignal.find(in: decoder.characters, target: PracticeTarget("DOG"))?.restartAt == decoder.characters.count)
    }
}

@Suite struct ErrorBurstTests {
    @Test func theWholeBurstIsSwallowed() {
        // S H then E E: the restart waits for the end, and covers all of it.
        let target = PracticeTarget("DOG")
        var t = 0
        let chars = ["D", "S", "H", "E", "E"].enumerated().map { i, text in
            defer { t += 1000 }
            return DecodedCharacter(text: text, start: t, end: t + 500, gapBefore: i == 0 ? nil : 3)
        }
        #expect(ErrorSignal.find(in: Array(chars.prefix(3)), target: target) == .init(restartAt: 3, atEnd: true))
        #expect(ErrorSignal.find(in: chars, target: target) == .init(restartAt: 5, atEnd: true))
    }

    @Test func ditsAfterACleanErrorSignalJoinTheBurst() {
        let target = PracticeTarget("DOG")
        let chars = [
            DecodedCharacter(text: "D", code: "-..", start: 0, end: 500, gapBefore: nil),
            DecodedCharacter(text: MorseCode.errorSignal, code: "........", start: 1000, end: 2500, gapBefore: 3),
            DecodedCharacter(text: "E", code: ".", start: 2800, end: 2900, gapBefore: 2.5),
        ]
        #expect(ErrorSignal.find(in: chars, target: target) == .init(restartAt: 3, atEnd: true))
    }

    @Test func aFreshStartAfterTheErrorSignalIsKept() {
        let target = PracticeTarget("DOG")
        let chars = [
            DecodedCharacter(text: MorseCode.errorSignal, code: "........", start: 0, end: 1500, gapBefore: nil),
            DecodedCharacter(text: "D", code: "-..", start: 2000, end: 2500, gapBefore: 3),
        ]
        #expect(ErrorSignal.find(in: chars, target: target) == .init(restartAt: 1, atEnd: false))
    }
}

@Suite struct StatisticsTests {
    private let timing = MorseTiming(wpm: 12) // a unit is 100 samples at 1 kHz

    /// Characters with the given codes, laid out with the given gaps (spacing units).
    private func sent(_ items: [(String, String, Double?)]) -> [DecodedCharacter] {
        var t = 0
        return items.map { text, code, gap in
            t += Int((gap ?? 0) * 100)
            let length = (code.reduce(0) { $0 + ($1 == "-" ? 3 : 1) } + code.count - 1) * 100
            defer { t += length }
            return DecodedCharacter(text: text, code: code, start: t, end: t + length, gapBefore: gap)
        }
    }

    @Test func perfectSpacingIsTheCharacterSpeed() {
        let s = sent([("A", ".-", nil), ("B", "-...", 3)])
        let wpm = PracticeStats.effectiveWPM(sent: s, wordStarts: [], timing: timing, sampleRate: 1000)
        #expect(abs((wpm ?? 0) - 12) < 1e-9)
    }

    @Test func longGapsLowerTheEffectiveSpeed() {
        // Characters 5 + 9 units; a 4.5-unit letter gap instead of 3 takes 18.5 units for 17.
        let s = sent([("A", ".-", nil), ("B", "-...", 4.5)])
        let wpm = PracticeStats.effectiveWPM(sent: s, wordStarts: [], timing: timing, sampleRate: 1000)
        #expect(abs((wpm ?? 0) - 12 * 17.0 / 18.5) < 1e-9)
    }

    @Test func wordSpacesCountAsSevenUnits() {
        let s = sent([("A", ".-", nil), ("B", "-...", 7)])
        let wpm = PracticeStats.effectiveWPM(sent: s, wordStarts: [1], timing: timing, sampleRate: 1000)
        #expect(abs((wpm ?? 0) - 12) < 1e-9)
    }

    @Test func stoppingToThinkDoesntCount() {
        var s = sent([("A", ".-", nil), ("B", "-...", 40), ("C", "-.-.", 3)])
        s[1].gapBefore = nil // too long to measure
        let wpm = PracticeStats.effectiveWPM(sent: s, wordStarts: [1], timing: timing, sampleRate: 1000)
        #expect(abs((wpm ?? 0) - 12) < 1e-9)
    }

    @Test func recordsAccuracySpacingAndMisses() {
        var stats = PracticeStats()
        let target = PracticeTarget("AB C")
        let good = sent([("A", ".-", nil), ("B", "-...", 3), ("C", "-.-.", 7)])
        stats.record(target: target, result: AttemptResult(target: target, sent: good, timing: timing, rule: .standard), sent: good,
                     timing: timing, sampleRate: 1000)
        let bad = sent([("A", ".-", nil), ("D", "-..", 4.5), ("C", "-.-.", 4)])
        stats.record(target: target, result: AttemptResult(target: target, sent: bad, timing: timing, rule: .standard), sent: bad,
                     timing: timing, sampleRate: 1000)
        #expect(stats.attempts == 2)
        #expect(stats.correct == 1)
        #expect(stats.bestStreak == 1 && stats.streak == 0)
        #expect(stats.characters == 6 && stats.characterErrors == 1)
        #expect(stats.missed == ["B": 1])
        #expect(stats.letterGaps == [3, 4.5])
        #expect(stats.longLetterGaps == 1)
        #expect(stats.missingSpaces == 1)
        #expect(stats.averageLetterGap == 3.75)
        #expect(stats.history.map(\.correct) == [true, false])
    }
}

@Suite struct RecentSpeedTests {
    @Test func onlyAttemptsAtTheCurrentSettingsCount() {
        var stats = PracticeStats()
        let target = PracticeTarget("AB")
        func send(_ timing: MorseTiming, gap: Double) {
            let unit = timing.unit * 1000
            let a = DecodedCharacter(text: "A", code: ".-", start: 0, end: Int(5 * unit), gapBefore: nil)
            let bStart = Int((5 + gap) * unit)
            let b = DecodedCharacter(text: "B", code: "-...", start: bStart, end: bStart + Int(9 * unit), gapBefore: gap)
            stats.record(target: target, result: AttemptResult(target: target, sent: [a, b], timing: timing, rule: .standard), sent: [a, b],
                         timing: timing, sampleRate: 1000)
        }
        let slow = MorseTiming(wpm: 12), fast = MorseTiming(wpm: 20)
        send(slow, gap: 3)
        send(fast, gap: 3)
        send(fast, gap: 3)
        let recent = stats.recentEffectiveWPM(at: fast)
        #expect(recent?.attempts == 2)
        #expect(abs((recent?.wpm ?? 0) - 20) < 0.1)
        #expect(stats.recentEffectiveWPM(at: MorseTiming(wpm: 30)) == nil)
    }
}

@Suite struct AttemptEndTests {
    let timing = MorseTiming(wpm: 20)
    var wordGap: Double { Decoder.wordGapUnits * timing.spacingUnit }

    private func pause(_ target: String, _ characters: String) -> Double? {
        PracticeTarget(target).endPause(after: sent(characters.map { (String($0), 3) }), timing: timing)
    }

    @Test func endsAtAWordGapOnceEverythingIsSent() {
        #expect(pause("TEMP 15C", "TEMP15C") == wordGap)
    }

    /// M sent as T T makes up the count before the last character is sent.
    @Test func brokenUpCharactersDontEndItEarly() {
        let standardWordGap = timing.wordGap
        #expect(pause("TEMP 15C", "TETTP15")! > standardWordGap)
        #expect(pause("TEMP 15C", "TETTP15N")! > standardWordGap)
        // Once the last character is right, there's nothing more to wait for.
        #expect(pause("TEMP 15C", "TETTP15C") == standardWordGap * 5 / 7)
    }

    /// Right so far: wait for the rest, however long that takes.
    @Test func stoppingShortNeverEndsItWhenItsRight() {
        #expect(pause("TEMP 15C", "T") == nil)
        #expect(pause("TEMP 15C", "TEMP") == nil)
        #expect(pause("TEMP 15C", "TEN") != nil)
    }

    @Test func farnsworthStretchesThePause() {
        let slow = MorseTiming(wpm: 25, effectiveWPM: 12)
        #expect(PracticeTarget("TEMP").endPause(after: sent([("E", nil)]), timing: slow)! > slow.wordGap)
    }
}

@Suite struct WordGapTests {
    /// 25/12: a spacing unit is about 3.9 dits, so 5 dits is 1.3 units.
    let farnsworth = MorseTiming(wpm: 25, effectiveWPM: 12)
    let target = PracticeTarget("WX FB")

    private func result(_ x: Double, _ word: Double, _ b: Double, _ timing: MorseTiming) -> AttemptResult {
        AttemptResult(target: target, sent: sent([("W", nil), ("X", x), ("F", word), ("B", b)]), timing: timing, rule: .standard)
    }

    @Test func quickWordGapPassesWhenItStandsOut() {
        let quick = result(0.9, 2, 1, farnsworth)
        #expect(quick.isCorrect)
        #expect(quick.gaps == [nil, .good, .quickWord, .good])
        #expect(quick.quickWordGaps == 1)
        #expect(quick.problems(in: target) == nil)
        #expect(quick.wordStarts == [2])
    }

    @Test func wordGapLikeTheLetterGapsFails() {
        #expect(result(1.5, 2, 1.5, farnsworth).gaps[2] == .missingSpace)
        #expect(result(3, 4, 3, farnsworth).gaps[2] == .missingSpace)
        #expect(result(3, 4.5, 3, farnsworth).gaps[2] == .quickWord)
    }

    /// Letters run tightly together don't make a tiny word gap a word gap.
    @Test func neverShorterThanANormalWordGap() {
        #expect(result(0.55, 1.2, 0.55, farnsworth).gaps[2] == .missingSpace)
    }

    @Test func fullLengthWordGapIsAlwaysGood() {
        #expect(result(4.5, 5, 4.5, farnsworth).gaps[2] == .good)
    }

    @Test func withoutFarnsworthTheRuleIsUnchanged() {
        #expect(result(2.2, 4.9, 2.2, MorseTiming(wpm: 25)).gaps[2] == .missingSpace)
    }

    /// Ten characters or more may have one spacing slip, still reported; a second fails.
    @Test func longPhrasesAllowASlip() {
        let target = PracticeTarget("WX SUNNY TEMP")
        func attempt(_ gaps: [Double?]) -> AttemptResult {
            AttemptResult(target: target, sent: sent(Array(zip("WXSUNNYTEMP".map(String.init), gaps))),
                          timing: MorseTiming(wpm: 20), rule: .standard)
        }
        let slip = attempt([nil, 3, 7, 3, 3, 3, 3, 7, 3, 6, 3])
        #expect(slip.isCorrect)
        #expect(slip.problems(in: target) == "Letter gap too long after TE")
        #expect(!attempt([nil, 3, 7, 3, 3, 3, 3, 3, 3, 6, 3]).isCorrect)
        #expect(!result(3, 3, 3, MorseTiming(wpm: 20)).isCorrect)
    }

    @Test func saysWhichGapWasWrong() {
        let plain = MorseTiming(wpm: 20)
        #expect(result(3, 3, 3, plain).problems(in: target) == "Word gap too short after WX")
        #expect(result(3, 7, 6, plain).problems(in: target) == "Letter gap too long after F")
        #expect(result(6, 3, 6, plain).problems(in: target) == "2 gaps too long, 1 too short")
        let wrong = AttemptResult(target: target, sent: sent([("W", nil), ("N", 3), ("F", 3), ("B", 3)]), timing: plain, rule: .standard)
        #expect(wrong.problems(in: target) == "1 character wrong, 1 gap too short")
        let copied = sent([("W", nil), ("X", 0.9), ("F", 2), ("N", 1)])
        #expect(AttemptResult(target: target, sent: copied, timing: farnsworth, rule: .standard).copied(copied) == "WX FN")
    }
}

@Suite struct SpacingRuleTests {
    let timing = MorseTiming(wpm: 25, effectiveWPM: 12)
    let target = PracticeTarget("WX FB")

    private func result(_ gaps: [Double], _ rule: SpacingRule, _ text: String = "WXFB") -> AttemptResult {
        AttemptResult(target: target, sent: sent(Array(zip(text.map(String.init), [nil] + gaps.map(Optional.init)))),
                      timing: timing, rule: rule)
    }

    @Test func relaxedNeverFailsOnSpacing() {
        let messy = result([6, 1, 8], .relaxed)
        #expect(messy.isCorrect)
        #expect(messy.spacingScore == 0)
        #expect(messy.problems(in: target) == "2 gaps too long, 1 too short")
        #expect(!result([6, 1, 8], .standard).isCorrect)
    }

    @Test func relaxedStillNeedsTheCharacters() {
        let wrong = result([6, 1, 3], .relaxed, "WXFN")
        #expect(!wrong.isCorrect)
        #expect(wrong.problems(in: target) == "1 character wrong")
    }

    @Test func quickWordGapPassesStandardButNotStrict() {
        #expect(result([1, 3, 1], .standard).isCorrect)
        #expect(!result([1, 3, 1], .strict).isCorrect)
        #expect(result([3, 5, 4.5], .strict).isCorrect)
    }

    @Test func scoreCountsHalfForGapsThatAreNearlyRight() {
        #expect(result([3, 7, 3], .relaxed).spacingScore == 1)
        #expect(result([4.5, 7, 1], .relaxed).spacingScore == 2.5 / 3)
        let single = PracticeTarget("K")
        #expect(AttemptResult(target: single, sent: sent([("K", nil)]), timing: timing, rule: .relaxed).spacingScore == nil)
    }
}

@Suite struct AttemptProgressTests {
    let timing = MorseTiming(wpm: 20)
    let target = PracticeTarget("TNX FER QSO 73 <SK>")

    /// "TNX FER" as characters with perfect spacing; "SK" is the prosign.
    private func send(_ text: String) -> [DecodedCharacter] {
        var items: [(String, Double?)] = []
        for word in text.split(separator: " ") {
            for (i, c) in (word == "SK" ? ["S\u{0305}K\u{0305}"] : word.map(String.init)).enumerated() {
                items.append((c, items.isEmpty ? nil : i == 0 ? 7 : 3))
            }
        }
        return sent(items)
    }
    private func progress(_ text: String) -> AttemptProgress { AttemptProgress(target: target, sent: send(text)) }
    /// The marks as text: + right, - wrong, . not sent.
    private func marks(_ text: String) -> String {
        progress(text).marks.map { $0.map { $0 ? "+" : "-" } ?? "." }.joined()
    }
    private func hint(_ text: String) -> String? {
        AttemptResult(target: target, sent: send(text), timing: timing, rule: .relaxed).hint(for: target)
    }

    @Test func eachCharacterIsMarkedAsItIsSent() {
        #expect(marks("") == "............")
        #expect(marks("TN") == "++..........")
        #expect(marks("TNX L") == "+++-........")
        #expect(marks("TNX LE") == "+++-+.......")
        #expect(marks("TNX LER QSO 73 SK") == "+++-++++++++")
    }

    /// F as I N, a stray E, or a missed N: the rest is still marked right.
    @Test func oneMistakeDoesntSpoilTheRest() {
        #expect(marks("TNX INER QSO") == "+++-+++++...")
        #expect(marks("TNX EFER QSO") == "+++-+++++...")
        #expect(marks("TX FER") == "+-++++......")
        #expect(marks("TNX FER QSO 73 SK E") == "+++++++++++-")
    }

    @Test func knowsWhatComesNextAndWhenItsFinished() {
        #expect(progress("").next == 0 && progress("").isRight)
        #expect(progress("TNX").next == 3 && progress("TNX").isRight && !progress("TNX").isComplete)
        #expect(progress("TNM").next == 3 && !progress("TNM").isRight)
        #expect(progress("TNX INER").next == 6)
        #expect(progress("TNX FER QSO 73 SK").next == nil && progress("TNX FER QSO 73 SK").isComplete)
        #expect(progress("TNX LER QSO 73 SK").isComplete)
        #expect(!progress("TNX FER QSO 73 E").isComplete)
    }

    @Test func hintsNameOneThing() {
        #expect(hint("TNX FER QSO 73 SK") == nil)
        #expect(hint("TNX LER QSO 73 SK") == "Watch the F")
        #expect(hint("TNX LER QSE 73 SK") == nil)
        #expect(hint("TNX FERE QSO 73 SK") == "One letter too many")
        let wx = PracticeTarget("WX FB")
        let s = sent([("W", nil), ("X", 3), ("F", 3), ("B", 3)])
        #expect(AttemptResult(target: wx, sent: s, timing: timing, rule: .strict).hint(for: wx) == "Word gap too short after WX")
        let mixed = sent([("W", nil), ("X", 6), ("F", 3), ("B", 3)])
        #expect(AttemptResult(target: wx, sent: mixed, timing: timing, rule: .strict).hint(for: wx) == "Letter gaps long, word gaps short")
    }

    /// Spacing is reported whatever the rule, even when it doesn't count.
    @Test func spacingIsReportedWhenRelaxed() {
        let wx = PracticeTarget("WX FB")
        func comment(_ gaps: [Double?]) -> String? {
            let result = AttemptResult(target: wx, sent: sent(Array(zip(["W", "X", "F", "B"], gaps))), timing: timing, rule: .relaxed)
            #expect(result.isCorrect)
            return result.spacingComment(in: wx)
        }
        #expect(comment([nil, 3, 7, 3]) == nil)
        #expect(comment([nil, 3, 7, 6]) == "Letter gap too long after F")
        #expect(comment([nil, 6, 7, 6]) == "Letter gaps too long")
        #expect(comment([nil, 3, 10, 3]) == "Word gap too long after WX")
        #expect(comment([nil, 6, 10, 3]) == "Letter gaps long, word gaps long")
    }

    /// A word gap that drags is worth saying, but never a mistake; a real stop isn't even that.
    @Test func longWordGaps() {
        let wx = PracticeTarget("WX FB GL")
        func result(_ first: Double?, _ second: Double?) -> AttemptResult {
            AttemptResult(target: wx, sent: sent(Array(zip(["W", "X", "F", "B", "G", "L"], [nil, 3, first, 3, second, 3]))),
                          timing: timing, rule: .strict)
        }
        #expect(result(10, 7).isCorrect && result(10, 7).gaps[2] == .longWord)
        #expect(result(9, 7).gaps[2] == .good)
        #expect(result(10, 11).spacingComment(in: wx) == "Word gaps too long")
        #expect(result(10, 3).spacingComment(in: wx) == "Word gaps uneven")
        var stopped = sent([("W", nil), ("X", 3), ("F", 30), ("B", 3)])
        stopped[2].gapBefore = nil
        #expect(AttemptResult(target: PracticeTarget("WX FB"), sent: stopped, timing: timing, rule: .strict).gaps[2] == .good)
    }

    @Test func gapsCanBeJudgedWhileSending() {
        let wx = PracticeTarget("WX FB")
        let units = AttemptProgress(target: wx, sent: sent([("W", nil), ("X", 3), ("F", 3)])).gapUnits
        #expect(AttemptResult.gapStatuses(units: units, target: wx, timing: timing, rule: .relaxed) == [nil, .good, .missingSpace, nil])
    }

    /// An earlier character that broke up doesn't make the target's own dits look like an error.
    @Test func ditsTheTargetAsksForAfterAMistake() {
        let target = PracticeTarget("TU 559 001")
        #expect(ErrorSignal.find(in: send("ETU 55"), target: target) == nil)
        #expect(ErrorSignal.find(in: send("TU 555"), target: target) != nil)
    }
}

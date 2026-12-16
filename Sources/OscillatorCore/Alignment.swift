import Foundation

/// Lines up what was sent with the target, by least edit cost, so one missed or extra character
/// doesn't throw everything after it out.
struct Alignment {
    // Getting one character wrong is slightly likelier than missing one and sending another extra.
    private static let wrong = 1000
    private static let missingOrExtra = 1010

    private let target: [String]
    private let sent: [String]
    private let characters: [DecodedCharacter]
    /// cost[i][j]: the first `i` target characters against the first `j` sent.
    private let cost: [[Int]]

    init(target: PracticeTarget, sent: [DecodedCharacter]) {
        let t = target.tokens.map(\.text), s = sent.map(\.text)
        self.target = t
        self.sent = s
        characters = sent
        var d = Array(repeating: Array(repeating: 0, count: s.count + 1), count: t.count + 1)
        for j in 0...s.count { d[0][j] = j * Self.missingOrExtra }
        for i in 0..<t.count {
            d[i + 1][0] = d[i][0] + Self.missingOrExtra
            for j in 0..<s.count {
                d[i + 1][j + 1] = min(d[i][j] + (t[i] == s[j] ? 0 : Self.wrong),
                                      d[i][j + 1] + Self.missingOrExtra, d[i + 1][j] + Self.missingOrExtra)
            }
        }
        cost = d
    }

    /// Which sent character each target character lines up with. While still sending, `reached` is
    /// how much of the target to line up.
    func match(reached: Int? = nil) -> [Int?] {
        var matched = [Int?](repeating: nil, count: target.count)
        var i = reached ?? target.count, j = sent.count
        while i > 0 && j > 0 {
            if cost[i][j] == cost[i - 1][j - 1] + (target[i - 1] == sent[j - 1] ? 0 : Self.wrong) {
                matched[i - 1] = j - 1
                i -= 1; j -= 1
            } else if cost[i][j] == cost[i - 1][j] + Self.missingOrExtra {
                i -= 1
            } else {
                j -= 1
            }
        }
        return matched
    }

    /// The gap before each target character in spacing units. Nil for the first, or when it can't
    /// be judged because a neighbour was missing or extra characters came between.
    func gapUnits(_ matched: [Int?]) -> [Double?] {
        matched.indices.map { k in
            guard k > 0, let j = matched[k], let previous = matched[k - 1], j == previous + 1 else { return nil }
            return characters[j].gapBefore
                ?? (characters[j].start > characters[previous].end ? Decoder.longestMeasuredGap + 1 : nil)
        }
    }

    /// While sending: how far into the target what's been sent gets.
    var progress: AttemptProgress {
        let m = sent.count
        var reached = 0
        for i in 0...target.count where cost[i][m] < cost[reached][m] { reached = i }

        let matched = match(reached: reached)
        var marks: [Bool?] = target.indices.map { i in
            i < reached ? matched[i].map { sent[$0] == target[i] } ?? false : nil
        }
        // A stray extra character has no place of its own in the target, so the character after it
        // is marked wrong, or at the end the one before.
        let used = Set(matched.compactMap { $0 })
        for extra in sent.indices where !used.contains(extra) {
            let beside = matched.indices.filter { matched[$0] != nil }
            if let i = beside.first(where: { matched[$0]! > extra }) ?? beside.last { marks[i] = false }
        }

        let lastIsRight = reached > 0 && matched[reached - 1] == m - 1 && target[reached - 1] == sent[m - 1]
        return AttemptProgress(next: reached < target.count ? reached : nil,
                               isComplete: reached == target.count && lastIsRight,
                               isRight: cost[reached][m] == 0, marks: marks, gapUnits: gapUnits(matched))
    }
}

/// How far through the target an attempt has got.
public struct AttemptProgress: Equatable, Sendable {
    /// The target character to send next, or nil at the end.
    public var next: Int?
    /// The last character has been sent, correctly.
    public var isComplete: Bool
    /// Everything so far is right.
    public var isRight: Bool
    /// One per target character: true if it was sent right, false if wrong or left out, nil if
    /// it hasn't been sent.
    public var marks: [Bool?]
    /// The gap sent before each target character, in spacing units, where there is one to judge.
    public var gapUnits: [Double?]

    public init(target: PracticeTarget, sent: [DecodedCharacter]) {
        self = Alignment(target: target, sent: sent).progress
    }

    init(next: Int?, isComplete: Bool, isRight: Bool, marks: [Bool?], gapUnits: [Double?]) {
        self.next = next
        self.isComplete = isComplete
        self.isRight = isRight
        self.marks = marks
        self.gapUnits = gapUnits
    }
}

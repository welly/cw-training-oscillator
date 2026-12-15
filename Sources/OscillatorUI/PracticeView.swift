import OscillatorCore
import SwiftUI

/// The target to send, marked up as you send it: each character green or red, and under each
/// gap a bar for how the spacing went.
struct PracticeView: View {
    @Environment(OscillatorModel.self) private var model

    var body: some View {
        if model.target.isEmpty {
            VStack(spacing: 8) {
                Text("Set your callsign to practise it.")
                    .foregroundStyle(.secondary)
                OpenSettingsButton()
            }
            .frame(maxWidth: .infinity, minHeight: 80)
        } else {
            practice
        }
    }

    private var practice: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Long QSO phrases step down in size to fit (on an iPhone especially).
            ViewThatFits(in: .horizontal) {
                ForEach([28.0, 22, 18, 15], id: \.self) { size in
                    TargetLine(target: model.target, characters: characterStatuses, gaps: gapStatuses,
                               gapUnits: gapUnits, next: next,
                               fontSize: size)
                }
            }
                .frame(maxWidth: .infinity, alignment: .center)
                .frame(minHeight: 44)
            // Always two lines tall, so the card doesn't change height as results come and go.
            ZStack {
                VStack(spacing: 2) {
                    Text("X").font(.system(.callout, design: .monospaced).weight(.semibold))
                    Text("X")
                }
                .hidden()
                summary
            }
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .padding(.vertical, 4)
    }

    /// The character to send next, underlined. After a wrong attempt that's the first one again
    /// straight away, with the marking still showing: you can send as soon as you like. After a
    /// correct one a new target is on its way, so nothing is.
    private var next: Int? {
        guard let result = model.result else { return model.attemptSent.count }
        return result.isCorrect ? nil : 0
    }

    // MARK: Statuses: the finished result, or a live position-by-position view while sending.

    private var characterStatuses: [AttemptResult.CharacterStatus?] {
        if let result = model.result { return result.characters }
        let sent = model.attemptSent
        return model.target.tokens.indices.map { k in
            guard k < sent.count else { return nil }
            return sent[k].text == model.target.tokens[k].text ? .correct : .wrong(sent[k].text)
        }
    }

    private var gapUnits: [Double?] {
        if let result = model.result { return result.gapUnits }
        let sent = model.attemptSent
        return model.target.tokens.indices.map { k in k > 0 && k < sent.count ? sent[k].gapBefore : nil }
    }

    private var gapStatuses: [AttemptResult.GapStatus?] {
        if let result = model.result { return result.gaps }
        return zip(model.target.tokens, gapUnits).map { token, units in
            units.map { AttemptResult.gapStatus(units: $0, startsWord: token.startsWord) }
        }
    }

    @ViewBuilder private var summary: some View {
        if let result = model.result {
            if result.isCorrect {
                HStack(spacing: 6) {
                    Label("Correct", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    if result.longGaps > 0 {
                        Text("· \(plural(result.longGaps, "long letter gap"))")
                            .foregroundStyle(.orange)
                    }
                    if model.streak > 1 {
                        Text("· \(model.streak) in a row")
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                // Short, because the target's colours already show where each mistake is.
                VStack(spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("Copied as")
                            .foregroundStyle(.secondary)
                        Text(model.resultText.isEmpty ? "nothing" : model.resultText)
                            .font(.system(.callout, design: .monospaced).weight(.semibold))
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(problems(result))
                            .foregroundStyle(.red)
                        Text("· send it again")
                            .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            }
        } else if model.attemptSent.isEmpty && model.restarted {
            Label("Starting again", systemImage: "arrow.counterclockwise")
                .foregroundStyle(.secondary)
        } else if model.attemptSent.isEmpty {
            Text("Send when you're ready")
                .foregroundStyle(.secondary)
        } else {
            // Characters that broke up can take the count past the end.
            Text("\(min(model.attemptSent.count, model.target.count)) of \(model.target.count)")
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    /// "3 characters and 4 spaces wrong".
    private func problems(_ result: AttemptResult) -> String {
        var parts: [String] = []
        if result.characterErrors > 0 { parts.append(plural(result.characterErrors, "character")) }
        if result.spacingErrors > 0 { parts.append(plural(result.spacingErrors, "space")) }
        return parts.joined(separator: " and ") + " wrong"
    }

    private func plural(_ n: Int, _ word: String) -> String { n == 1 ? "1 \(word)" : "\(n) \(word)s" }
}

private struct TargetLine: View {
    let target: PracticeTarget
    let characters: [AttemptResult.CharacterStatus?]
    let gaps: [AttemptResult.GapStatus?]
    let gapUnits: [Double?]
    /// The character to send next (underlined), or nil when a new target is on its way.
    let next: Int?
    var fontSize: CGFloat = 28

    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            ForEach(Array(target.tokens.enumerated()), id: \.offset) { k, token in
                if k > 0 {
                    GapMark(startsWord: token.startsWord, status: gaps[k], units: gapUnits[k], scale: fontSize / 28)
                }
                VStack(spacing: 3) {
                    Text(token.text)
                        .font(.system(size: fontSize, weight: .semibold, design: .monospaced))
                        .foregroundStyle(colour(characters[k]))
                    Rectangle()
                        .fill(k == next ? Color.accentColor : .clear)
                        .frame(height: 2)
                }
                .help(help(characters[k]))
            }
        }
        .fixedSize()
        .animation(.easeOut(duration: 0.15), value: characters)
    }

    private func colour(_ status: AttemptResult.CharacterStatus?) -> Color {
        switch status {
        case nil: .primary
        case .correct: .green
        case .wrong, .missing: .red
        }
    }

    private func help(_ status: AttemptResult.CharacterStatus?) -> String {
        switch status {
        case .wrong(let sent): "Copied as \(sent)"
        case .missing: "Not sent"
        default: ""
        }
    }
}

/// The space between two target characters, with a bar underneath once it's been sent:
/// green for the right kind of gap, orange for a long letter gap, red for an unwanted or
/// missing word space.
private struct GapMark: View {
    let startsWord: Bool
    let status: AttemptResult.GapStatus?
    let units: Double?
    var scale: CGFloat = 1

    var body: some View {
        VStack(spacing: 3) {
            Spacer(minLength: 0)
            Capsule()
                .fill(colour)
                .frame(height: 4)
                .padding(.horizontal, 2)
                .padding(.bottom, 2)
        }
        .frame(width: (startsWord ? 24 : 10) * scale)
        .help(units.map { String(format: "%.1f units", $0) } ?? "")
    }

    private var colour: Color {
        switch status {
        case nil: .clear
        case .good: .green.opacity(0.7)
        case .long: .orange
        case .unwantedSpace, .missingSpace: .red
        }
    }
}

/// Opens Settings: the Settings window on the Mac, the Settings sheet on iOS.
struct OpenSettingsButton: View {
    @Environment(OscillatorModel.self) private var model

    var body: some View {
        #if os(macOS)
        SettingsLink { Text("Open Settings…") }
        #else
        Button("Open Settings") { model.showingSettings = true }
        #endif
    }
}

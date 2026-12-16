import OscillatorCore
import SwiftUI

/// The target to send. Each character turns green or red as it's sent, and a gap that was off is
/// marked. One line below says what to do about it, and once it's all sent, how it went and what to
/// do next.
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
        VStack(spacing: 10) {
            // Long QSO phrases step down in size to fit (on an iPhone especially).
            ViewThatFits(in: .horizontal) {
                ForEach([28.0, 22, 18, 15], id: \.self) { size in
                    TargetLine(target: model.target, looks: looks, gapsOff: gapsOff, current: current, fontSize: size)
                }
            }
            .frame(minHeight: 44)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(model.target.text)
            // Always a line tall, so nothing moves as the message comes and goes.
            ZStack {
                Text("X").hidden()
                message
            }
            .font(.system(size: Platform.isMac ? 15 : 16))
            .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }

    private var looks: [TargetLine.Look] {
        guard let marks = model.progress?.marks else { return model.target.tokens.map { _ in .toSend } }
        // After a miss it's all to send again, from the start: only what went wrong stays marked.
        let again = model.result.map { !$0.isCorrect } ?? false
        return marks.map { $0.map { $0 ? (again ? .toSend : .right) : .wrong } ?? .toSend }
    }

    /// How each gap sent so far went.
    private var gaps: [AttemptResult.GapStatus?] {
        if let result = model.result { return result.gaps }
        guard let progress = model.progress else { return [] }
        return AttemptResult.gapStatuses(units: progress.gapUnits, target: model.target, timing: model.timing,
                                         rule: model.spacingRule)
    }

    /// The gaps to mark, as soon as the character after them is sent.
    private var gapsOff: Set<Int> {
        let gaps = gaps
        return Set(gaps.indices.filter { AttemptResult.isOff(gaps[$0]) })
    }

    /// While sending: what to do about the last gap that was off in this word or just before it.
    private var gapAdvice: String? {
        let gaps = gaps
        guard let last = gaps.lastIndex(where: { $0 != nil }) else { return nil }
        let wordStart = model.target.tokens[...last].lastIndex(where: \.startsWord) ?? 0
        switch gaps[wordStart...last].last(where: { AttemptResult.isOff($0) }) ?? nil {
        case .unwantedSpace: return "Keep the letters closer together"
        case .missingSpace: return "Leave a longer gap between words"
        case .longWord: return "Leave a shorter gap between words"
        default: return nil
        }
    }

    /// The character to send now. After a miss that's the first one again. After a correct attempt a new target is on its way, so nothing is.
    private var current: Int? {
        if let result = model.result { return result.isCorrect ? nil : 0 }
        return model.progress.map(\.next) ?? 0
    }

    // MARK: The line below

    @ViewBuilder private var message: some View {
        if let result = model.result, result.isCorrect {
            HStack(spacing: 8) {
                Label("Correct", systemImage: "checkmark.circle.fill")
                    .layoutPriority(1)
                    .fontWeight(.semibold)
                    .foregroundStyle(.green)
                if let comment = result.spacingComment(in: model.target) {
                    Text(comment)
                        .foregroundStyle(.secondary)
                } else if model.streak > 1 {
                    Text("\(model.streak) in a row")
                        .foregroundStyle(.secondary)
                }
            }
            .minimumScaleFactor(0.7)
        } else if model.isPaused, let current {
            Text("Carry on from the \(model.target.tokens[current].text)").fontWeight(.semibold)
        } else if !model.attemptSent.isEmpty {
            Text(gapAdvice ?? "")
                .foregroundStyle(.secondary)
        } else if model.restarted {
            Text("Starting again")
                .foregroundStyle(.secondary)
        } else if let result = model.result {
            // One note at most, however much went wrong: the marks already show where. Without room
            // for both, the instruction matters more.
            let instruction = Text("Send it again from the start").fontWeight(.semibold)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    instruction
                    if let hint = result.hint(for: model.target) {
                        Text(hint).foregroundStyle(.secondary)
                    }
                }
                instruction
            }
        } else {
            Text("Send when you're ready")
                .foregroundStyle(.secondary)
        }
    }
}

private struct TargetLine: View {
    enum Look {
        case toSend, right, wrong
    }

    @Environment(\.accessibilityDifferentiateWithoutColor) private var withoutColour
    let target: PracticeTarget
    let looks: [Look]
    let gapsOff: Set<Int>
    /// The character to send now. Those after it are grey.
    let current: Int?
    var fontSize: CGFloat = 28

    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            ForEach(Array(target.tokens.enumerated()), id: \.offset) { k, token in
                if k > 0 {
                    GapMark(isOff: gapsOff.contains(k))
                        .frame(width: (token.startsWord ? 24 : 10) * fontSize / 28)
                }
                Text(token.text)
                    .font(.system(size: fontSize, weight: .semibold, design: .monospaced))
                    .strikethrough(withoutColour && looks[k] == .wrong)
                    .foregroundStyle(colour(looks[k], isCurrent: k == current))
                    .padding(.bottom, 5)
            }
        }
        .fixedSize()
    }

    private func colour(_ look: Look, isCurrent: Bool) -> Color {
        switch look {
        case .toSend: isCurrent ? .primary : .secondary
        case .right: .green
        case .wrong: .red
        }
    }
}

/// The space between two target characters, marked if it was off.
private struct GapMark: View {
    let isOff: Bool

    var body: some View {
        Capsule()
            .fill(isOff ? Color.orange : .clear)
            .frame(height: 4)
            .padding(.horizontal, 2)
            .padding(.bottom, 2)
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

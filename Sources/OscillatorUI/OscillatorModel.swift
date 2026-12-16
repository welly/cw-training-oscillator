#if os(macOS)
import AppKit
#else
import UIKit
#endif
import Observation
import OscillatorAudio
import OscillatorCore
import os

/// What the timing strip draws. Kept apart from the main model because it changes every frame,
/// so only the strip redraws that often.
@MainActor
@Observable
final class TimingStripState {
    /// Now, in samples on the keyer's clock.
    var clock = 0
    /// Samples per spacing unit (the stretched unit with Farnsworth): gap lengths are in these.
    var spacingSamples = 2880.0
    /// Samples per unit at the effective speed: sets how much time the strip shows.
    var scaleSamples = 2880.0
    /// Recent marks (key-down periods).
    var marks: [Mark] = []
    /// Recent decoded characters, for the letters and gap lengths.
    var characters: [DecodedCharacter] = []
    /// When the key went down, if it's down now (to within one frame).
    var keyDownSince: Int?
    /// End of the last mark, for the live gap.
    var lastEnd: Int?
    /// Dits and dahs of a character still being sent (so the live gap isn't a character gap yet).
    var pending = ""
}

/// Free sending is a plain practice oscillator: hear your key, see what you sent. Practice gives
/// you targets and judges them.
enum SendingMode: String, CaseIterable, Identifiable {
    case free, practice

    var id: String { rawValue }
    var label: String { self == .free ? "Free" : "Practice" }
}

/// The app's settings and live state. Settings are kept in UserDefaults.
@MainActor
@Observable
public final class OscillatorModel {
    // MARK: Settings

    var frequency: Double { didSet { save() } }
    var volume: Double { didSet { save() } }
    var wpm: Double { didSet { if effectiveWPM > wpm { effectiveWPM = wpm }; save() } }
    var farnsworth: Bool { didSet { save() } }
    var effectiveWPM: Double { didSet { save() } }
    var mode: KeyerMode { didSet { save() } }
    var reversePaddles: Bool { didSet { save() } }
    var autospace: Bool { didSet { save() } }
    /// How much spacing counts in Practice.
    var spacingRule: SpacingRule { didSet { save() } }
    /// iOS: dit and dah pads on the screen, for when no paddle is plugged in.
    var showTouchPaddles: Bool { didSet { save() } }
    /// Mac: keep hearing the paddle when another app is in front.
    public var backgroundKeying: Bool {
        didSet {
            save()
            applyBackgroundKeying()
        }
    }
    /// Mac: whether Input Monitoring is allowed, for Settings to explain if it isn't.
    private(set) var backgroundAccessDenied = false
    /// Mac: the adapter is opened exclusively, so its Control presses don't reach other apps.
    private(set) var backgroundExclusive = false
    var myCallsign: String {
        didSet {
            // Only callsign characters, so the target is always something sendable.
            let cleaned = Self.cleanCallsign(myCallsign)
            if cleaned != myCallsign {
                myCallsign = cleaned
                return
            }
            save()
            if practiceSource == .myCallsign { nextTarget() }
        }
    }
    var sendingMode: SendingMode = .practice {
        didSet {
            save()
            // Anything sent in free mode doesn't count towards the first target.
            if sendingMode == .practice { startAttempt() }
        }
    }
    var practiceSource: PracticeSource {
        didSet {
            save()
            nextTarget()
        }
    }

    // MARK: Live state

    private(set) var ditPressed = false
    private(set) var dahPressed = false
    private(set) var keyDown = false
    private(set) var copiedText = ""
    private(set) var pendingCode = ""
    var audioError: String?
    /// iOS: the Settings sheet is showing (the Mac uses its Settings window instead).
    var showingSettings = false
    let strip = TimingStripState()

    // MARK: Practice

    private(set) var target = PracticeTarget("")
    /// Characters sent so far in this attempt.
    private(set) var attemptSent: [DecodedCharacter] = []
    /// How far `attemptSent` gets into the target, and what's right. Kept with the result until
    /// the next attempt starts.
    private(set) var progress: AttemptProgress?
    /// The finished attempt, shown until the next one starts.
    private(set) var result: AttemptResult?
    /// This session's statistics (since the app opened, or since they were reset).
    private(set) var stats = PracticeStats()
    /// Correct attempts in a row.
    var streak: Int { stats.streak }
    /// True just after the attempt was restarted (error signal or Esc), until you send again.
    private(set) var restarted = false
    /// Stopped part way through with everything right so far: carry on from the next character.
    private(set) var isPaused = false
    /// Index into the decoder's characters where the current attempt starts.
    private var attemptStart = 0
    /// After a correct attempt, when to move on to a new target.
    private var advanceAt: Date?

    var timing: MorseTiming {
        MorseTiming(wpm: wpm, effectiveWPM: farnsworth ? min(effectiveWPM, wpm) : nil)
    }

    /// "20 WPM", or "20/10 WPM" with Farnsworth.
    var speedLabel: String {
        timing.isFarnsworth ? "\(Int(wpm))/\(Int(timing.effectiveWPM)) WPM" : "\(Int(wpm)) WPM"
    }

    private let defaults = UserDefaults.standard
    private static let log = Logger(subsystem: "radio.g3ajm.Oscillator", category: "practice")
    private let engine = OscillatorEngine()
    private let paddles = PaddleInput()
    private var decoder: Decoder
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var keyDownSince: Int?
    /// The paddle as each input has it: the keyboard (a VBand adapter) and, on iOS, the
    /// on-screen pads. Either can key.
    private var keyboardPaddles = (dit: false, dah: false)
    private var touchPaddles = (dit: false, dah: false)
    /// Mac: holds off App Nap while background keying is on.
    private var activity: NSObjectProtocol?

    /// How much history the timing strip keeps.
    private static let stripHistoryUnits = 200.0

    public init() {
        defaults.register(defaults: [
            "frequency": 600.0, "volume": 0.5, "wpm": 20.0, "farnsworth": false, "effectiveWPM": 10.0,
            "mode": KeyerMode.iambicB.rawValue, "reversePaddles": false,
            "autospace": false, "showTouchPaddles": true, "backgroundKeying": false, "myCallsign": "",
            "spacingRule": SpacingRule.relaxed.rawValue,
            "practiceSource": PracticeSource.myCallsign.rawValue, "sendingMode": SendingMode.practice.rawValue,
        ])
        frequency = defaults.double(forKey: "frequency")
        volume = defaults.double(forKey: "volume")
        wpm = defaults.double(forKey: "wpm")
        farnsworth = defaults.bool(forKey: "farnsworth")
        effectiveWPM = defaults.double(forKey: "effectiveWPM")
        mode = KeyerMode(rawValue: defaults.string(forKey: "mode") ?? "") ?? .iambicB
        reversePaddles = defaults.bool(forKey: "reversePaddles")
        autospace = defaults.bool(forKey: "autospace")
        spacingRule = SpacingRule(rawValue: defaults.string(forKey: "spacingRule") ?? "") ?? .relaxed
        showTouchPaddles = defaults.bool(forKey: "showTouchPaddles")
        backgroundKeying = defaults.bool(forKey: "backgroundKeying")
        myCallsign = Self.cleanCallsign(defaults.string(forKey: "myCallsign") ?? "")
        practiceSource = PracticeSource(rawValue: defaults.string(forKey: "practiceSource") ?? "") ?? .myCallsign
        sendingMode = SendingMode(rawValue: defaults.string(forKey: "sendingMode") ?? "") ?? .practice
        decoder = Decoder(sampleRate: 48_000, timing: MorseTiming(wpm: 20))
        target = PracticeGenerator(myCallsign: myCallsign).next(practiceSource)
    }

    public func start() {
        guard timer == nil else { return }
        pushSettings()
        do {
            try engine.start()
        } catch {
            audioError = "Couldn't start audio: \(error.localizedDescription)"
        }
        decoder = Decoder(sampleRate: engine.sampleRate, timing: timing)

        paddles.onChange = { [weak self] dit, dah in
            self?.keyboardPaddles = (dit, dah)
            self?.applyPaddles()
        }
        paddles.start()
        applyBackgroundKeying()

        // Losing focus means key-up events go elsewhere: let go rather than key forever.
        #if os(macOS)
        let resign = NSApplication.didResignActiveNotification
        #else
        let resign = UIApplication.willResignActiveNotification
        #endif
        observers.append(NotificationCenter.default.addObserver(forName: resign, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.releaseAll() }
        })
        #if os(macOS)
        // Coming back after allowing Input Monitoring in System Settings: try again.
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyBackgroundKeying() }
        })
        #endif
        #if os(iOS)
        // A phone call or another app can stop the audio; start it again on the way back.
        observers.append(NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.engine.restartIfStopped() }
        })
        #endif

        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func clearCopy() {
        decoder.clear()
        copiedText = ""
        pendingCode = ""
        strip.marks = []
        strip.characters = []
        strip.lastEnd = nil
        attemptStart = 0
        attemptSent = []
        progress = nil
    }

    static func cleanCallsign(_ text: String) -> String {
        String(text.uppercased().filter { ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "/" })
    }

    func resetStats() { stats = PracticeStats() }

    /// A new target from the chosen source.
    func nextTarget() {
        target = PracticeGenerator(myCallsign: myCallsign).next(practiceSource, avoiding: target.text)
        startAttempt()
    }

    /// Clears the result and starts counting characters for the current target from now.
    private func startAttempt(at index: Int? = nil) {
        attemptStart = index ?? decoder.characters.count
        attemptSent = []
        progress = nil
        result = nil
        advanceAt = nil
        restarted = false
        isPaused = false
    }

    /// Throws away the attempt in progress (or a wrong result) and starts the same target again.
    /// Esc does this; so does sending the error signal.
    func restartAttempt() {
        guard advanceAt == nil else { return } // a correct attempt is already moving on
        if !attemptSent.isEmpty { stats.recordRestart() }
        startAttempt()
        restarted = true
    }

    /// The on-screen pads (iOS).
    func setTouchPaddles(dit: Bool, dah: Bool) {
        touchPaddles = (dit, dah)
        applyPaddles()
    }

    private func applyPaddles() {
        let dit = keyboardPaddles.dit || touchPaddles.dit
        let dah = keyboardPaddles.dah || touchPaddles.dah
        let (d, a) = reversePaddles ? (dah, dit) : (dit, dah)
        ditPressed = d
        dahPressed = a
        engine.setPaddles(dit: d, dah: a)
    }

    private func releaseAll() {
        touchPaddles = (false, false)
        paddles.releaseAll()
        #if os(macOS)
        // Reading the adapter from USB, it still knows what's held: keep keying.
        if paddles.hid.isRunning { return }
        #endif
        engine.releaseAll()
    }

    /// Mac: starts or stops reading the adapter from USB, and stops App Nap slowing the
    /// decoder and display down while the app is in the background.
    private func applyBackgroundKeying() {
        #if os(macOS)
        guard timer != nil else { return } // not started yet
        var on = backgroundKeying
        if on {
            switch HIDPaddle.access {
            case .granted: break
            case .unknown: on = HIDPaddle.requestAccess()
            case .denied: on = false
            }
        }
        backgroundAccessDenied = backgroundKeying && !on
        if on != paddles.background {
            paddles.background = on
            if on {
                activity = ProcessInfo.processInfo.beginActivity(
                    options: [.userInitiated, .latencyCritical],
                    reason: "Keying the sidetone from the paddle")
            } else if let activity {
                ProcessInfo.processInfo.endActivity(activity)
                self.activity = nil
            }
        }
        backgroundExclusive = on && paddles.hid.exclusive
        #endif
    }

    private func tick() {
        let (marks, status) = engine.poll()
        if decoder.sampleRate != engine.sampleRate {
            clearCopy()
            decoder = Decoder(sampleRate: engine.sampleRate, timing: timing)
        }
        decoder.timing = timing
        for mark in marks { decoder.add(mark) }
        decoder.update(now: status.clock, keyDown: status.keyDown)

        if keyDown != status.keyDown { keyDown = status.keyDown }
        if copiedText != decoder.text { copiedText = decoder.text }
        if pendingCode != decoder.pending { pendingCode = decoder.pending }

        updateStrip(newMarks: marks, clock: status.clock, keyDown: status.keyDown)
        updateAttempt(clock: status.clock, keyDown: status.keyDown)
    }

    private func updateStrip(newMarks: [Mark], clock: Int, keyDown: Bool) {
        let scaleSamples = engine.sampleRate * 1.2 / timing.effectiveWPM
        let oldest = clock - Int(Self.stripHistoryUnits * scaleSamples)
        if keyDown {
            if keyDownSince == nil { keyDownSince = clock }
        } else {
            keyDownSince = nil
        }
        strip.clock = clock
        strip.spacingSamples = engine.sampleRate * timing.spacingUnit
        strip.scaleSamples = scaleSamples
        strip.keyDownSince = keyDownSince
        strip.lastEnd = decoder.lastEnd
        if strip.pending != decoder.pending { strip.pending = decoder.pending }
        if !newMarks.isEmpty || strip.marks.first.map({ $0.end < oldest }) == true {
            strip.marks = (strip.marks + newMarks).filter { $0.end >= oldest }
        }
        if strip.characters.last != decoder.characters.last || strip.characters.first.map({ $0.end < oldest }) == true {
            strip.characters = decoder.characters.suffix(40).filter { $0.end >= oldest }
        }
    }

    private func updateAttempt(clock: Int, keyDown: Bool) {
        if let advanceAt {
            if Date() >= advanceAt { nextTarget() }
            return
        }
        guard sendingMode == .practice, !target.isEmpty else { return }
        let characters = decoder.characters
        if attemptStart > characters.count { attemptStart = characters.count }
        let sent = Array(characters[attemptStart...])
        // The error signal scraps everything sent before it in this attempt. When it's the burst
        // of dits at the end, wait until you pause (a word gap) so that every dit in the burst is
        // swallowed rather than the last few starting the next attempt; meanwhile the target
        // doesn't show the dits as mistakes.
        if let error = ErrorSignal.find(in: sent, target: target) {
            if error.atEnd {
                guard !keyDown, decoder.pending.isEmpty, let lastEnd = decoder.lastEnd,
                      Double(clock - lastEnd) / engine.sampleRate >= Decoder.wordGapUnits * timing.spacingUnit
                else { return }
            }
            startAttempt(at: attemptStart + error.restartAt)
            restarted = true
            stats.recordRestart()
            return
        }
        if sent.count > attemptSent.count {
            restarted = false
            // A new attempt clears the last result.
            if attemptSent.isEmpty && result != nil {
                result = nil
            }
            attemptSent = sent
            isPaused = false
            progress = AttemptProgress(target: target, sent: sent)
        }
        // The attempt ends when you pause, unless it's right so far: then it waits for the rest.
        guard !attemptSent.isEmpty, !keyDown, decoder.pending.isEmpty, let lastEnd = decoder.lastEnd else { return }
        let silence = Double(clock - lastEnd) / engine.sampleRate
        if let pause = target.endPause(after: attemptSent, timing: timing) {
            if silence >= pause { finishAttempt(attemptSent) }
        } else if !isPaused && silence >= PracticeTarget.longPause(timing) {
            isPaused = true
        }
    }

    private func finishAttempt(_ sent: [DecodedCharacter]) {
        let result = AttemptResult(target: target, sent: sent, timing: timing, rule: spacingRule)
        self.result = result
        // Kept in the Mac's own log, for working out why an attempt was marked as it was.
        let gaps = result.gapUnits.map { $0.map { String(format: "%.1f", $0) } ?? "-" }.joined(separator: " ")
        Self.log.notice("\(self.speedLabel, privacy: .public) \(self.spacingRule.rawValue, privacy: .public) | \(self.target.text, privacy: .public) | \(result.copied(sent), privacy: .public) | \(result.isCorrect ? "correct" : "wrong", privacy: .public) | \(result.problems(in: self.target) ?? "", privacy: .public) | \(gaps, privacy: .public)")
        attemptStart += sent.count
        attemptSent = []
        stats.record(target: target, result: result, sent: sent, timing: timing, sampleRate: engine.sampleRate)
        if result.isCorrect {
            // Longer when there's something to read about the spacing.
            advanceAt = Date().addingTimeInterval(result.spacingComment(in: target) == nil ? 1.5 : 3)
        }
    }

    private func save() {
        defaults.set(frequency, forKey: "frequency")
        defaults.set(volume, forKey: "volume")
        defaults.set(wpm, forKey: "wpm")
        defaults.set(farnsworth, forKey: "farnsworth")
        defaults.set(effectiveWPM, forKey: "effectiveWPM")
        defaults.set(mode.rawValue, forKey: "mode")
        defaults.set(reversePaddles, forKey: "reversePaddles")
        defaults.set(autospace, forKey: "autospace")
        defaults.set(spacingRule.rawValue, forKey: "spacingRule")
        defaults.set(showTouchPaddles, forKey: "showTouchPaddles")
        defaults.set(backgroundKeying, forKey: "backgroundKeying")
        defaults.set(myCallsign, forKey: "myCallsign")
        defaults.set(practiceSource.rawValue, forKey: "practiceSource")
        defaults.set(sendingMode.rawValue, forKey: "sendingMode")
        pushSettings()
    }

    private func pushSettings() {
        var settings = OscillatorEngine.Settings()
        settings.frequency = frequency
        settings.volume = volume
        settings.keyer = Keyer.Settings(mode: mode, timing: timing, autospace: autospace)
        engine.update(settings)
    }
}

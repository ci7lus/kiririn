nonisolated struct PlayerCommercialBreakNotice {
    enum UndoPresentation { case transport, transportAndNotice }

    static let duration: Duration = .seconds(8)

    struct Countdown {
        let deadline: ContinuousClock.Instant
        private let duration: Duration

        init(
            at now: ContinuousClock.Instant,
            duration: Duration = PlayerCommercialBreakNotice.duration
        ) {
            self.duration = duration
            deadline = now.advanced(by: duration)
        }

        func remainingFraction(at now: ContinuousClock.Instant) -> Double {
            min(max(now.duration(to: deadline) / duration, 0), 1)
        }
    }

    private struct Undo {
        let presentation: UndoPresentation
        let countdown: Countdown
    }

    private(set) var recommendation: Countdown?
    private var undo: Undo?

    var hasUndo: Bool { undo != nil }

    var undoInNotice: Countdown? {
        guard let undo, undo.presentation == .transportAndNotice else { return nil }
        return undo.countdown
    }

    mutating func recommendSkip(at now: ContinuousClock.Instant) -> Countdown {
        let countdown = Countdown(at: now)
        recommendation = countdown
        return countdown
    }

    mutating func offerUndo(
        _ presentation: UndoPresentation, at now: ContinuousClock.Instant, extended: Bool = false
    ) -> Countdown {
        let countdown = Countdown(at: now, duration: extended ? .seconds(30) : Self.duration)
        undo = Undo(presentation: presentation, countdown: countdown)
        return countdown
    }

    mutating func dismissRecommendation() {
        recommendation = nil
    }

    mutating func dismissUndo() {
        undo = nil
    }

    func canSkip(at now: ContinuousClock.Instant) -> Bool {
        guard let recommendation else { return false }
        return now < recommendation.deadline
    }

    func canUndo(at now: ContinuousClock.Instant) -> Bool {
        guard let undo else { return false }
        return now < undo.countdown.deadline
    }
}

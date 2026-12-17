import Foundation

/// What the app has learned about one song's beat grid from the mixes it has been in.
public struct MixTrust: Codable, Equatable, Sendable {
    /// Locked transitions that stayed within tolerance.
    public var successes = 0
    /// Locked transitions that drifted apart, and long unlocked blends.
    public var failures = 0
    /// Transitions that were never locked (dry blends).
    public var unlocked = 0

    public init(successes: Int = 0, failures: Int = 0, unlocked: Int = 0) {
        self.successes = successes
        self.failures = failures
        self.unlocked = unlocked
    }

    /// Repeated failures without a success: the grid is not trusted until it is measured again.
    public var isDistrusted: Bool { failures >= 2 && failures > successes }
}

/// The verdict on one finished transition.
public struct MixOutcome: Equatable, Codable, Sendable {
    public enum Mode: String, Codable, Sendable {
        /// A beat-matched plan (verified grid or Sync lock).
        case locked
        /// A plain blend: the incoming song kept its own tempo.
        case unlocked
        /// A deliberate echo across a large tempo jump.
        case echo
    }

    public enum Kind: String, Codable, Sendable {
        case lockedPerfect
        case lockedGood
        case lockedDrifted
        case unlocked
        case tooFarApart
        case echo
    }

    public let kind: Kind
    public let outgoingId: Int64
    public let incomingId: Int64
    public let outgoingTitle: String
    public let incomingTitle: String
    public let outgoingBpm: Double
    public let incomingBpm: Double
    /// How much of the songs overlapped, in bars of the outgoing song.
    public let overlapBars: Double
    /// Worst beat (or bar) misalignment sampled from the deck clocks, in milliseconds.
    public let maxPhaseErrorMs: Double
    public let finalPhaseErrorMs: Double
    /// Worst grid drift measured from the audio at analysis time, in milliseconds.
    public let evidenceDriftMs: Double
    /// Drift predicted from the tempo gap over the overlap, in milliseconds.
    public let predictedDriftMs: Double
    public let tempoGapPct: Double
    /// 0 (perfect) to 100 (unlistenable).
    public let badness: Int

    /// The grids are blamed: re-measure both songs.
    public var blamesGrids: Bool {
        kind == .lockedDrifted || (kind == .unlocked && badness >= 60)
    }

    public var creditsSuccess: Bool {
        kind == .lockedPerfect || kind == .lockedGood
    }

    public var summary: String {
        let bars = Self.barsText(overlapBars)
        let worst = Int(max(maxPhaseErrorMs, evidenceDriftMs).rounded())
        switch kind {
        case .lockedPerfect:
            return "Locked: beats within \(worst) ms over \(bars) bars."
        case .lockedGood:
            return "Locked, with drift: beats reached \(worst) ms apart over \(bars) bars."
        case .lockedDrifted:
            return "Failed beat match: beats drifted to \(worst) ms apart. Re-measuring both songs."
        case .unlocked:
            let drift = Int(max(maxPhaseErrorMs, predictedDriftMs, evidenceDriftMs).rounded())
            return "Not beat-matched: beats drift apart by \(drift) ms over \(bars) bars. Re-measuring both songs."
        case .tooFarApart:
            return "Not locked: \(Int(outgoingBpm.rounded())) and \(Int(incomingBpm.rounded())) BPM are too far apart."
        case .echo:
            return "Echo transition across a tempo jump."
        }
    }

    private static func barsText(_ bars: Double) -> String {
        let rounded = bars.rounded()
        return abs(bars - rounded) < 0.05 ? "\(Int(rounded))" : String(format: "%.1f", bars)
    }

    /// Settle the verdict for a finished transition from what was measured during it.
    public static func evaluate(mode: Mode, outgoingId: Int64, incomingId: Int64,
                                outgoingTitle: String, incomingTitle: String,
                                outgoingBpm: Double, incomingBpm: Double,
                                overlapBars: Double, maxPhaseErrorMs: Double, finalPhaseErrorMs: Double,
                                evidenceDriftMs: Double, predictedDriftMs: Double,
                                tempoGapPct: Double) -> MixOutcome {
        let worstLocked = max(maxPhaseErrorMs, evidenceDriftMs)
        let kind: Kind
        let badness: Int
        switch mode {
        case .echo:
            kind = .echo
            badness = 5
        case .locked:
            if worstLocked <= 25 {
                kind = .lockedPerfect
                badness = min(25, Int(worstLocked / 2))
            } else if worstLocked <= 50 {
                kind = .lockedGood
                badness = 25 + Int(worstLocked / 2)
            } else {
                kind = .lockedDrifted
                badness = 55 + min(45, Int((worstLocked - 50) / 3))
            }
        case .unlocked:
            // MixPlanner.maxStretch is 6%: beyond it the tempos themselves are incompatible, not the grids.
            if tempoGapPct > 6 {
                kind = .tooFarApart
                badness = 60
            } else {
                kind = .unlocked
                let drift = max(maxPhaseErrorMs, predictedDriftMs, evidenceDriftMs)
                badness = drift <= 50 ? 40 : 55 + min(45, Int((drift - 50) / 3))
            }
        }
        return MixOutcome(kind: kind, outgoingId: outgoingId, incomingId: incomingId,
                          outgoingTitle: outgoingTitle, incomingTitle: incomingTitle,
                          outgoingBpm: outgoingBpm, incomingBpm: incomingBpm, overlapBars: overlapBars,
                          maxPhaseErrorMs: maxPhaseErrorMs, finalPhaseErrorMs: finalPhaseErrorMs,
                          evidenceDriftMs: evidenceDriftMs, predictedDriftMs: predictedDriftMs,
                          tempoGapPct: tempoGapPct, badness: badness)
    }
}

# Mix Learning Implementation Plan

**Goal:** Measure every mix, record the verdict per song, re-measure blamed songs, and stop trusting repeatedly-failing beat grids until they are re-measured.

**Spec:** docs/superpowers/specs/2026-12-17-mix-learning-design.md

### Task 1: Outcome model and trust (pure)
- Create GroovelightKit/Sources/PlayerCore/MixLearning.swift: MixTrust, MixOutcome (+Mode, Kind, evaluate), summary strings.
- Tests: classification of perfect / drifted / unlocked-bad / too-far-apart / echo; JSON round-trip.

### Task 2: Engine measurement and learning
- Modify PlaybackController.swift: sample beat/bar phase error in tick() during fades; start evaluation in launch(),
  settle in completeFade(); record trust; fire onMixNeedsRemeasure; distrust gate in verifiedEntry and forcedTransition;
  reset failures in updateAnalysis(from:).
- Tests: unlocked blend records a failure and asks for remeasure; misaligned bars record a drifted lock; aligned lock
  records a success; distrusted track loses the verified plan until re-measured.

### Task 3: App wiring and docs
- Persist trust (player.mixTrust), restore at launch, save on change. onMixNeedsRemeasure clears tempo and prioritises.
- Dashboard Auto Mix card shows mixLearningStatus. Docs updated. Full suites, Release build, install, live check.

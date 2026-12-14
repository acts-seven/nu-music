# Sync switch Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A remembered Sync switch that locks every transition to the beat using the measured tempo, and measures songs on the spot when needed.

**Architecture:** The engine keeps its strict path and adds a forced path that is tried only when the strict one produces no beat-matched plan. The forced path builds a transition from each song's plain measured grid (tempo and beat phase), so no confidence evidence is required. The app layer exposes the switch in three places and routes "needs measuring" requests to the existing prioritised analysis.

**Tech Stack:** Swift 6, Swift Testing, SwiftUI, GRDB.

**Spec:** docs/superpowers/specs/2026-12-14-sync-switch-design.md

## Global Constraints
- `PlaybackController.syncEnabled: Bool = false`; preference key `player.sync`.
- Existing behaviour with Sync off is unchanged: every existing test must keep passing unedited.
- No manual deck controls; iOS unchanged.

## Review Focus
- Both songs measured "drifting": lock must still happen (Task 1).
- Tempos further apart than maxStretch: no stretch, normal transition, a reason is shown (Task 1).
- Next song not yet measured when Next is pressed: wait for the measurement, then lock (Task 2).
- Automatic handoff under Auto Mix with unverified grids: locked (Task 1).
- Sync left on across relaunch: restored from the preference (Task 3).

---

### Task 1: Engine: forced lock
**Files:** Modify `GroovelightKit/Sources/PlayerCore/PlayQueue.swift`, `GroovelightKit/Sources/PlayerCore/PlaybackController.swift`; test `GroovelightKit/Tests/GroovelightKitTests/PlaybackTests.swift`.

**Interfaces:**
- Produces: `PlayableItem.plainGrid: BeatGrid?` (tempo and beat phase only); `PlaybackController.syncEnabled: Bool`;
  `PlaybackController.syncStatus: String?`; `PlaybackController.onSyncNeedsAnalysis: (([Int64]) -> Void)?`.
- `private func forcedTransition(to:at:early:) -> PlannedTransition?`, tried before each timed fallback.

- [ ] Write failing tests: `syncLocksTheBeatOnNextWithAutoMixOff`, `syncLocksTheBeatOnNextWithAutoMixOn`,
      `syncLocksTheAutomaticHandoff`, `syncSaysWhenTemposAreTooFarApart` (assertions in the test file).
- [ ] Run `swift test --filter sync`: FAIL (members do not exist).
- [ ] Implement `plainGrid`, `syncEnabled`, `syncStatus`, `forcedTransition`; call it before the three timed fallbacks.
- [ ] Run `swift test --filter sync`: PASS.

### Task 2: Engine: measure on the spot
**Files:** Modify `PlaybackController.swift`; test file as above.

- [ ] Write failing test `syncWaitsForTheNextSongToBeMeasured`: Next with an unmeasured next song reports the ids through
      `onSyncNeedsAnalysis`, does not start a plain blend, and locks once `updateAnalysis(from:)` delivers the tempo.
- [ ] Run: FAIL. Implement the 12-second wait in `requestNextMix()`. Run: PASS.

### Task 3: App: the switch in three places
**Files:** Modify `App/Sources/Model/PlaybackOptions.swift`, `App/Sources/Model/AppModel.swift`,
`App/Sources/Views/PlaybackSettings.swift`, `App/Sources/Views/Dashboard/DashboardMixCards.swift`, `App/Sources/GroovelightApp.swift`.

- [ ] Preference `PlaybackPrefs.sync` (default false) applied to `player.syncEnabled`; `AppModel.setSync(_:)` writes it.
- [ ] Toggles: Dashboard Auto Mix card (with `player.syncStatus` line), Settings > Playback > Up Next, Controls menu.
- [ ] `player.onSyncNeedsAnalysis` calls `tempo.prioritize`.
- [ ] Build, screenshot Dashboard and Settings, full suites, Release install.

### Task 4: Docs and commit
- [ ] README-nu-music.md, docs/BEATMATCH.md, docs/releases/v0.9.20.md, AGENTS.md mention the Sync switch.
- [ ] Commit with explicit paths.

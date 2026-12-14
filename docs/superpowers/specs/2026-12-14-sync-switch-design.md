# Sync switch: every transition locked to the beat

Date: 2026-12-14. Request: "can we have a sync button ... sync like as in on rekordbox"; the user chose the switch
(option 2 of three): while Sync is on, every transition, automatic ones included, is locked to the beat.

## Intent
nu-music only beat-matches when both songs pass strict confidence checks, which covers 2% of this library. The user
wants what SYNC does on a CDJ: the next song takes the playing song's tempo and starts on the beat, without being
told the beat grid is not trustworthy enough.

## Goals
- One switch, remembered: Dashboard (Auto Mix card), Settings > Playback > Up Next, Controls menu.
- While on, every transition (Auto Mix's automatic handoff, Next with Auto Mix on or off) tempo-locks the incoming
  song to the outgoing one and starts it on a beat, using the measured tempo and beat phase even when the confidence
  checks would refuse.
- A verified grid still wins: when both songs pass the strict checks, the existing phrase-aligned, drift-corrected
  transition is used.
- Songs that have not been measured yet are measured on the spot: an explicit Next waits up to 12 seconds for the
  measurement instead of giving up on the lock.
- The Dashboard says what happened: locked (with both tempos), or why not (too far apart in tempo, no tempo measured).

## Non-goals
- Manual deck controls, pitch faders, nudge buttons. The two decks stay internal.
- Changing how the automatic queue picks songs, or what "Next" does when Sync is off.
- Stretching beyond the existing limit (MixPlanner.maxStretch, about 8%): 125 vs 140 BPM is reported, not forced.

## Known limit
A forced lock is only as good as the measured beat grid. For songs with a genuinely unsteady beat it can drift
slightly during the overlap; the app does not claim otherwise.

## Approaches considered
1. One-press action (Sync button brings in the next song in sync). Rejected by the user in favour of the switch.
2. Switch, every transition forced. **Chosen.**
3. No button; only finish measuring the library. Rejected: slow and gives no control.

## Calls made without asking (the user delegates these)
- The property is `PlaybackController.syncEnabled` (default off; iOS keeps it off).
- The preference key is `player.sync`.
- Without a trustworthy downbeat the lock aligns beats, not bars: the transition starts on the next beat and lasts
  the chosen bars. With a bar or phrase grid the normal bar/phrase start is kept.
- An automatic transition under Sync that cannot use the phrase plan lasts 16 bars (the existing unlocked limit).
- When the lock is impossible the normal transition plays, so music never stops.

## What is left to the builder
Test names and signatures are in docs/superpowers/plans/2026-12-14-sync-switch.md.

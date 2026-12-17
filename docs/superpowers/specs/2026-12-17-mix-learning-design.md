# Mix learning: learn from failed beat matches

Date: 2026-12-17. Request: a function that helps the app learn from each failed beat match, distinguishing mixes that
stay locked over a long stretch (good tempo and phrasing) from ones that are not beat-matched and sound bad.

## Intent
Today a bad mix leaves no trace: the same songs will be mixed the same bad way again. The engine will measure its own
mixes, record the result against both songs, and let that record change what it does next time.

## How a mix is judged
- During each overlap the engine samples, from the two deck clocks and their beat grids, how far apart the beats are
  (and the bars, when both songs have a trusted downbeat). It keeps the worst error seen.
- It also carries each song's measured grid drift from analysis (the trend residuals) and, for blends that were never
  locked, the drift predicted from the tempo gap over the overlap.
- At the end of the mix it settles a verdict: locked (within tolerance over the whole overlap), drifted (locked on
  paper, beats actually apart), unlocked (never locked, beats drift apart), too far apart (tempos beyond the stretch
  limit; not the grids' fault), or echo (a deliberate effect, not a failure).
- Every verdict is shown in plain words on the Dashboard ("Locked: beats within 12 ms over 32 bars." /
  "Failed: beats 140 ms apart. Re-measuring both songs.") and logged.

## What is learned
- Per song: successes, locked failures, unlocked blends (persisted across launches).
- A blamed failure (drifted lock, or a long unlocked blend) asks for both songs to be re-measured: their tempo is
  cleared and they go to the front of the measuring queue.
- A song with at least two failures and no successes is distrusted: the strict verified transition and the Sync lock
  both skip it until a fresh measurement arrives, which clears the failures. Music still plays: the normal blend is
  used instead.
- Re-measuring is the ground truth: analysis re-reads the audio, so a wrong grid gets replaced rather than argued with.

## Limits
- Sampling reads deck clocks and grids, so it detects grids that disagree with each other (tempo, phase, downbeat).
  A grid that disagrees with its own audio is caught indirectly: its analysis evidence (trend residuals) feeds the
  verdict, and a blamed failure sends the song back to be measured from the audio again.
- No listening judgement is claimed; thresholds are the same kind the engine already uses (tens of milliseconds).

## Calls made without asking
- Only mixes that reach at least 85% of their overlap are judged; a mix cut short by stopping is not blamed.
- Too-far-apart tempos and echo transitions never blame a song's grid.
- Trust is stored per song in the app preferences (JSON), capped by the dictionary itself.

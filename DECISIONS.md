# Decisions

Newest at the end.

## 2026-11-10 — Step 1, CLI proof of concept

Answers from the user:
- Final Cut Pro 12.4. No reference FCPXML yet, so the output is FCPXML 1.14 (the newest DTD in FCP 12.4),
  validated against `FCPXMLv1_14.dtd` read in place from the app bundle. Match it to an exported reel
  project once one is available.
- Timeline 29.97 fps (not exactly 30): iPhone and DJI footage is 29.97/59.94. 50/59.94/60 fps play at 50 %.
  24/25 fps play at 100 % and Final Cut conforms them.
- Intro logo to the end of the first cut; outro logo from the start of the last cut (overridable in beats).
- A clip too short for its cut is shortened to fewer whole beats, or skipped if it can't fill one.
- Song from 0 s, with an option to start on a chosen beat. The reel is as long as the clips and the song allow.
- Clip sound is always muted (−96 dB on every clip; it stays there to raise in FCP).

Choices made here:
- Video cuts go in the primary storyline. The song is connected to the first cut on lane −1 and runs
  the whole reel. Beat markers sit on the song clip (song time), so they move with the music.
  Logos are connected stills on lane 1.
- Retime: a two-point `timeMap` from the asset start, so (start, start) → (start + duration/speed,
  start + duration). The clip's `start` is in retimed time. This follows how Final Cut exports retimes,
  as far as known without a reference file. **It's the first thing to check in the import test**, along
  with the vertical format name `FFVideoFormat1080x1920p2997`.
- Asset start = the file's timecode (first tmcd sample) when it has one, so in-points match Final Cut's clip time.
- Beat tracking: spectral flux onsets (vDSP FFT), tempo from autocorrelation weighted towards 120 BPM,
  dynamic programming with a Gaussian-smoothed local score. Tightness 1600: at the textbook 100 it slipped
  to the off-beat around section changes (4–8 bad intervals per song on four sample songs). At 400 one song
  still slipped once; at 1600 none did. Produced music keeps one tempo, and hand correction (Step 2) covers the rest.
- Tests use Swift Testing. Without Xcode its framework path has to be passed, which `scripts/test.sh` does.

## 2026-11-10 — First import test, fitted cut lengths

- The first real import (14 iPhone 17 Pro 4K60 HLG clips) froze Final Cut Pro at "importing remote
  resources". The song's file name contained a literal `%20`, giving `%2520` in the URL. With the song
  renamed it imported fine, and the user says it looks good. So the retime, vertical format, logo and
  markers work as written. The CLI now refuses file names with `%` and asks for a rename.
- The 15 s song preview fades out from ~9.5 s, and the tracker stopped at 10.8 s (22 beats). Beats now
  continue at the tracked tempo before the first and after the last tracked beat while the audio is above
  2 % of the song's median RMS (about -34 dB): 30 beats, to 14.8 s.
- With 4-beat cuts only 5 of 14 clips fitted. The user: cuts can be down to about 1 s. Default is now
  fitted: each cut gets the beats left shared over the clips left, between ceil(0.9 × 1 s / beat) beats and
  N (default 4). The first cut starts at frame 1, not on a beat, so it is checked in seconds too.
  `--fixed` keeps the old every-N behaviour. That shoot: all 14 clips, 1.0–1.5 s each, 14.8 s.

## 2026-11-10 — Final Cut's beats, "%" file names

- The user: beat detection wasn't great on the first shoot's song (cuts slightly early or late). Final Cut's
  Beat Detection (which the user finds decent) says 88.8 BPM, beats every 0.676 s from 0 s; ReelPrep said
  118.8 BPM, a 4:3 mismatch, so its grid drifted in and out of the music.
- FCPXML 1.14 has nothing for beats (no element, no import option), and Final Cut's detector is a private
  framework inside its bundle (MusicUnderstandingEmbedded), not something to load. But Final Cut keeps the
  results per media file in the library: `__.fcpdata.apple.com/media_metadata/<id>/<id>_beatDetectionResults.dat`,
  a keyed archive of {time, timescale, type} (1 beat, 2 bar, 4 section, 8 tempo). The event's
  `CurrentVersion.fcpevent` stores "Original Media/<name>" next to the id. "Original Media" holds a symlink
  (or a copy) per file. ReelPrep finds the song there by file identity (device + inode, so links count) or
  name + size for copies, reads the id from the database bytes (never opened as a database), and uses those
  beats. Its own detector is the fallback (`--detect` forces it). The newest analysis wins if several
  libraries have one. This layout is Final Cut Pro 12.4's, not documented, so it could change.
- With those beats (0.676 s), about 1 s minimum means 2-beat (1.35 s) cuts: 11 of 14 clips in 14.9 s.
- The user: "%" file names should just work. Final Cut freezes on them (`%2520` in the URL), so they go to
  Final Cut as hard links with decoded names in ~/Library/Application Support/ReelPrep/Links/<hash of path>/
  (copies for small files on other drives). Final Cut's sandbox reads any path (absolute-path exception "/").

## 2026-11-10 — Import straight into a library

- Final Cut asked "Which library do you want to import … into?" on every import, with an empty recent
  list. The FCPXML now wraps the event in `<library location="file:///…/x.fcpbundle/">`, so Final Cut
  imports into that library without asking. Default: the most recently modified library (found as for
  the beat grid); `--library` picks one and is remembered. The user judged v3 (Final Cut's beats, 2-beat
  cuts, 11 of 14 clips) "ace".
- A test crash (signal 11 in the timeline test) was a stale incremental debug build after the timeline type
  grew a field; `swift package clean` fixed it.

## 2026-11-10 — Step 2: beat editor

- Hand-corrected beats are stored per song by content hash (SHA-256 of the file) in
  ~/Library/Application Support/ReelPrep/Beats, so renamed or copied songs find them and the CLI and app
  share them. Beat source order: --beats file, corrected, Final Cut's Beat Detection, ReelPrep's detector.
- Tapping (T) snaps to the strongest onset within 80 ms, since taps land late. Nudge is 5 ms, or one
  29.97 frame with ⇧. Beats closer than 50 ms are one beat.
- The app is built with SwiftPM and the Command Line Tools (no Xcode): scripts/make_app.sh assembles
  dist/ReelPrep.app by hand. Two traps: "reelprep" and "ReelPrep" are the same name on APFS, so the CLI
  lives in Contents/Helpers; and a path after the program name is taken by AppKit as an "open file"
  event, after which SwiftUI opens no window at all. NSTreatUnknownArgumentsAsOpen = NO fixes that.

## 2026-11-10 — Step 3: the app

- Phases: start screen (gate), loading (metadata, beats, proxies), editor. Overrides are kept per clip URL,
  so reordering keeps them. In-points are clamped to fit when cut lengths change. Settings (N, minimum cut,
  fixed) are remembered. The app shares UserDefaults with the CLI (bundle id com.reelprep.ReelPrep), so the
  logo is remembered across both.
- Reframing: zoom on top of Final Cut's "fill" (1–3×), pan clamped so the clip always covers the frame.
  Exported as adjust-transform: scale = zoom, position = offset / frame height × 100, y up. (The percent-of-
  height unit is how FCPXML positions work as far as known. Check in Final Cut that an exported pan matches
  the preview.)
- Proxies: AVAssetExportPreset960x540 H.264 in ~/Library/Caches/ReelPrep/Proxies, three at a time, about
  4 s per 10 s 4K clip. Preview only: the FCPXML always uses the originals.
- Library discovery is Spotlight only. Walking ~/Pictures took minutes in the photo archive, and in the app
  even a two-level walk hung on a macOS privacy prompt (TCC) for another folder.
- ImageRenderer can't draw AppKit-backed views (lists, scroll and split views, AVPlayerLayer), so UI checks
  launch the app (`--continue`) and capture its window with `screencapture -l`.

## 2026-11-10 — Editor reworked with the user

- One timeline: logo layer, video track and half waveform on one time scale. Cuts snap to beats: an edge
  drag sets the cut's length in beats (planner `beatCounts`), and the cuts after it re-share the rest.
  Space plays the reel and the preview follows the playhead. Scrub on the ruler, pinch to zoom (1–16×).
  ⌘Z undoes beat edits (a drag is one step).
- Empty slots are placeholder clips in the clip order (URL scheme reelprep-gap), so ordering, lengths and
  selection work as for clips. ⌫ leaves one where a cut was. They export as <gap>, which can carry the
  anchored song and logos.
- No start screen: the app opens to the empty editor, and drops anywhere load incrementally (logo, song and
  beats, new clips at the end in capture order, proxies). The logo can be switched off per end; intro and
  outro edges snap to beats (settings introBeats / outroBeats).
- Pitfalls met: SwiftUI aborts when observed state changes while a view draws (the thumbnail cache's pending
  set is @ObservationIgnored now). An incremental debug build can link stale objects after a signature
  change (swift package clean).

## Tilt with auto-crop (2026-11-11)

- The user: clips are sometimes a degree or two off; rotate and autocrop. `Reframe.angle` (degrees,
  counter-clockwise like Final Cut, ±10°). The auto-crop is exact, not a margin: the frame's half-extent along
  the tilted clip's axes is (W|cos|+H|sin|)/2 by (W|sin|+H|cos|)/2, the clip is scaled to cover that
  (`cropScale`, 2° on a portrait clip is about +6 %, set by the width), and zoom 1 means that size, so tilting back undoes the
  crop. Offsets are clamped in the clip's own axes, so a tilted, panned clip still covers the frame (tested on
  the frame's edge with the preview's own transform).
- Exported as `rotation` on the clip's `adjust-transform`, with the crop in its scale; editable in Final Cut.
  Not yet checked by import that Final Cut applies position after rotation the same way as the preview.

## Zoom effect and Export Video (2026-11-11)

- The user: a tiny zoom in or out (2-4 %) over a single clip; tilt stays a correction. `Reframe.push` in
  percent, signed. It never goes below the framing (zoom in starts at it, zoom out ends at it), so the
  auto-crop keeps every frame covered. In the FCPXML: `<param name="scale">` with two linear keyframes in
  the clip's local time (DTD-valid; no Final Cut export with keyframes was at hand to match, so the import is
  the check). 3 % standard, the amount remembered.
- The user: a basic export for reels that need no grading. `ReelRenderer` renders the same `FCPTimeline`
  the FCPXML comes from (so the two can't drift apart): one composition video track, one instruction per
  cut with its transform (a ramp for the zoom effect), black gaps, the logo through the Core Animation
  tool, the song with a 1 s fade-out (the FCPXML has none; a posted file ending mid-bar sounded cut off).
  SDR Rec. 709 out (iPhone HLG converted by AVFoundation), AVAssetExportPresetHighestQuality: H.264 about
  10.6 Mbit/s. A 14-cut test shoot, 14.9 s: 6.5 s to render. Frames checked by eye: upright, filled, logo
  on intro and outro. No stabilization (Final Cut's own; nothing comparable without writing one).
- Pitfall: an AVURLAsset released before the export makes insertTimeRange fail with -11800/-12780; the
  renderer keeps its assets.

## 2026-11-13 — Open in Editor: Premiere Pro and DaVinci Resolve through Final Cut Pro 7 XML

- The user asked for a format every editor reads. None of them imports one file with everything: EDL loses
  the framing, logo and markers; OpenTimelineIO isn't imported by Final Cut or Premiere; AAF is for Avid.
  FCPXML (Final Cut, and Resolve) plus Final Cut Pro 7 XML (`xmeml`, Premiere and Resolve) covers all three, so
  ReelPrep writes one or the other from the same `FCPTimeline`. Resolve gets the FCP7 XML too: its FCPXML import
  may not take 1.14, and the XML is the same one Premiere gets, so one import test covers more.
- `FCP7XMLKit` (separate module, 10 tests): xmeml version 4; one sequence at 1080×1920, timebase 30 NTSC; cuts on
  video track 1, logo stills on track 2, the song on audio track 1, beats as sequence markers (the ones inside the
  reel). Everything in sequence frames. Clip sound left out (muted in Final Cut anyway). No stabilization: there's
  no XML for Warp Stabilizer or Resolve's stabilizer.
- Written from the format as documented and as Premiere exports it, without a reference file, so these are the
  things to check on the first Premiere import (a tester checks it in Premiere, 2026-11-13):
  - **Slow motion:** Time Remap speed 50, with in/out in the retimed clip's frames (2 s into the file = 120 frames,
    out − in = the length on the timeline). If Premiere plays the wrong part, in/out are in file frames instead.
  - **Scale:** 100 = the file at its own pixel size, so "fill" is folded in (a 4K portrait iPhone clip is about
    50 %). If clips come in too large or small, Premiere's "Scale to frame size" preference may be applying on top.
  - **Centre:** a share of the frame width/height from the middle, y down. **Rotation:** degrees clockwise
    (ReelPrep's tilt is counter-clockwise, so the sign flips). Both untested; a tilted, panned clip shows both.
  - **Zoom effect:** scale keyframes at the in and out frame (`when` in the clip's frames, not the sequence's).
  - **Paths:** `file://localhost/…`, percent-encoded. "%" in file names isn't worked around (that was Final Cut's freeze).
- The app: the export button is now "Open in Editor", a split button: the main part exports (⌘E), the arrow picks
  the editor, remembered in the defaults ("editor"). The newest Premiere in /Applications (or one folder down,
  "Adobe Premiere Pro 2025/…") is opened with the file. Resolve doesn't import a file it's opened with, so it is
  started and the file shown in the Finder. An editor that isn't installed: the file is shown in the Finder.
  The CLI has `--editor finalcut|premiere|resolve`.

## 2026-12-04 — Half beats, reversed cuts, clip starts on project frames

- **Half beats** (the user: marks, and cuts snap to them). The planner works on a half-beat grid (beats and
  their midpoints); automatic cuts still step whole beats, but a dragged cut edge and the logo's intro and
  outro edges land on any half beat ("1½ beats"). The timeline and the beat editor draw half beats as fainter
  dashed lines; FCPXML and FCP7 XML get a "Beat N½" marker on each. CLI: `--intro-beats 1.5`.
- **Reverse** (switch in the clip editor, `--reverse N` in the CLI). The cut uses the same part of the clip,
  played last frame first. AVFoundation can't play a track backwards in a composition, so `Reverser` writes
  the frames backwards to a new file (read in 0.5 s chunks from the end, upright, Rec. 709, H.264): once per
  clip for the preview (the whole preview copy, kept next to it), and per cut for the rendered .mp4 (scratch).
  Final Cut gets a `timeMap` running backwards; Premiere and Resolve the Time Remap's reverse flag.
- **Edit frame boundaries.** Final Cut warned "The item is not on an edit frame boundary" on a connected
  logo: a 60 fps clip at 50 % had a local start between 29.97 frames, and the logo's offset is in that clip's
  time. Every asset-clip start is now put on the 29.97 frame at or before it (never before the file's start),
  so clip-local offsets stay on project frames. The cost is at most one frame (33 ms) earlier in the clip.

## 2026-12-04 — Saving the edit; opening ReelPrep's FCPXML again

- The user wanted to carry on with a reel after quitting. Nothing was saved: the edit lived in the window.
- **Autosave**, not a document app: the whole edit (clip order with empty slots, left-out clips, in-points,
  framing, cut lengths, reversed clips, settings, the beats as they were) as JSON, one file per shoot folder in
  Application Support (not in the shoot folder: it is written on every change). Saved when a change settles
  (0.6 s), only when it differs. The last reel reopens at launch; dropping the same shoot's clips onto an
  empty window picks its edit up; Clear All makes the next drop start fresh.
- **Open FCPXML** (`FCPXMLReader` in FCPXMLKit, `ReelImport` in ReelCore) for reels exported before there
  was a saved edit. It reads back only what ReelPrep writes and inverts it: cut ends to the nearest half beat
  (lengths in half beats), the in-point from the asset-clip start and timeMap (to the clip frame at or after
  it, at or before it reversed, undoing the snap to project frames), the framing from adjust-transform and its
  scale keyframes (inverse of `fcpTransform`), the song's start beat, the logo edges and width. A round-trip
  test writes a reel (30, 59.94 with a timecode start, 29.97, reversed, a gap, half beats, push in and out)
  and gets the same slots back. On the user's own export (10 cuts) the reel came back the same.
- Limits: Final Cut edits aren't read; files with "%" in the name went to Final Cut as hard links under
  other names and come back as empty slots; the beats are the song's (from the beat store), so cuts may
  shift if the beats were edited and not saved.

## 2026-12-04 — The song's end is a wall

- The user: clips that fell off the end of the timeline seemed gone; the end should be a hard wall, not a
  cliff, with cuts squeezed to beats or half beats.
- The planner: when a clip would be left over at the song's end (or the length limit), the last cut that fits
  takes what's left if that is at least the shortest cut; then the cuts before it give way, the last one
  first, a beat at a time (lengths stay on beats and half beats) down to the shortest cut (`minCutLength`,
  at least one beat). Only when every cut is down to that does a clip fall off. The squeeze is worked out on
  each plan, not stored: drag a cut shorter again and the squeezed cuts get their length back. Fixed cuts
  don't give way.
- Dragging a cut's end: it grows only as far as no clip falls off that was in the reel when the drag began.
- Not squeezed below the shortest cut (about 1 s) on purpose: half-beat cuts (~0.25 s) would flash by.
  Lower "min" in the toolbar to let more give way.
- Then (the user): a cut dragged longer eats into the first empty slot after it, so the cuts after the slot
  stay put, as dropping a clip into the reel already did. Fully eaten, the slot is removed; dragged back in the
  same drag, it comes back where it was. Past the slot, the cuts after it move along and the wall applies.

## 2026-12-07 — Clear All crashed, and the cleared reel came back

- Clear All crashed: the timeline redrew cuts from a plan made before the clips were emptied and indexed past
  them. Every lookup of a cut's clip in the UI now skips a cut whose clip isn't there.
- The reel then reopened at launch, because the saved edit was never told about Clear All. Clear All now moves
  the shoot's saved edit to the Trash (recoverable) and forgets the last reel, so it starts truly fresh.

## 2026-12-10 — Landscape, and cropping it to vertical

- The user: a landscape mode doing the same things in 16:9, then a crop into vertical when done (suggested on
  switching), with the clip editor placing the landscape clip left to right in the vertical crop. Going back
  to landscape must not take on the vertical positions. And both formats exported side by side.
- One reel, two framings: the current format's framing plus the other's kept aside (`shelvedReframes`), saved
  in the edit (`shape`, `otherReframes`; older edits open vertical). Cuts, in-points, lengths and logo
  settings are shared: only the framing differs.
- Crop to vertical (`Reframe.carried`): the clip point in the middle of the landscape frame stays in the
  middle, zoom (over each frame's fill), tilt and zoom effect kept, then clamped. For a 16:9 clip that is the
  centre crop of the landscape frame scaled to 1920 high. Offered as a dialog on switching to vertical, with
  "Keep the Vertical Framing" when the vertical one was set before. Clips never framed vertically are cropped
  either way, so "export both" without visiting vertical gives the middle crop.
- A Position slider (left-right) under the clip shows when the clip has room to move sideways.
- The logo: 66 % of the frame width in vertical, 33 % in landscape (the user; `logoWidthLandscape`, nil = 33 %,
  optional so saved settings still read). Reading an FCPXML takes the format from the project's sequence.
- Export both: a save-panel checkbox writes "Name vertical" and "Name landscape" next to each other (FCPXML /
  FCP7 XML, or two .mp4 renders one after the other).

## 2026-12-17 — Trimming the song in the app

- Asked for: 15–20 s reels from 2–4 minute songs, choosing the part of the song in the app. The planner and the
  CLI already had it (`songStartBeat`, `maxLength`, `--song-start-beat`, `--max-length`); the app had no way
  to set them. Now:
  - A **Length** menu in the settings bar (Full length, 10–60 s presets, then a stepper by the second). Saved with
    the reel (it is part of `PlanSettings`) but not remembered for new reels, so a short reel never surprises
    anyone, and tests built on `ReelProject()` don't pick up a limit from the user's defaults.
  - A green **song start** marker at the reel's start on the timeline: drag it along the song and it snaps to the
    nearest beat (or the song's first frame). The cuts keep their lengths in beats and move with it.
  - The waveform dims the song outside the reel. Play started inside the reel stops at its end, and Play at
    the end starts over from the reel's start; started outside the reel the song plays on, so it can still
    be listened through to find the part to use.
- Nothing changed in the export: the FCPXML and the FCP7 XML already start the song at the reel's start and
  end it with the reel, and the video render already fades it out over the reel's last second.
- The user asked for a **Loop** button: listening to the chosen part over and over without moving the playhead to
  the green marker by hand. It plays `playRange` from its start; at its end (or if the playhead falls before its
  start after the start was moved) it seeks back to the start. Play, Stop and Loop again end it.

## 2026-12-17 — Customers: templates and music libraries

- Asked for: templates per customer with the logo and music, to make several reels in a row for one or more
  customers, and a music library per customer listing the songs used before (or added), to rotate among.
- A customer (`ReelCore/Customer.swift`) holds the logo path, `PlanSettings` (without the song start), the format
  and the songs. One JSON file each in Application Support/ReelPrep/Customers (`CustomerStore`), not in the reel's
  saved edit: the reel only remembers which customer it is for (`ReelDocument.customer`).
- The template is saved when asked (New Customer from This Reel, Save … for <name>), not on every change, so trying
  something on one reel doesn't change the customer. The music library, though, updates by itself: songs dropped
  while working for the customer are added, and an export marks the song used.
- Rotation: never-used songs first in the order added, then least recently used; the current song is skipped
  unless it's the only one. "Used" means exported (Export Video or Open in Editor), not just loaded, so trying a
  song doesn't use it up. Each song keeps the beat its last reel started on (`startBeat`), so the chosen part of
  the song comes back with it.
- Clear All while working for a customer starts their next reel (logo, settings, next song), which is what makes
  reels in a row quick. Without a customer it behaves as before.
- `ReelProject.defaults` is now settable so tests use their own UserDefaults suite instead of the user's.

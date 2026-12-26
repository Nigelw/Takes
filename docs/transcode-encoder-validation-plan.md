# Transcode detector validation across encoders

How often does Takes flag a second MP3 encode when the
final file is 320 kbps, and how often does it raise the same flag on a
single encode from a trusted master?

**Start by reproducing the existing LAME results.** Then build LAME 3.92,
LAME 3.96 and Shine for a ten-track pilot.
Keep the detector thresholds fixed throughout this study.

## Starting point

The reference implementation is local commit `320fa44` on
`transcode-detection`. Read `docs/transcode-detection.md` and
`docs/double-mp3.md` at that revision. Run the commands below from a
checkout containing those scripts and the private samples. Record any
changes since that revision before comparing counts.

On 40 verified tracks, the combined MP3 repeat tests caught 34 of 40
LAME 320 → 320 repeats with no trim, 39 with 137 samples removed between
encodes, and **none with one sample removed**. They flagged none of the
40 direct encodes. The next experiment tests how much those results
depend on LAME, the music and the alignment between encodes.

| Material | Use | Limit |
| --- | --- | --- |
| 40 verified lossless tracks | Select 10 for the pilot, then run all 40 as paired controls | Already studied. Three albums contribute 35 tracks. |
| 100 public recordings | Evaluate the frozen plan across independent releases, historical transfers, classical, acoustic and live music | Earlier compression is unknown. The 100 direct MP3 320 checks confirmed successful encoding and decoding only. |
| Existing library MP3s and earlier development excerpts | Identify historical tools to prioritise and investigate unusual results | Tags are clues. The number of previous encodes is unknown. |
| New documented masters and a reserved encoder | Final independent evaluation | Keep out of development until the protocol is locked. |

Keep alternate releases, excerpts and all conversions of one recording
together. Group by album or recording session when splitting the library.
Count the 10 pilot tracks once in the 40. Report the public set separately.

## 1. Reproduce the baseline

- [ ] Record the detector commit, local changes, macOS version, decoder
  and encoder versions, including the LAME library linked to FFmpeg.
- [ ] Confirm the verified folder still contains the same 40 tracks as
  `Private/Transcode verification/phase-verified-scored.jsonl`. Check the
  public manifest at `Private/Transcode verification/Public library/Manifest.jsonl`
  for 68 tracks at 44.1 kHz and 32 at 48 kHz. Use only its sibling folder
  `Ready for Takes` for public inputs.
- [ ] Run the existing checks below. They require the macOS command line
  tools, Python 3, FFmpeg with libmp3lame and both AAC encoders, ffprobe
  and mpg123. Save stderr alongside each result.

```sh
(
set -e
verified="Private/Audio Samples/Quality Analysis Samples/Lossless"
run=$(mktemp -d "Private/Transcode verification/baseline.XXXXXX")
echo "$run"
git rev-parse HEAD > "$run/revision.txt"
scripts/test-double-mp3.py 2> "$run/regression.log"
scripts/double-mp3.py --phase --benchmark "$verified" \
  > "$run/repeats.jsonl" 2> "$run/repeats.log"
scripts/transcode-verify.py --mode mp3-320 "$verified" \
  > "$run/mp3-320.jsonl" 2> "$run/mp3-320.log"
scripts/transcode-verify.py --mode recovery "$verified" \
  > "$run/recovery.jsonl" 2> "$run/recovery.log"
wc -l "$run"/*.jsonl
)
```

**Done when** the same 40 sources each have 20 repeat cases (800 rows),
18 MP3 320 cases (720 rows) and 27 recovery cases (1,080 rows). Check
case IDs and decisions against the earlier results. The saved
`320-verified.jsonl` covers only 14 sources, so compare overlapping rows
and use the research notes for the 40-track totals. Resolve unexplained
changes in direct controls before expanding.

## 2. Build the encoder inventory

The current scripts generate a fixed LAME and AAC matrix. Add a separate
experiment runner that can invoke versioned encoders and pass the same
output files to the existing scanners. Keep the existing benchmarks
reproducible. The order below is a proposal.

| Priority | Tools | Purpose |
| --- | --- | --- |
| First pilot | Installed LAME, LAME 3.92 and 3.96, Shine, Apple and FFmpeg AAC | Compare current and historical versions with another MP3 implementation. Five local files carry each of the two older LAME labels. |
| Historical MP3 | LAME 3.87, 3.90.1, 3.96.1, 3.97, 3.98.4, 3.99.5 and 3.100, then Helix and BladeEnc | Sample several generations. Reserve one independent implementation before looking at scores. |
| Other lossy sources | Fraunhofer FDK AAC, older native FFmpeg AAC, Vorbis and Opus | Check what survives conversion to MP3, FLAC and AAC, including mistaken MP3 or AAC labels. |
| Desktop software | Apple Music MP3, older iTunes MP3/AAC, Fraunhofer MP3, Xing, MusicMatch Jukebox and Nero AAC | Reproduce common import and conversion workflows where a suitable installation is available. |
| Windows | Windows Media Player 9–11 on XP, 12 on Windows 7, and a later Windows setup where available | Test MP3 ripping and lossy WMA separately. Prioritise WMA 128 → MP3 320. |

- [ ] Start with the [LAME archive](https://sourceforge.net/projects/lame/files/lame/),
  [Shine](https://github.com/toots/shine) and [Helix](https://github.com/maikmerten/hmp3).
  Keep builds isolated from system tools. Record source URL, checksum,
  version, build changes, supported settings and exact command or UI preset.
  Mark unavailable versions explicitly. Label modern rebuilds separately
  from period binaries.
- [ ] Identify the encoder behind each application. Two FFmpeg releases
  linked to the same libmp3lame may exercise the same MP3 encoder.
  Record the native AAC version separately. Keep unknown implementations
  labelled unknown.
- [ ] Use an isolated music library for Apple imports. For Windows, use
  licensed installations in an isolated environment. Rip a known test
  audio CD from verified material and compare a WAV rip with the source
  for offsets and processing. Record the Windows build, player version,
  format and quality setting. Track an API encode or FFmpeg WMA simulation
  separately from a [Windows Media Player rip](https://support.microsoft.com/en-us/windows/apps/windowsmediaplayer/burn-and-rip-cds).

**Done when** each pilot tool can reproduce one direct encode and one
conversion, or has a recorded blocker. Continue the available tests while
legacy environments are pending.

## 3. Run the ten-track pilot

Select ten verified recordings across as many albums as possible. Include
quiet, dense, bright and naturally bandwidth-limited passages. Use the
same stereo 16-bit audio from seconds 20–50 for every variant. Decode
each intermediate file afresh. Never use the previous trial's output as
the source for the next bitrate.

### First encode for every available encoder

| Format | Target bitrates in kbps | Additional settings |
| --- | --- | --- |
| MP3 | 64, 96, 128, 160, 192, 224, 256, 320 | LAME V0, V2, V4, V6 or named variable-rate presets |
| AAC and lossy WMA | 64, 96, 128, 160, 192, 256, 320 | Record the exact profile. Keep AAC-LC and HE-AAC separate. |
| Vorbis | 96, 128, 160, 192, 256, 320 | Use the closest quality settings and report achieved rates. |
| Opus | 64, 96, 128, 160, 192, 256 | Record the bitrate mode and sample-rate conversions. |

Use supported settings only. Check the resulting codec, profile, channel
count, sample rate, bitrate, duration and decoder delay or padding.
Capture automatic changes such as a low-rate preset switching to mono.
Record skipped settings and failures. Never silently substitute a preset.

### Matched comparisons

| Trial | Files to make from each passage | What to measure |
| --- | --- | --- |
| Controls | Original, direct FLAC, direct MP3 320 per final encoder, direct AAC 320 and a 32 kHz round trip before a single MP3 320 encode | False alarms and bandwidth warnings caused by filtering |
| Full bitrate sweep | Each first encode → FLAC and → current LAME 320 | Earlier codec evidence and repeat flags by first bitrate |
| Change final encoder | MP3 128, 192, 256, 320 and one variable-rate preset → each available MP3 320 encoder. Include same-encoder pairs and both directions between implementations. | Whether a different final encoder hides or creates repeat evidence |
| Other codecs | AAC 128/256, WMA 128, Vorbis and Opus → each MP3 320 encoder. MP3 128/192/320 → Apple and FFmpeg AAC 320. | Cross-codec detection and mistaken repeat flags |
| Alignment and editing | MP3 128 and 320 → MP3 320 with 0, 1, 47, 137, 288, 529 or 576 samples trimmed between generations. Test −5 dB separately. | Sensitivity to edits and encoder padding |
| Three generations | MP3 128 → 192 → 320 alongside 128 → 320 and 192 → 320 | Whether a repeat remains detectable after another conversion |

Generate temporary files per case. Save a stable case ID, source and
passage hashes, every encoder and setting, measured stream properties,
editing steps, detector revision, raw scores, decisions, errors and timing
in private JSON Lines. Attach the known history after scanning. Support
resuming by case ID and rerun a sample to check repeatability.

**Done when** every planned case has a result, skip reason or error,
each final encoder has matched direct controls, and the pilot yields
runtime and storage estimates for the larger run.

## 4. Freeze and expand

- [ ] Before expanding, save the case list, exclusions, reserved encoder,
  sampling rules and decision thresholds. Keep controls, the full
  first-bitrate sweep and all 320 → 320 pairs. If runtime is high, reduce
  secondary edit combinations first and record the choice.
- [ ] Run the agreed matrix on all 40 verified tracks. Repeat a fixed
  subset on full tracks and later passages to check excerpt sensitivity.
- [ ] Run the frozen matrix on the 100 public tracks. Compare each result
  with its own source and direct control. Flag ambiguous starting files
  separately. A new flag after conversion is measurable even when the
  source history is unknown.
- [ ] Evaluate the reserved encoder on fresh documented recordings once.
  If those results guide tuning, reserve another independent set for the
  revised detector.

**Keep the current format limit.** The supplemental repeat tests score 44.1 kHz
stereo MPEG-1 Layer III with constant 320 kbps frames and no intensity
stereo. Keep 48 kHz results separate. Run applicable native checks there
and record unsupported repeat decisions. A resampled copy is a separate
experiment. It cannot validate native 48 kHz support.

## 5. Report and decide

Report counts and denominators by first and final encoder, bitrate,
sample rate, edit and source group. Start with a table of **direct 320
false flags versus 320 → 320 repeats caught** for each final encoder.

- Separate codec matches, wrong codec labels, bandwidth-only reviews,
  inconclusive results, insufficient audio, unsupported cases and errors.
  Report both repeat tests separately and their combined result. A repeat
  flag on AAC → MP3 is a false MP3 repeat even if AAC was identified correctly.
- Include inconclusive and insufficient results in the supported-case
  denominator. Show unsupported and failed cases alongside it. Never count
  a bandwidth warning as evidence of a second MP3 encode.
- Show uncertainty by independent recording or session. Thousands of
  conversions of 40 tracks still represent 40 tracks. For planning, zero
  false flags in 300 independent representative controls would put the
  one-sided 95% upper bound near 1% for one predefined test.
- Save private case data and publish only aggregate findings and reproducible
  methods. Keep samples, derivatives, paths, third-party binaries and VM
  images out of Git and release bundles. Record rights and provenance in
  the private catalogue.

**Done when** the report identifies which configurations justify an
experimental warning, which need more evidence and which remain unsupported.
Keep results out of automatic ranking and rejection. Any threshold change
starts a new evaluation.

## Open questions to revisit

| When | Decision to make | Working default |
| --- | --- | --- |
| Before the pilot | Which encoder should remain unseen until the final evaluation? | Reserve Helix if available. Otherwise choose another independent implementation before scoring. |
| Before legacy testing | Which original installers, Windows licences, VMs and CD drives are available? Is a historical rebuild sufficient for each question? | Start with source builds. Defer claims about a specific application until its output is tested. |
| After the pilot | Which old FFmpeg AAC versions and desktop presets reflect the collection? How many full tracks and edit combinations fit the time budget? | Use observed tags, pilot cost and coverage gaps to lock the next case list. |
| Before changing support | Should we investigate 48 kHz, near-zero trims, or a change of alignment within one track first? | Measure each gap separately. Keep the current format limits until direct controls pass. |
| Before independent evaluation | What false-warning rate is acceptable for a review-only feature? Where can we obtain independent masters with documented histories? | Set the acceptable rate and sample size together before scoring. Keep the public recordings separate. |
| Before changing the UI | Should WMA, Vorbis or Opus receive named findings? How should Takes present weak or local evidence? | Show only validated codec labels. Preserve an inconclusive outcome and avoid claims about original bitrate or sound quality. |

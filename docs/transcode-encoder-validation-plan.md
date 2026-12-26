# Transcode detector validation across encoders

How often does Takes flag a second MP3 encode when the
final file is 320 kbps, and how often does it raise the same flag on a
single encode from a trusted master?

**The frozen comparison is complete.** All 10,200 verified and 25,500
public cases passed the audit. Read the [results](transcode-encoder-pilot.md)
before starting another run. Prioritise avoiding false warnings, even at
the cost of some missed repeats. Keep the reference detector frozen.
Test changes separately.

## Acceptance target and next steps

**The agreed target is a false-warning rate below 1%** for the
review-only MP3 repeat warning. The current study does not establish
that rate. The verified tracks have already guided development and
the public recordings have unknown histories.

1. Freeze the decision rule, encoder mix and sample size before scoring.
   Use one primary single-encode test per independent, representative
   recording. With zero false warnings, 299 such tests put the one-sided
   95% exact binomial upper bound below 1%. If any warnings occur, report
   the bound for the observed count. Extra encodes of the same music are
   paired checks.
2. Test the Analysis window's timing rule on independent masters. Keep the
   coefficient test. Require the same shift in at least two of four
   passages. Evaluate short clips separately. Include quiet openings
   and changes of timing within a track. Keep the known Shine example
   as a regression check outside the independent count.
3. For the next encoder comparison build the historical LAME versions
   listed in section 2 in a new private run directory. Preserve the
   pilot inventory and case IDs. Include unedited same-version 320
   repeats, both directions across versions and direct controls.
   Keep Helix unscored for the independent evaluation.

## Handoff

Continue work on `transcode-detection`. Merge `27239d7` brought in
the plan and results from `main` and reconciled the identical local
and published detector snapshots. The study used a clean export of
`320fa44` under the private run directory. The [Analysis window](double-mp3.md#how-the-analysis-window-decides)
now requires recurring timing evidence for a shift warning. The aligned
test can still trigger a warning independently. The CLI benchmark and
per-passage thresholds remain unchanged. The experiment scripts,
manifests and logs are local to this Mac and excluded from Git.
Reproducing the study elsewhere requires those files and the private
recordings.

From the repository root, locate the run and check its journals before
starting work.

```sh
cd "Private/Transcode verification/baseline.i7isvq/pilot"
python3 progress.py
```

- Read `Results.md` here and `../README.md` for the baseline. Keep the
  original case lists. Never rerun a freeze command on existing manifests.
- Run `python3 replay_swift.py` to compare the app's Swift decision
  with 1,086 saved measurements. All decisions, confirmed shifts and
  passage starts matched. Run `python3 worker_smoke.py` with the path
  to a Debug build's `Contents/Resources/mp3_repeat.py` to recreate
  the known direct Shine clip, full file and a LAME → Shine repeat.
  The two single encodes were inconclusive and the repeat showed a
  recurring shift of 208 samples. These are regression tests on previously
  studied material. The independent evaluation remains outstanding.
- At 12:47 UTC on 26 December 2026 all jobs had finished. The expected
  journal counts are 2,870 pilot, 7,650 additional verified and 25,500
  public, with zero errors. The pilot includes 320 extra edit cases
  outside the shared matrix. No encodes need repeating.
- All 7,650 cases in `extra/` passed. The other ten tracks are in `rows/`.
  `verified-headlines.csv` pools only the shared 255 cases per track.
  The pilot-only edits remain in the pilot results.
- The 1,200 public controls are included once in the public audit.
  The local reports are `Verified.html`, `Public.html`, `Passages.html`
  and `Report.html`. Read `Results.md` for the underlying CSVs.
- Run `python3 matrix_audit.py verified`, `python3 matrix_audit.py controls`
  or `python3 matrix_audit.py public` after the corresponding stage.
  Check the resulting `*-headlines.csv`, `*-by-case.csv` and `*-paired.csv`.
  The verified audit requires all 10,200 common cases. The public
  summaries compare each case to its own unencoded and direct controls.
- After the public audit run `python3 strata.py public` for the groups
  derived from public controls, `python3 aac_suspects.py` for additional
  checks on AAC conversions, and `python3 matrix_report.py public` for
  the local report. The AAC checks need macOS audio access.
- The additional verified check in `verified-aac/` passed all 200 cases.
  From second 20 to the end, the three AAC → MP3 paths and two direct
  encodes on all 40 tracks produced no opening or confirmed warnings.
  Recheck with `python3 verified_aac.py --audit`.
- Update this checkpoint after each audit. Keep personal filenames,
  per-recording decisions and generated audio private.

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

- [x] Record the detector commit, local changes, macOS version, decoder
  and encoder versions, including the LAME library linked to FFmpeg.
- [x] Confirm the verified folder still contains the same 40 tracks as
  `Private/Transcode verification/phase-verified-scored.jsonl`. Check the
  public manifest at `Private/Transcode verification/Public library/Manifest.jsonl`
  for 68 tracks at 44.1 kHz and 32 at 48 kHz. Use only its sibling folder
  `Ready for Takes` for public inputs.
- [x] Run the existing checks below. They require the macOS command line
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
18 MP3 320 cases (720 rows) and 27 recovery cases (1,080 rows). Match
each source and case to the corresponding file in
`Private/Transcode verification`. Compare decisions and use the research
notes to cross-check totals. Resolve unexplained changes in direct
controls before expanding.

| New output | Earlier results for the same 40 tracks |
| --- | --- |
| `repeats.jsonl` | `phase-verified-scored.jsonl` |
| `mp3-320.jsonl` | `320-music.jsonl` |
| `recovery.jsonl` | `320-recovery.jsonl` |

Reserve `320-verified.jsonl` for `mp3-320-full`. It covers 14 whole tracks
and uses the same case names as the excerpt run. Check the mode and
duration before comparing results.

### Reproduction at 320fa44

The repeat tests reproduced all 800 decisions and the MP3 320 benchmark
reproduced all 720. The recovery run reproduced 1,079 of 1,080 decisions.
All direct controls agreed. One
MP3 256 → Apple AAC 320 result moved from inconclusive to MP3 evidence.
The score changed from 5.98 to 6.01 across the threshold of 6.

In a separate check, byte-identical copies of that AAC file produced
both scores when the filename length or optional comparison argument
changed. A diagnostic build captured different sample values at the
detector input. The largest first-channel difference was 0.000000179
on a scale where 1 is full amplitude. Each of the two sample buffers
consistently produced its corresponding score.

A standalone `AVAudioFile` reader reproduced the same two first-channel
sample hashes without invoking Takes. The same path gave different
hashes when an unused command-line argument was present. Six successive
reads within each process agreed. Four names for the same file,
including names of different lengths, agreed for each argument list.
In this follow-up the instrumented Takes CLI gave one score throughout.
The filename is not a detection input. The reason for the variation in
decoding remains open. Save the exact invocation and repeat
borderline results before comparing AAC encoders. Keep the original
decision in the main results and report the repeat separately.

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

- [x] Build the pilot MP3 tools from the [LAME archive](https://sourceforge.net/projects/lame/files/lame/)
  and [Shine](https://github.com/toots/shine). Leave
  [Helix](https://github.com/maikmerten/hmp3) unscored for now.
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

### Pilot tools checked

LAME 3.92, 3.96 and Shine 4.0.1 were rebuilt locally for Apple Silicon.
They passed a one-excerpt setup check alongside LAME 4.0, Apple AAC and
FFmpeg 9.0.1 native AAC. The check covered 58 direct settings and 11
conversions. All six tools produced repeatable decoded audio on a second
direct 320 kbps run.

On 44.1 kHz input, LAME 3.92 switched to 22.05 kHz at 64 kbps and
32 kHz at 96 kbps. LAME 3.96 switched to 24 kHz at 64 kbps. Three extra
checks confirmed that `--resample 44.1` kept the input rate. Include
both automatic and fixed-rate versions of those presets in the pilot.

## 3. Run the ten-track pilot

Completed 287 cases on each of ten recordings from eight albums.
The [pilot report](transcode-encoder-pilot.md) describes the case
selection, checks, costs and limits.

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

- [x] Before expanding, save the case list, exclusions, reserved encoder,
  sampling rules and decision thresholds. Keep controls, the full
  first-bitrate sweep and all 320 → 320 pairs. If runtime is high, reduce
  secondary edit combinations first and record the choice.
- [x] Run the 12 controls and all 16 MP3 320 → 320 pairs on all 40
  verified tracks. Repeat eight controls and four same-encoder pairs on
  later passages and full-length files for eight tracks.
- [x] Evaluate timing confirmation on 560 full files and 292 short
  files. Keep the discovery track separate. Rerun the audits locally
  with `python3 test_consensus.py`, `python3 confirmation_summary.py --full`
  and `python3 short_summary.py --full`. The aggregate tables are in
  `confirmation/summary.csv` and the short decisions in `confirmation/short.csv`.
- [x] Finish the remaining 227 cases on each of the other 30 verified
  tracks. The frozen expansion retains 1- and 137-sample trims and
  the gain change. The other four trim lengths stay in the pilot.
- [x] Check the public controls. Of 68 recordings at 44.1 kHz, three
  already showed MP3 evidence, one showed AAC evidence and five received
  a bandwidth review. Five recordings accounted for 16 repeat warnings
  in 272 single MP3 encodes. The 32 recordings at 48 kHz had ten
  bandwidth reviews and no codec labels. Their repeat checks are
  unsupported. These observations do not establish source history.
- [x] Recheck the six public recordings with a codec label or repeat
  warning across four longer-file passages per encoder. All five with
  repeat warnings showed recurring timing clues with at least three
  encoders. Preserve these cases in the paired summaries. Keep the
  selected follow-up out of accuracy estimates.
- [x] Run the frozen matrix on the 100 public tracks. Compare each result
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
  conversions of 40 tracks still represent 40 tracks. Compare the
  one-sided 95% upper bound with the agreed target for the primary test.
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
| Before wider use | Does the same timing shift in two passages hold up on independent masters, short clips and quiet openings? | Evaluate separately from the frozen matrix. Treat a lone timing clue as inconclusive. Keep the independent coefficient test. |
| Before interpreting borderline AAC results | Why do byte-identical files produce different native samples? | Preserve both sample buffers and test a fixed decoding path. |
| Before final scoring | Is the reserved Helix encoder available? | Leave Helix unscored. If unavailable, reserve another independent implementation before examining its results. |
| Before legacy testing | Which original installers, Windows licences, VMs and CD drives are available? Is a historical rebuild sufficient for each question? | Start with source builds. Defer claims about a specific application until its output is tested. |
| After the pilot | Which old FFmpeg AAC versions and desktop presets reflect the collection? How many full tracks and edit combinations fit the time budget? | Use observed tags, pilot cost and coverage gaps to lock the next case list. |
| Before changing support | Should we investigate 48 kHz, near-zero trims, or a change of alignment within one track first? | Measure each gap separately. Keep the current format limits until direct controls pass. |
| Before independent evaluation | Where can we obtain independent masters with documented histories? | Select representative recordings and freeze the encoder mix before scoring. Keep the public recordings separate. |
| Before changing the UI | Should WMA, Vorbis or Opus receive named findings? How should Takes present weak or local evidence? | Show only validated codec labels. Preserve an inconclusive outcome and avoid claims about original bitrate or sound quality. |

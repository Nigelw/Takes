# Detecting a second MP3 encode

**Both tests are experimental and available in the Analysis window and CLI.** The coefficient test found a
repeat in 34 of 40 aligned LAME 320 → 320 conversions. A 137-sample trim
between encodes erased every match. The optional [phase search](#phase-search)
recovered 39 of those 40 repeats. With a different trim on each track,
it found 35 of 40. Neither test caught a one-sample trim.

The [native PCM test](transcode-detection.md#mp3-320-as-the-final-encode)
ignores the current codec's grid. Every MP3 already has one. The
[Analysis window](transcode-detection.md#try-it) runs the supplemental
checks when Transcode Detection is enabled. These checks do not affect
quality rankings or rejection.

The app bundles the scanner scripts and C sources. One local Python 3
worker compiles the helpers into a temporary directory for the batch.
It uses the Xcode command line tools and Homebrew installations of
`ffmpeg` and `mpg123` under `/opt/homebrew` or `/usr/local`. The helpers
read the originals without writing audio files. No data leaves the Mac.
The native analysis still works without these dependencies.

## How the Analysis window decides

The aligned coefficient test can flag a possible repeat by itself.
The timing test requires the same shift, in samples, to clear all
thresholds in at least two separate passages. Any two can agree, even
when the first passage suggests a different shift. The report marks
isolated shifts separately. A weak peak at the same offset cannot
confirm a shift. Turning off the timing option leaves the aligned
test enabled.

The app checks up to four 30-second passages starting 2,297 granules
apart. It uses a shorter last passage if at least five seconds remain.
If the second start would leave less than five seconds, the app splits
up to the first 30 seconds into two parts. It rounds the split up to
a 576-sample boundary to preserve the timing grid. Both parts must
contain at least five seconds. Otherwise only the aligned test runs.

The [passage study](transcode-encoder-pilot.md#follow-up-on-560-full-length-files)
explains why this rule replaced the opening-only decision in the app.
The CLI below preserves the original measurements for comparison.

## Aligned coefficient test

Development used the 36 earlier project excerpts. We selected the statistic
and thresholds there, then kept them fixed for the 40 verified tracks.
The verified recordings had already been used in the PCM experiments.
Three albums supplied 35 tracks. These counts describe this collection
and encoding setup. They cannot establish a general false alarm rate.

FFmpeg 9.0.1 extracted seconds 20–50 of each 44.1 kHz stereo FLAC as
16-bit PCM. Every MP3 encode used libmp3lame. Each repeat used a fresh
16-bit decode of the first encode. All final MP3s in the table are CBR
320 kbps. The two columns measure different outcomes on matched cases.
The app flags bandwidth for review. The CLI suggests a possible repeat.

| First step | App bandwidth reviews | CLI repeat flags |
| --- | ---: | ---: |
| None | 0/40 | 0/40 |
| Resample to 32 kHz and back | 13/40 | 0/40 |
| MP3 128 | 37/40 | 40/40 |
| MP3 160 | 34/40 | 40/40 |
| MP3 192 | 9/40 | 40/40 |
| MP3 256 | 3/40 | 40/40 |
| MP3 V0 | 0/40 | 40/40 |
| MP3 320 | 0/40 | 34/40 |

The CLI also flagged none of the 40 FFmpeg AAC 128 → MP3 320 cases and
none of the 40 AAC 256 → MP3 320 cases. These are prior lossy encodes,
but neither contains an added MP3 generation before the final encode.
All unflagged cases above were inconclusive.

### Alignment matters

| Change before final MP3 320 | MP3 128 first | MP3 320 first |
| --- | ---: | ---: |
| None | 40/40 | 34/40 |
| Gain −5 dB | 40/40 | 38/40 |
| Trim 576 samples (one granule) | 40/40 | 37/40 |
| Trim 137 samples | 0/40 | 0/40 |

For an additional check, we re-encoded 67 existing 44.1 kHz stereo MP3s.
The two 48 kHz sources were outside the test. FFmpeg reported a skip of
1,105 samples in the first packet of 22 files. The other 45 had no reported
skip. These trials change the input **before** creating a new MP3.

| Start of 30-second input to LAME | Skip reported | No skip reported |
| --- | ---: | ---: |
| Start of decoded PCM | 22/22 | 0/45 |
| Remove another 1,105 samples | 0/22 | 43/45 |
| Start at 20 seconds | 0/22 | 0/45 |

The no-skip group included two insufficient results at each of the first
two offsets and one at 20 seconds. Counts include them in the denominator.
At 44.1 kHz, 20 seconds is 882,000 samples, which shifts the phase by
144 samples modulo 576. The 1,105-sample check was exploratory, prompted
by the first-packet metadata. It does not recover the history of an
existing misaligned encode. The original files' earlier history is unknown.

### Other final rates

For 320 → 192 the ratios ranged from 0.904 to 0.993. Direct 192 controls
ranged from 0.891 to 0.958. The considerable overlap makes this a poor
candidate for detecting downward conversions. The CLI reports unsupported
for both sets and retains the raw measurements for comparison.

### How the coefficient statistic works

[Bianchi et al. (2014)](https://link.springer.com/article/10.1186/1687-417X-2014-10)
compared coefficient histograms with a simulated single encode. The local
[C scanner](../scripts/analysis-cli/mp3-pairs.c) instead compares counts
within each scalefactor band, without a reference encode.

1. Use [mpg123's Layer III decoder data](https://github.com/madebr/mpg123/blob/master/src/libmpg123/layer3.c)
   to undo mid/side mixing where present, remove gain and scalefactors,
   and raise the absolute value to the 3/4 power. Discard a band if any
   magnitude is more than 0.02 from an integer or outside the valid range.
   This guards against precision loss, particularly on quiet side channels.
2. Make a separate histogram `h` for each channel, granule and long
   scalefactor band 0–17, below approximately 9.1 kHz. Skip short and mixed
   blocks. For magnitudes `k` from 4 through 254, add `h[k] × (h[k] − 1)`
   to the equal-pair count and `h[k] × (h[k−1] + h[k+1])` to the adjacent
   count. Pool counts across bands only after counting pairs.
3. Compute twice the equal count divided by the adjacent count. Smooth
   local histograms tend toward 1. A second quantization on the same grid
   can concentrate values at a few integers and leave gaps between them.
   Require at least 1.12 overall and 1.08 in both even and odd frames.
   These empirical cutoffs do not give probabilities or the first bitrate.
4. Read at most 4,000 frames (about 104 seconds). Require at least 200
   frames and, per alternating group, 1,000 usable bands, 25,000 counted
   pairs, a nonzero adjacent count and at most one discarded band per
   hundred usable bands. Otherwise return insufficient.

Only 44.1 kHz stereo MPEG-1 Layer III with constant 320 kbps frames in
the scanned portion receives a decision. Intensity stereo is unsupported.
An inconclusive result cannot certify a single encode. A positive result
cannot establish an original rate, source quality or an audible difference.

## Phase search

An MP3 granule spans 576 samples. If 137 samples are removed between
gapless encodes, the earlier grid should peak at phase 439. The scanner
sees only the final MP3. The benchmark attaches the expected phase after
scanning so we can check whether a flag identified the right grid.

### Results on the 40 verified tracks

All 800 fixed cases used the same excerpts as the aligned test. Each
trim removed samples from the decoded first MP3 before the final LAME
320 encode. The table counts repeat flags from either test. Only the
coefficient test found the aligned cases. Every flag after a nonzero
trim identified the exact expected phase.

| Samples removed | MP3 128 → 320 | MP3 320 → 320 |
| ---: | ---: | ---: |
| 0 | 40/40 | 34/40 |
| 1 | 0/40 | 0/40 |
| 47 | 40/40 | 39/40 |
| 137 | 40/40 | 39/40 |
| 288 | 40/40 | 38/40 |
| 529 | 40/40 | 39/40 |

At a 137-sample trim the search also found **40/40 each** after MP3
160, 192, 256 and V0. Neither test flagged any of the 40 direct encodes,
40 filtered controls or 80 AAC 128/256 → MP3 320 cases. The AAC cases
test specificity to MP3. They do contain an earlier lossy encode.

For a separate **320 → 320 sweep**, we divided the 576 positions into
40 intervals and assigned one midpoint per track in sorted path order.
The search found 35/40, all at the expected phase. Trims of 7 and 568
fell inside the exclusion around zero. The other misses were 64, 338
and 352 samples. The sweep changes the offsets on the same recordings.
It adds no independent masters.

### Existing MP3s re-encoded at 320

We repeated the three start positions on the same 67 library MP3s.
Phase predictions use `(1105 − reported skip − trim) mod 576`, assuming
zero skip when absent. This describes the newly added LAME conversion.
An older grid can also survive in the input.

| Input start | Coefficient alone | Either test | Shift flags at predicted phase / all shift flags |
| --- | ---: | ---: | ---: |
| Start of decoded PCM | 22/67 | 67/67 | 44/50 |
| Remove another 1,105 samples | 43/67 | 66/67 | 21/30 |
| Start at 20 seconds | 0/67 | 66/67 | 65/66 |

The number of repeat flags overstates how often we found the newly
added conversion. In 14 cases predicted to be aligned, the phase test
also found a different grid. One file already showed a peak at 81
before conversion. Its 20-second re-encode peaked at 466, consistent
with the original peak moving by the predicted 385 samples. We cannot
tell how that peak originated.

Among nine eligible original 320 files, three showed a second grid.
We checked four passages per file, starting 2,297 granules apart to
preserve phase. Two files repeated the same peak in all four passages
and one in two. The remaining six never crossed the threshold. These
are review candidates with unknown history.

### How the phase search works

1. [Generate long-block responses](../scripts/mp3_phase.py) by decoding
   synthetic mono MP3 frames with one active spectral line each. Use
   FFmpeg for both these responses and the file under test. Keep the
   final decoder's padding so the current grid stays at phase zero.
2. The [C helper](../scripts/analysis-cli/mp3-phase.c) takes 256 evenly
   spaced windows from the first 30 seconds. For every possible phase,
   project stereo PCM onto the 1,632-sample responses. Examine left, right,
   mid and side to cover both stereo coding modes.
3. Count small magnitudes at lines 40–502 relative to the sum of the two
   adjacent magnitudes. Give one point below 15% and another below 7.5%.
   Require a neighboring sum above 0.00005. A window counts toward support
   when at least 100 positions per phase on average pass this floor.
   Require five seconds and at least 32 supported windows in each of the
   two alternating groups.
4. Search phases 16–560. Exclude the area around zero where the final
   grid dominates. Compare each count to the mean at distances 2–8
   samples on either side. Standardize both the raw counts and these
   local differences using the mean and population standard deviation
   across the search range.
5. Direct encodes sometimes produce strong local peaks at multiples of
   32, especially 288. Admit those positions only with a raw score of at
   least 6. Pick the strongest remaining local peak. Require a local
   score of at least 6 overall and 3 in each alternating group at that
   position, plus a raw score of at least 2. These are empirical scores.
   A value of 6 has no calibrated probability interpretation.

The earlier 36 excerpts and synthetic noise were used for development.
An initial check also required a strong peak at zero. Pink noise and
low-rate MP3s showed that the earlier grid can dominate that peak. We
dropped the check before inspecting the verified results and rescored
the saved measurements. The bitstream already identifies the final codec.

## Reproduce

The [scanner](../scripts/double-mp3.py) builds a temporary executable with
a C compiler and libmpg123 (tested with 1.33.7 and decoder analysis enabled).
It uses `brew --prefix mpg123` unless `MPG123_PREFIX` points to the library
installation. Generating conversions also needs FFmpeg with libmp3lame
and ffprobe. The optional phase search needs FFmpeg and Apple's Accelerate
framework. Audio intermediates are temporary. JSON Lines include private
paths. The summary goes to stderr.

```sh
scripts/test-double-mp3.py
scripts/double-mp3.py song.mp3
scripts/double-mp3.py --phase song.mp3
scripts/double-mp3.py --passages song.mp3
samples="Private/Audio Samples/Quality Analysis Samples"
scripts/double-mp3.py --benchmark "$samples/Lossless" > Private/pairs.jsonl
scripts/double-mp3.py --reencode "$samples"/{Live*,Low*,Old*,Original*,Questionable*,Tape*,Vinyl*} > Private/pairs-library.jsonl
scripts/double-mp3.py --phase --benchmark "$samples/Lossless" > Private/phase.jsonl
scripts/double-mp3.py --sweep "$samples/Lossless" > Private/sweep.jsonl
scripts/double-mp3.py --phase --reencode "$samples"/{Live*,Low*,Old*,Original*,Questionable*,Tape*,Vinyl*} > Private/phase-library.jsonl
```

In the CLI with `--phase`, `pairsFinding` records the original decision and
`phase.finding` records the shifted-grid decision. Either positive produces
`possible-repeat`. Both tests must lack support to return `insufficient`.
Treat `phase.peak` as a candidate only. The summary counts wrong phases as
a subset of shift flags. In benchmark mode the option selects the trim
tests in place of the aligned test matrix. The separate `--sweep` mode
enables phase search automatically. For original MP3s, `--passages`
reports three further windows in `laterPassages` without changing the
first decision. Windows with fewer than five seconds return insufficient.

Use a different output filename to keep previous runs. Before relying on
these findings, test unfamiliar encoders, independent direct masters,
more sparse or tonal material, resampling and edits that change phase during
a recording. A standalone implementation would need a coefficient reader
that can ship with the app.

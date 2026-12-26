# Transcode detection findings and next steps

**Keep the detector in experimental Analysis and prioritize lossless files.**
Takes can flag traces of MP3 and AAC compression that deserve a closer look.
It cannot certify a lossless source, establish whether a whole mix or one
sample passed through a codec, or tell which version sounds better.

## Findings

| Question | What the experiments found | What Takes should report |
| --- | --- | --- |
| Can a lossless file reveal a lossy source? | Across 19 music excerpts, the detector identified all 19 MP3 and all 19 AAC round trips at 128 kbps. At 320 kbps it missed 8 MP3 and 6 AAC round trips. | Name the possible codec when the pattern repeats. Leave the source unresolved when no pattern survives. |
| Can a lossy file reveal an earlier encode? | The first experiment found the earlier codec in 37 of 38 MP3 ↔ AAC conversions from 128 to 320 kbps. In the [encoder comparison](#encoder-comparison), MP3 128 survived in 36/36 Apple AAC 256 files and 8/36 FFmpeg AAC 256 files. | Show the suspected earlier codec separately from the current codec. Detection depends on the final encoder. |
| Can it detect repeated use of the same codec? | The app's bandwidth check flagged 0/40 MP3 320 → 320 examples. The [CLI experiments](double-mp3.md) found 34/40 aligned repeats, 39/40 after a 137-sample trim and 35/40 with a different trim per track. Both missed every one-sample trim. | Show both tests as experimental evidence for review. A cutoff alone cannot identify a previous encode or its bitrate. |
| Does a person need to inspect every spectrogram? | The detector can prioritize files for review. Neither a cutoff nor a visual inspection alone establishes the recording history. | Explain the evidence and show where to look. Compare with a trusted copy of the same master when available. |

**The largest unknown is how often Takes flags an untouched master.**
None of the 40 verified FLAC originals triggered a codec match or a
bandwidth warning. Just three albums contributed 35 of those tracks.
The earlier 36 FLAC excerpts have unknown history and overlap the
[initial experiment](#local-measurements). These samples cannot establish
an overall accuracy rate. The often-cited 99% result
from the 2009 paper applies to a [narrower MP3 task](#what-the-research-supports).

## Recommended next steps

1. **Measure false alarms on known sources before tuning further.** Freeze
   the current thresholds. Start with lossless session exports or recordings
   with a documented signal chain. Include sparse music, analog transfers,
   deliberate lowpasses and sample-rate conversions. Keep all versions of
   each recording together when splitting development and evaluation sets.
   Report codec matches, review flags and abstentions separately. As a
   planning example, zero false matches in 300 independent, representative
   controls would put the one-sided 95% binomial upper bound just below 1%
   (`1 − 0.05^(1/300)`). Multiple excerpts of one master do not provide
   independent controls.
2. **Investigate the encoder difference.** Repeat the matched AAC test on
   unrelated recordings at several rates. Check how often each encoder
   changes the location and contrast of the MP3 peak. Recheck borderline
   decisions on aligned excerpts to separate padding from decoder effects.
3. **Test where detection breaks.** Prioritize high-rate MP3 at 48 kHz
   and unfamiliar MP3 encoders. Repeat the paired experiment with
   resampling, EQ, noise and edits *after* encoding. Include masters with
   one lossy stem to see how often a local trace affects the whole-file
   result. Compare the broad and upper-band MP3 tests on the same withheld
   recordings. Keep the upper-band test only if its extra detections justify
   any increase in false alarms. Test Opus and Vorbis separately before
   extending the codec labels.
4. **Make flagged files easier to inspect.** Retain timestamps and the
   distribution of matches across excerpts. Link the result to representative
   passages in the spectrogram. Show whether evidence persists throughout
   the recording or occurs in just one section. Keep the result out of
   automatic ranking and rejection.
5. **Validate [double MP3 detection](double-mp3.md) across encoders.**
   Keep the coefficient and phase thresholds fixed. Prioritize independent
   direct 320 kbps encodes, shifts close to zero, changes of phase within
   a file and other final encoders. Test 48 kHz separately before extending
   the supported format.

## Try it

Open **Help → Debug → Analysis** (⌘⌥Z). Add or drop audio files or
folders. The source list expands subfolders and ignores duplicate paths
and symlinks to files already listed. Choose **Transcode Checks Only** to
enable Transcode Detection and MP3 Bitstream Inspection. Add **Spectrogram**
for visual review. Click **Analyze** to run the batch. Each file gets its
own report. Select a row to read it while the rest run.

The native analysis uses AVFoundation and Accelerate. For eligible
44.1 kHz stereo CBR 320 kbps MP3s, Transcode Detection also runs the
[aligned and shifted checks](double-mp3.md). This extra step uses local
Xcode command line tools, Python 3, FFmpeg and mpg123. If the tools are
missing, the report explains why the extra checks are unavailable. The
other analyses can still run.

**Check MP3 timing across multiple passages** is on by default. A timing
warning requires the same shift in at least two passages. An isolated
shift stays visible in the report without triggering a warning. Short
clips use two shorter passages when there is enough audio. Turn this
option off to skip the timing search. The aligned check still runs and
can raise a warning on its own. See the [passage study](transcode-encoder-pilot.md#follow-up-on-560-full-length-files)
for the tradeoff and limitations.

**Stop** leaves completed reports in place. Use **Choose Analyses** to
resume pending files or reanalyze the whole list. New files added during
a run join the end of that batch. Removing a row or clearing the list
leaves the files on disk. Analysis never changes playback, the playlist,
comparison rankings, tags or rejection state.

For local batch work, run these commands from the checkout with Xcode,
Python 3, FFmpeg and ffprobe available. The scanner decodes one file at
a time to temporary float PCM using FFmpeg and passes the original codec
and bitrate to the same Swift analyzer. It prints tab-separated results.
The temporary directory is removed at exit.

```sh
scripts/transcode-scan.py track.flac song.m4a song.mp3
scripts/transcode-scan.py --benchmark
scripts/transcode-scan.py --paired "path/to/a/music-file.flac"
```

The benchmark synthesizes a stereo signal and checks known encoding chains.
The paired mode takes seconds 20–50 from each input, so use tracks at least
50 seconds long. It prints the control first, then the round trips, direct
320 kbps files and double encodes. For the native decoder and the full
analysis report use `scripts/analysis-benchmark.sh analyze FILE…`.

For the larger experiments, use [transcode-verify.py](../scripts/transcode-verify.py)
with an FFmpeg build that includes `libmp3lame`, `aac` and `aac_at` on macOS.
These commands use the local project collection. Substitute other folders
of stereo tracks at least 50 seconds long as needed.

```sh
samples="Private/Audio Samples"
scripts/transcode-verify.py --exclude "AI-Generated Samples" \
  "$samples/Quality Analysis Samples" > Private/library.jsonl
scripts/transcode-verify.py --mode paired --exclude "Quality Analysis Samples" \
  "$samples" > Private/paired.jsonl
scripts/transcode-verify.py --mode cross --exclude "Quality Analysis Samples" \
  "$samples" > Private/cross.jsonl
verified="$samples/Quality Analysis Samples/Lossless"
scripts/transcode-verify.py --mode mp3-320 "$verified" > Private/mp3-320.jsonl
scripts/transcode-verify.py --mode recovery "$verified" > Private/recovery.jsonl
```

The script skips byte-identical inputs, writes temporary audio per worker
and prints native counts and decoder disagreements to stderr. Each JSON
line includes a private source path, case, expected family (null when
unscored), native timing and grid scores. Count a hit only when the expected
family matches. Use `--jobs 1` to run serially.

- `mp3-320` checks seconds 20–50. Substitute `mp3-320-full` to process whole
  tracks. Both compare native decoding with FFmpeg. Each run checks a
  direct LAME 320 encode, its decoded WAV, a bandwidth-limited direct
  encode and 14 re-encodes. The script verifies the final MP3 rate with
  ffprobe. A case such as `after-lame128` means MP3 128 → MP3 320.
- `recovery` checks the full FLAC original, then uses the same 30-second
  excerpts for FLAC and AAC destinations. It uses native analysis only.
  The final AAC target is 320 kbps. Consult the recorded stream bitrate
  for the achieved rate. Each conversion starts from the source or a
  fresh decode of the specified first encode.

| Result | Interpretation |
| --- | --- |
| Evidence | A periodic pattern survived at the same offset in two groups of excerpts. The suggested codec is a hypothesis. |
| Review | A measured edge deserves a look. The grid test did not establish a prior codec. |
| Inconclusive | No strong match. A high-quality encode, untested codec or later processing can escape detection. |
| Insufficient | Unsupported format or sample rate, short file, or too few active excerpts for one or more tests. |

For visual review, compare several bright passages with the same frequency
and dB scales. Look for intermittent gaps and isolated patches below a
persistent edge. A smooth rolloff, silence above 16 kHz, or energy reaching
Nyquist cannot settle provenance. A sharp edge may come from a sample-rate
converter, the master or encoder settings. Changes partway through can
reflect an edit or a lossy sample. When possible, compare the same passage
with a trusted copy of the same master. A spectrogram can supply context
but rarely establishes the order of processing steps.

## What the research supports

- D’Alessandro & Shi (2009), [local paper](MP3%20Bit%20Rate%20Quality%20Detection%20Paper.pdf),
  sections 2–3 and tables 1–2. The authors encoded 2,512 CD-quality songs
  from 94 artists using LAME 3.97. An SVM used 100 spectral features around
  16–20 kHz. Each of five splits used 500 training songs and 2,012 test
  songs for bitrate classification. Five-class accuracy was 97%. In the
  upcoding test, 99.3% of 128→320 and 99.4% of 192→320 MP3s were assigned
  their original rates. Direct 320s were identified at 98.8%. There was no
  untouched-PCM class, other encoder or AAC test. Those rates do not measure
  the probability that a particular FLAC came from MP3.
- [Derrien (2019)](https://aes.org/publications/elibrary/elibrary-page/?id=19892)
  studied the lossless-file question directly, using transform quantization
  traces and 1,576 files with iTunes AAC. His result motivates looking below
  the lowpass edge. This implementation uses its own sparsity statistic.
- [Hennequin, Royo-Letelier & Moussallam (2017)](https://dihana.cps.unizar.es/proceedings/ICASSP/2017/pdfs/0000726.pdf)
  used a CNN to recognize spectrogram patterns across codecs. They discuss
  gaps, discontinuities and the sensitivity of frame alignment to edits.
- [Koops, Micchi & Quinton (2024)](https://arxiv.org/html/2407.21545v1)
  show why tests need unfamiliar encoder settings. At an 18 kHz cutoff the
  unmodified model averaged 29.5% on lossy examples and the model trained
  with random high-frequency masking reached 95.6% (table 2). Sparse music
  and AAC remained challenging.
- [Bianchi et al. (2013)](https://flore.unifi.it/handle/2158/811907)
  studied double MP3 encoding using the statistics of quantized coefficients
  in the MP3 stream. The [local prototype](double-mp3.md) uses its own
  coefficient statistic. A single grid is already expected after the last encode.

## Implementation

[TranscodeDetector.swift](../Sources/Takes/Analysis/TranscodeDetector.swift)
samples up to 48 evenly distributed excerpts per grid from channel one in
the normal streaming pass. Each covers three hops, so every offset can be
tested with a two-hop sine window. Hop-aligned starts make a constant trim
harmless. The analyzer skips excerpts below −80 dBFS RMS and requires at
least 16 active excerpts. It supports 44.1 and 48 kHz files at least two
seconds long. PCM, FLAC and ALAC are tested for both families. For MP3 or
AAC-LC only the other family is tested.

For each offset, the modified discrete cosine transform (MDCT) is computed
by folding the window and applying a DCT-IV. The 1,024-sample hop models
AAC long blocks. The 576-sample hop approximates MP3 granules and omits the
polyphase bank and alias reduction. Short windows, other window shapes,
other codecs and original bitrate estimation are outside the experiment.

The broad test counts bins between 6.25% and 80% of Nyquist whose magnitude
is below 1/40 of the sum of the two neighboring magnitudes. Their sum must
exceed 0.002 in transform units. The second MP3 test uses 70–93% and 1/12
to catch weaker gaps in high-rate encodes. The CLI marks it MP3-high.
The detector standardizes the peak count against the offset distribution.
It requires a contrast of at least 6 and a contrast of at least 3 at that
same offset in both alternating groups. These are empirical thresholds.
Offsets are correlated and selected by search, so the numbers are neither
probabilities nor calibrated significance levels.

With no match, an edge below 91% of Nyquist in a lossless file triggers
review. In stereo lossy files at roughly 250 kbps or above the edge must
be below 18.5 kHz and at least 1.5 kHz below any declared MP3 lowpass.
The bitrate estimate can include metadata. A weak cutoff is ignored.

## MP3 320 as the final encode

**The app's PCM test can identify an earlier AAC pattern in an MP3. It
cannot identify an earlier MP3 generation.** A narrow bandwidth warning can help find
lower-rate sources, but filtering alone can produce the same warning.

The supplemental [phase search](double-mp3.md#phase-search) found 66 of 67
existing MP3s re-encoded at 320 from a 20-second start. In 65 it identified
the predicted earlier grid. It also flagged three of nine original 320
files with unknown histories. That evidence warrants review and cannot
establish the number of encodes or the original bitrate.

The verified set contained 40 stereo 16-bit, 44.1 kHz FLAC tracks.
Seconds 20–50 gave 40 distinct PCM excerpts. Each first encode started
from the same excerpt. FFmpeg decoded each to 16-bit PCM before the final
LAME encode. ffprobe confirmed 320 kbps on every final MP3. The detector
and thresholds stayed fixed. Counts use the native macOS path.

| Source before MP3 320 | AAC match | Review only | Inconclusive |
| --- | ---: | ---: | ---: |
| Direct from lossless | 0 | 0 | 40 |
| Direct after 32 kHz round trip | 0 | 13 | 27 |
| LAME MP3 128 | 0 | 37 | 3 |
| LAME MP3 160 | 0 | 34 | 6 |
| LAME MP3 192 | 0 | 9 | 31 |
| LAME MP3 256 | 0 | 3 | 37 |
| LAME MP3 320 | 0 | 0 | 40 |
| LAME MP3 V0 | 0 | 0 | 40 |
| Apple AAC 128 | 40 | 0 | 0 |
| Apple AAC 192 | 39 | 1 | 0 |
| Apple AAC 256 | 10 | 0 | 30 |
| Apple AAC 320 | 0 | 0 | 40 |
| FFmpeg AAC 128 | 40 | 0 | 0 |
| FFmpeg AAC 192 | 35 | 0 | 5 |
| FFmpeg AAC 256 | 11 | 0 | 29 |
| FFmpeg AAC 320 | 1 | 0 | 39 |

AAC rates are targets. The one match at FFmpeg AAC 320 came from a stream
that averaged 240 kbps. Its contrast was 6.33 natively and 5.97 with
FFmpeg decoding, on opposite sides of the threshold. In total, 9 of 720
decisions differed between decoders across the 18 cases per excerpt.

The first 14 verified tracks also ran in full. Direct encodes, 320 → 320
and V0 → 320 all returned inconclusive on every track. MP3 128, 160, 192
and 256 → 320 prompted 13, 11, 5 and 0 reviews respectively. A single
MP3 320 decoded to WAV matched the MP3 grid on 8 of 14. These tracks are
a subset of the 40, so the checks do not add independent examples.

The [earlier 36 excerpts](#encoder-comparison) provide a separate check.
Direct MP3 320 drew two reviews. The same two excerpts drew reviews after
320 → 320. MP3 128, 160, 192 and 256 → 320 drew 30, 20, 10 and 3 reviews
respectively, including both direct warnings each time. A 32 kHz round
trip before a single encode drew 25 reviews. In the existing lossy library,
24 of 69 MP3 → 320 conversions drew reviews. Two retained an AAC pattern
already present in the input. Neither exposed the extra MP3 generation.

### FLAC and AAC destinations on the verified set

Takes returned inconclusive on all 40 full FLAC originals. Each of the
40 excerpts also went through each encoder at four rates and back to
16-bit FLAC. The table gives **correct codec matches** out of 40 at each
nominal rate. No other codec matched.

| First encoder → FLAC | 128 | 192 | 256 | 320 |
| --- | ---: | ---: | ---: | ---: |
| LAME MP3 | 40 | 38 | 20 | 21 |
| Apple AAC | 40 | 40 | 40 | 39 |
| FFmpeg AAC | 40 | 39 | 35 | 21 |

For MP3 320 → FLAC the other 19 results were eight reviews and 11
inconclusive. The same samples in WAV gave identical decisions. This is
a different test from MP3 320 → MP3 320. Only the lossless destination
allows Takes to attribute the MP3 pattern to an earlier encode.

The final AAC encoder also affected how often the detector recognized
an MP3 source. The following cells give **MP3 matches / review only /
inconclusive** for nominal 320 kbps AAC-LC. Neither encoder drew a match
or review on a direct conversion from the verified excerpts.

| First LAME encode | Apple AAC 320 | FFmpeg AAC 320 |
| --- | ---: | ---: |
| MP3 128 | 40 / 0 / 0 | 37 / 3 / 0 |
| MP3 192 | 23 / 4 / 13 | 4 / 6 / 30 |
| MP3 256 | 11 / 2 / 27 | 0 / 2 / 38 |

For AAC → AAC using the same encoder twice, the detector cannot identify
the first AAC generation. At 128 → 320 the bandwidth test prompted 35
reviews with Apple and 33 with FFmpeg. At 192 → 320 each produced one
review, and at 256 → 320 neither produced any. No AAC → AAC case matched
MP3. No verified excerpt returned insufficient in these experiments.

## Local measurements

FFmpeg 9.0.1, libmp3lame and native FFmpeg AAC, nominal kbps. Music inputs
were 30-second stereo excerpts from project FLAC samples, converted to
44.1 kHz 16-bit PCM before encoding and decoded to 16-bit PCM afterward.
Five duplicate controls were removed by matching file contents. The
original mastering history is unknown. No control was flagged by a grid.
This cannot establish a population false-positive rate. The first 12
examples informed the upper-band MP3 probe. The other seven were checked
after selecting the thresholds. The collection includes related recordings.

| Known added encode | Development | Additional | Combined grid matches |
| --- | ---: | ---: | ---: |
| No added encode | 0/12 | 0/7 | 0/19 |
| MP3 128 | 12/12 | 7/7 | 19/19 |
| MP3 320 | 7/12 | 4/7 | 11/19 |
| AAC 128 | 12/12 | 7/7 | 19/19 |
| AAC 256 | 12/12 | 6/7 | 18/19 |
| AAC 320 | 10/12 | 3/7 | 13/19 |

The broad probe alone missed all 12 development MP3 320 examples.
Separately, 17 existing 128/160 kbps-folder MP3 excerpts and nine iTunes
AAC excerpts decoded to PCM all matched their respective grids. They are
known positives and say nothing about false alarms.

For the second question, the same 19 controls were encoded directly at
320 kbps or first encoded at 128, decoded to 16-bit PCM and encoded again.

| Chain | Earlier codec pattern | Bandwidth review only | Inconclusive |
| --- | ---: | ---: | ---: |
| Direct MP3 320 | 0 | 1 | 18 |
| Direct AAC 320 | 0 | 1 | 18 |
| MP3 128 → AAC 320 | 18 | 1 | 0 |
| AAC 128 → MP3 320 | 19 | 0 | 0 |
| MP3 128 → MP3 320 | 0 | 15 | 4 |
| AAC 128 → AAC 320 | 0 | 8 | 11 |

The same-codec rows show why a review flag cannot be treated as detection.
Two direct encodes received the same flag. The experiment does not address
equal-rate re-encoding, downward transcodes or arbitrary chains.

The synthetic benchmark found 128, 192 and 256 kbps sources for both codecs
in FLAC and missed both 320s. A 137-sample trim and −5 dB gain preserved
both 128 kbps matches. A 32 kHz resampling round trip triggered only review.
In the existing corpus, added hiss masked the AAC pattern in music, and
sparse MP3 percussion retained only a measurable cutoff.

## Encoder comparison

The follow-up kept the detector and thresholds at `7b3fb56`. FFmpeg 9.0.1
decoded seconds 20–50 to stereo 16-bit PCM. Removing 21 byte-identical
copies from 57 project music FLACs left 36 distinct excerpts. Many are
different mixes of the same songs. These are paired observations, with
overlap with the earlier set, so do not add the two studies' counts.

**Changing the last AAC encoder changed whether Takes found the earlier
MP3.** At 44.1 kHz, all 36 LAME 128 kbps round trips matched MP3 before
the AAC step. Both AAC encoders received the same decoded MP3 samples.
Each also received the original excerpt as a direct control. Median AAC
stream rates after MP3 were 256 kbps for Apple and 257 kbps for FFmpeg.

| AAC-LC at nominal 256 kbps | MP3 match | Review only | Inconclusive |
| --- | ---: | ---: | ---: |
| Direct to Apple AudioToolbox | 0 | 1 | 35 |
| Direct to FFmpeg AAC | 0 | 0 | 36 |
| MP3 128 → Apple AudioToolbox | 36 | 0 | 0 |
| MP3 128 → FFmpeg AAC | 8 | 22 | 6 |

Both decoders gave the same decisions on these files. The results measure
survival of a particular pattern. They say nothing about audible quality
or which encoder better preserves the music.

### Lossless round trips

Each cell gives **codec matches / review only / inconclusive** out of 36.
All sources started at 44.1 kHz. The 48 kHz arm resampled *before* encoding.
FFmpeg decoded each encode to 16-bit WAV. Neither control adds a lossy
codec. The filtered control goes through 32 kHz and back.

| Added processing | 44.1 kHz | 48 kHz |
| --- | ---: | ---: |
| None after rate selection | 0 / 1 / 35 | 0 / 3 / 33 |
| 32 kHz round trip | 0 / 23 / 13 | 0 / 21 / 15 |
| LAME MP3 320 | 17 / 2 / 17 | 8 / 6 / 22 |
| LAME MP3 V0 | 21 / 1 / 14 | 25 / 0 / 11 |
| Apple AAC 256 | 36 / 0 / 0 | 36 / 0 / 0 |
| FFmpeg AAC 256 | 34 / 0 / 2 | 36 / 0 / 0 |

The broad MP3 probe alone found 2 of 36 LAME 320 examples at 44.1 kHz
and 4 of 36 at 48 kHz. The upper band added 15 and 4 respectively.
Keep it for experimental use. The controls here cannot establish its
false alarm rate on independent masters.

### Existing music library

The Quality Analysis Samples collection contained 69 MP3 and 22 AAC-LC
music files outside the generated fixtures. All 91 excerpts were distinct.
Two MP3s were 48 kHz and the rest of the library was 44.1 kHz. Only the
current codec is known. The table scores that codec after decoding to WAV
or encoding the excerpt with a different codec at its original sample rate.

| Chain | Expected match | Other family | Review only | Inconclusive |
| --- | ---: | ---: | ---: | ---: |
| MP3 → WAV | 63 | 2 | 2 | 2 |
| AAC → WAV | 22 | 0 | 0 | 0 |
| MP3 → Apple AAC 256 | 44 | 0 | 6 | 19 |
| MP3 → FFmpeg AAC 256 | 12 | 0 | 17 | 40 |
| AAC → LAME 320 | 6 | 0 | 0 | 16 |
| AAC → LAME V0 | 2 | 0 | 0 | 20 |

All six MP3 misses on WAV came from the ten 320 kbps inputs. In two,
Takes found an AAC pattern instead, also present in the full MP3. A match
can point to a different generation of the recording. Same-codec
re-encodes remain unscored because the last encode explains its own grid.

### Decoder comparison

Each case ran through AVFoundation and again on an FFmpeg float decode
with the same original metadata and bitstream inspection. Agreement means
the same finding and matched families. Scores, padding and offsets can
differ. Both paths agreed on 1,299 of 1,302 cases including repeated
material. No case returned insufficient. This measures reproducibility,
not detection accuracy.

- All 72 LAME 320 round trips produced identical native grid records across
  WAV, FLAC and ALAC. Both decoders agreed on all lossless decisions.
- One full 44.1 kHz MP3 was inconclusive natively and matched AAC with
  FFmpeg. Two 44.1 kHz FFmpeg AAC conversions of library MP3s drew native
  bandwidth reviews. FFmpeg decoding gave one MP3 match and one inconclusive
  result. No 48 kHz case disagreed. Only two original files were 48 kHz.
- FFmpeg reported packet errors on ten full MP3 decodes and a missing
  chapter reference on one AAC file. All completed. None of these files
  accounted for the three disagreements.
- Native full-track analysis with just Transcode Detection and MP3
  Bitstream Inspection took a median 0.62 seconds for MP3 and 0.31 seconds
  for AAC on this Mac under concurrent load. Median durations were 236 and
  213 seconds respectively. Timings exclude process startup and FFmpeg.

## Verification record

For the proof of concept at commit `7b3fb56`, 39 analysis tests passed in
a standalone XCTest bundle. The 29 single-file checks and 14 comparative
checks passed with an FFmpeg decoding fallback. The sandbox blocked Xcode
package resolution, and Core Audio failed to open compressed inputs in
the native benchmark.

On the merged branch (`cbbe07a`) the macOS follow-up passed all 644 Xcode
tests with fresh DerivedData, all 29 single-file and 14 comparative checks
using native decoding, and `scripts/transcode-scan.py --benchmark`.
Passing the regression checks does not establish the detector's accuracy
on new recordings.

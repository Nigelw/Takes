# Detecting prior lossy encoding

**Use this for screening.** A positive result identifies a pattern consistent
with an earlier encode. A negative result leaves the history open. There is
no general way to certify that every step before a lossless export preserved
the signal. An original recording can contain lossy stems or samples too.

## Try it

In **Help → Debug → Analysis**, select **Transcode Detection**. Keep
**Spectrogram** on for visual review and **MP3 Bitstream Inspection** on
for a better estimate of the current MP3 bitrate and any declared lowpass.
The app uses AVFoundation and Accelerate. No model, download or external
decoder is required. The experiment does not affect comparison rankings,
playback, file tags or rejection state.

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
  in the MP3 stream. That is a promising separate experiment for same-codec
  upcoding. A single grid is already expected after the last encode.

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

Before using results for automatic decisions, validate on independently
sourced lossless masters with known provenance. Split by recording and
encoder family. Include sparse, analog and deliberately filtered recordings,
different sample rates, resampling after encoding, EQ, noise, edits, VBR
and other codecs such as Opus and Vorbis. Track false alarms, misses and
abstentions separately. Do not use a negative result to certify a master.

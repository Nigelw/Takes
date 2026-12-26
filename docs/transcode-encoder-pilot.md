# Detecting repeated MP3 encoding at 320 kbps

Takes can spot some MP3 files that have been encoded twice at 320 kbps.
The result depends heavily on which encoders made the file, in which
order, and where the second encode starts. A single encode also produced
a repeat warning. Keep this finding experimental. A missed repeat leaves
the file's history open, and neither outcome measures audible quality.

## The same 40 tracks with four final encoders

Each cell counts repeat warnings out of 40 recordings. We used seconds
20–50 from each verified lossless source. Both MP3 steps used constant
320 kbps. We decoded the first file without editing the audio before
the second encode. A warning in either of the first two rows would be
a false alarm.

| First step | Final LAME 4.0 | Final LAME 3.92 | Final LAME 3.96 | Final Shine 4.0.1 |
| --- | ---: | ---: | ---: | ---: |
| No previous encode | 0 | 0 | 0 | 0 |
| Filtered through 32 kHz, no previous encode | 0 | 0 | 0 | 0 |
| LAME 4.0 | **34** | 20 | 40 | 37 |
| LAME 3.92 | 38 | **0** | 40 | 40 |
| LAME 3.96 | 31 | 2 | **0** | 40 |
| Shine 4.0.1 | 40 | 38 | 40 | **26** |

The bold counts use the same encoder twice. Reversing the order of
3.92 and 3.96 changed detection from 40/40 to 2/40. A single average
would depend on how often those combinations occur in someone's library.

The 40 tracks span eight albums. Three albums contribute 35 tracks.
The ten pilot tracks are included once. Both older LAME versions missed
every same-version repeat in the pilot and again on the other 30 tracks.
The many conversions of this small collection cannot establish a
population false-alarm rate.

## Expanded bitrate results on all 40 tracks

We ran 255 common cases per track with the unchanged reference detector.
All 10,200 cases passed the audit. Repeat counts below use 16 pairs
of first and final encoders per track. The FLAC column uses the four
first encoders and measures whether Takes identified earlier MP3
compression. Saving a file as FLAC introduces no second MP3 encode.

| First MP3 | Repeat caught after MP3 320 | Earlier MP3 identified after FLAC |
| --- | ---: | ---: |
| 128 kbps | 640/640 | 160/160 |
| 192 kbps | 640/640 | 138/160 |
| 256 kbps | 634/640 | 86/160 |
| 320 kbps | 466/640 | 75/160 |

The pilot missed no 256 → 320 repeats. Six more examples went
undetected on four of the additional tracks. All six used LAME 3.92
for the final encode. Four began with LAME 4.0, one with 3.96 and
one with Shine.

None of the 1,040 AAC → MP3 cases triggered an MP3 repeat warning.
Takes identified the earlier AAC in 320/320 AAC 128 → MP3 cases
but only 1/80 AAC 320 → MP3 cases. The latter used LAME 4.0 for
the final step. Two verified originals received bandwidth reviews.
Neither received a codec label. These results use seconds 20–50,
so they do not rule out false warnings on other passages.

Leaving out one album at a time moved the 320 → 320 detection rate
between 71.2% and 74.4%. This measures sensitivity to the eight albums
we have. It cannot tell us how well the result generalises to other music.

## Public recordings

We completed all 25,500 comparisons on the 100 public recordings.
Their earlier histories are unknown. Of the 68 recordings at 44.1 kHz,
three showed MP3 evidence and one showed AAC evidence before conversion.
Five others received a bandwidth review. Five recordings accounted for
all 16 repeat warnings after a single new MP3 encode, including the
three with earlier MP3 evidence.

The first column of results counts every repeat warning after two
new MP3 encodes. The second counts warnings only when the same final
encoder gave an inconclusive result after a single encode. That leaves
1,024 eligible comparisons per bitrate. The last column excludes all
five recordings with any direct repeat warning. This stricter subset
still has unknown history.

| First MP3 | All 68 recordings | New warnings vs matched control | 63 recordings with no direct repeat warning |
| --- | ---: | ---: | ---: |
| 128 kbps | 1,088/1,088 | 1,024/1,024 | 1,008/1,008 |
| 192 kbps | 1,086/1,088 | 1,022/1,024 | 1,006/1,008 |
| 256 kbps | 1,057/1,088 | 993/1,024 | 981/1,008 |
| 320 kbps | 774/1,088 | 710/1,024 | 704/1,008 |

The remaining 32 public recordings were at 48 kHz. The repeat
detector returned unsupported for all 5,312 MP3 outputs at that rate.
The separate native check identified earlier MP3 compression in 102/128
MP3 128 → FLAC cases and 54/128 MP3 320 → FLAC cases at 48 kHz.
Across both sample rates, all 23 cases with a codec label outside the
known conversion steps came from recordings that had already produced
a codec label before conversion.

### Checking unexpected public warnings

We started longer encodes at second 20 and checked the first four
passages. All five recordings with direct repeat warnings showed a
recurring timing clue with at least three final encoders. That pattern
is consistent with earlier compression. File provenance is still unknown.

Of 1,768 supported AAC → MP3 conversions, 56 triggered repeat warnings.
For 53, the matched single MP3 encode already had a warning. The
remaining three came from two recordings and all showed a shift of 288
samples. Both Apple and FFmpeg AAC 320 → LAME 4.0 warnings on one
recording disappeared under the proposed confirmation rule. On the
other recording, FFmpeg AAC 256 → Shine still produced a warning in
two of four passages. None survived the two-half check on the short clips.

We reproduced those three conversion paths and two matched direct MP3s
on each of the 40 verified recordings from second 20 to the end. Both
rules produced zero warnings across the 200 files. Four files showed
the 288-sample clue in one later passage only. These tests cannot
resolve the earlier histories of the two public recordings.

## Why timing matters

The detector looks for two clues. One tests relationships between
numbers stored in the MP3. The other looks for a second pattern in
the timing of the decoded audio. Either can trigger a warning.

- LAME and Shine introduced different amounts of padding. In 235 of
  240 conversions between them, the timing test found exactly the
  shift predicted by the files' decoder metadata. The first test
  caught none of these.
- For the 400 combinations with matching padding, the first test caught
  231 and the timing test caught none.
- In a separate follow-up we trimmed audio between LAME 4.0 and Shine
  encodes in both directions on the ten pilot tracks. We adjusted for
  the padding so the two timing patterns lined up, differed by one
  sample or differed by 137 samples. Takes caught 20/20, 0/20 and
  20/20 respectively. These trials explain a failure mode. They do
  not estimate its frequency in a music library.

For the timing check, subtract the first decoder skip and any trim
from the final decoder skip, then take the remainder modulo 576. LAME
reported 1,105 samples and Shine 1,313. Unedited conversions between
them therefore predict 208 or 368, depending on direction.

## One repeat warning on a single encode

We selected eight tracks in advance and encoded a later passage and the
full recording separately. Each column below covers the same eight
tracks. The last column uses the normal scanner on a full-length file.
Its timing test reads the opening 30 seconds and the other test reads
up to 4,000 frames.

| Repeat flags out of eight | Seconds 20–50 | Seconds 65–95 | Full file |
| --- | ---: | ---: | ---: |
| Single Shine encode | 0 | 1 | 1 |
| Single encode with each LAME version | 0 | 0 | 0 |
| LAME 4.0 twice | 7 | 6 | 7 |
| LAME 3.92 twice | 0 | 0 | 0 |
| LAME 3.96 twice | 0 | 0 | 0 |
| Shine twice | 6 | 5 | 5 |

Both false warnings came from the same song. Each recurred on two
fresh encodes with identical file hashes. Only the timing test fired,
at a shift of 288 samples. This shift already has an extra safeguard
because it can appear in a single encode. The global scores were 6.10
and 6.16 against a cutoff of 6. A known LAME 4.0 repeat with a
288-sample trim scored 6.13. Replaying these three files with a cutoff
of 6.17 in isolation suppressed all three warnings, including the
correct one. The reference detector remains unchanged.

In the single full-length Shine file the warning appeared only in the
first of four consecutive 30-second windows. We then made six known
repeats of the same recording. We used LAME 4.0 twice and Shine twice
with 137- and 288-sample trims, and unedited conversions in both
directions between them. All six showed the predicted shift in at
least two windows. One showed an incorrect shift of 288 in the opening
window before showing the predicted 208 in the next three.

## Follow-up on 560 full-length files

**Checking multiple passages cleared the known false warning and caught
more repeats overall.** We kept the test based on numbers in the MP3
unchanged. For the timing test we required the same shift to pass the
existing checks in any two of the first four non-overlapping 30-second
passages. An isolated timing clue was inconclusive. All 2,240 passages
had enough usable audio. The proposed rule is experimental.

We set aside the song that suggested the rule. On that song the false
warning disappeared and all eight previously detected repeats remained
flagged. Two repeats remained undetected. The table covers the other
39 recordings, each encoded 14 ways. All were studied in earlier work.

| File history | Files | Original warnings | Two matching passages or positive coefficient test | Gained | Lost |
| --- | ---: | ---: | ---: | ---: | ---: |
| Single encode, four encoders | 156 | 0 | 0 | 0 | 0 |
| Same encoder, no edit, four encoders | 156 | 59 | 59 | 0 | 0 |
| LAME 4.0 or Shine twice, 137 or 288 samples removed | 156 | 130 | 147 | 18 | 1 |
| LAME 4.0 to Shine or the reverse | 78 | 75 | 78 | 3 | 0 |
| **All known repeats** | **390** | **264** | **284** | **21** | **1** |

Three more single Shine encodes had an isolated timing clue at 288 in
a later passage. Neither rule flagged those files. Searching for a clue
anywhere and accepting the first one would have added three false
warnings. All 225 confirmed shifts in the comparison group matched the
predicted timing. The 21 extra detections came from 17 recordings. The
one lost detection was a Shine repeat with 137 samples removed.

Requiring the first passage to agree with a later one caught 263/390.
Allowing two later passages to agree recovered repeats with weak openings.
Neither variant fixed the blind spot for unedited LAME 3.92 or 3.96
used twice. Both variants retained the same three warnings on nine
existing MP3s of unknown history. Those files cannot establish accuracy.

## Short clips

We reproduced 292 saved 30-second MP3s byte for byte. We split each at
1,149 granules, about 15 seconds, so the timing reference stayed fixed.
We tested both halves of the same MP3. The two halves had to agree for
a timing warning. The other test remained unchanged.

| Files | Original warnings | Two halves |
| --- | ---: | ---: |
| Single encodes from seconds 20–50 | 0/160 | 0/160 |
| Single encodes from seconds 65–95 | 1/32 | 0/32 |
| LAME 4.0 and Shine in either order | 77/80 | 75/80 |
| LAME 4.0 twice with a trim | 20/20 | 19/20 |

The only false warning was the already known example. Four known
repeats lost their warnings and one gained a warning. Excluding the
discovery recording, the count went from 93/96 to 90/96. Treat a lone
timing clue as inconclusive while testing this policy on independent
masters. We still need evidence for shorter files, sparse openings and
recordings whose timing changes partway through.

## Ten-track bitrate pilot

We chose ten tracks across the eight albums, including quiet and bright
passages. All variants started with the same 30 seconds of 44.1 kHz
stereo 16-bit audio per track. The four MP3 encoders and Apple and
FFmpeg AAC-LC covered the settings in the
[validation plan](transcode-encoder-validation-plan.md). LAME 3.92,
3.96 and Shine were local rebuilds. We used V2 for comparisons between
encoders and LAME 4.0 for the edit and third-generation final steps.

| First MP3 bitrate | Repeats caught across all 16 encoder pairs | Of those, final LAME 4.0 |
| --- | ---: | ---: |
| 128 kbps | 160/160 | 40/40 |
| 192 kbps | 160/160 | 40/40 |
| 256 kbps | 160/160 | 40/40 |
| 320 kbps | 115/160 | 32/40 |

- The lowest bitrates sometimes changed the sample rate. For the three
  affected historical LAME presets, keeping 44.1 kHz raised detections
  from 7/30 to 30/30 after conversion to LAME 4.0 at 320 kbps.
- Takes found earlier MP3 evidence in 40/40 MP3 128 → FLAC tests and
  21/40 MP3 320 → FLAC tests. These are separate from repeat warnings.
- None of the 260 AAC → MP3 cases raised a false MP3 repeat warning.
  Evidence of the earlier AAC survived in 20/20 AAC 128 → LAME 4.0
  cases and 1/20 AAC 320 → LAME 4.0 cases.

## Checks and cost

At revision `320fa44`, all 2,870 pilot cases completed without errors.
The 350 overlapping native decisions and 160 overlapping repeat
decisions agreed with the reproduced baseline. All 40 rerun cases
agreed. The pilot took about 21 minutes across two runs on this Mac.
The journals occupied 6.2 MB. Temporary final files totalled 4.4 GB
over the run and were discarded after scanning.

The additional 30 tracks contributed 840 cases. Later passages and
full files added 192. These give 3,902 comparisons before reruns and
exploratory checks. The separate passage study reused 70 full-length
cases and 292 short clips. The 70 previously measured full files
matched their original hashes and results. Eight tests of the proposed
decision rule passed. The [validation plan](transcode-encoder-validation-plan.md)
tracks the expansion and its remaining work.

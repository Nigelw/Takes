#!/usr/bin/env python3
"""Scan 44.1 kHz stereo CBR MP3s or test matched encodes of local FLACs."""
import argparse
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import subprocess
import sys
import tempfile

import mp3_phase
from mp3_repeat import build, scan
from transcode_audio import convert, excerpt, probe, unique_files


def reencode(tools, source, directory):
    """Test how much the chosen excerpt start matters for existing MP3s."""
    audio = probe(source)
    if (audio["codec_name"] != "mp3" or audio["sample_rate"] != "44100"
            or audio["channels"] != 2 or float(audio["duration"]) < 50):
        yield {"case": "input", "finding": "unsupported"}
        return
    if audio.get("bit_rate") == "320000":
        yield dict(scan(tools, source), case="original")
    # Gapless metadata can change where FFmpeg starts relative to the MP3 grid.
    packet = json.loads(subprocess.check_output([
        "ffprobe", "-v", "error", "-select_streams", "a:0", "-read_intervals", "%+#1",
        "-show_packets", "-of", "json", source]))["packets"][0]
    skip = next((s["skip_samples"] for s in packet.get("side_data_list", [])
                 if "skip_samples" in s), None)
    for case, trim in (("start-0", 0), ("start-20", 20 * 44100), ("trim1105", 1105)):
        pcm = convert(source, directory / "excerpt.wav", "-af",
                      f"atrim=start_sample={trim},asetpts=PTS-STARTPTS", "-t", "30", "-c:a", "pcm_s16le")
        if float(probe(pcm)["duration"]) < 29.99:
            raise ValueError("incomplete excerpt")
        final = convert(pcm, directory / "final.mp3", "-c:a", "libmp3lame", "-b:a", "320k")
        row = dict(scan(tools, final), case=case, input=audio, skipSamples=skip)
        if tools[1]:
            # This prediction assumes FFmpeg's LAME delay. It is never supplied to scan().
            row["expectedPhase"] = (1105 - (skip or 0) - trim) % mp3_phase.HOP
        yield row


def benchmark(tools, source, directory, sweep_trim=None):
    audio = probe(source)
    if (audio["codec_name"] != "flac" or audio["sample_rate"] != "44100"
            or audio["channels"] != 2 or float(audio["duration"]) < 50):
        raise ValueError("expected 50+ seconds of 44.1 kHz stereo FLAC")
    base = excerpt(source, directory)
    pcm = directory / "intermediate.wav"

    def final(path, case, rate=320):
        mp3 = convert(path, directory / "final.mp3", "-c:a", "libmp3lame", "-b:a", f"{rate}k")
        row = scan(tools, mp3)
        if row.get("kbps") != rate:
            raise ValueError(f"{case}: expected CBR {rate}")
        return dict(row, case=case)

    def shifted(first, trim, case):
        convert(first, pcm, "-af", f"atrim=start_sample={trim}", "-c:a", "pcm_s16le")
        return dict(final(pcm, case), trim=trim, expectedPhase=(-trim) % mp3_phase.HOP)

    if sweep_trim is not None:
        first = convert(base, directory / "first.mp3", "-c:a", "libmp3lame", "-b:a", "320k")
        yield shifted(first, sweep_trim, "320-sweep")
        return

    yield final(base, "direct")
    yield final(convert(base, pcm, "-af", "aresample=32000,aresample=44100"), "filtered")
    phase = tools[1]
    if not phase:
        yield final(base, "direct192", 192)
    for rate in (128, 160, 192, 256, 320, "V0"):
        options = ("-q:a", "0") if rate == "V0" else ("-b:a", f"{rate}k")
        first = convert(base, directory / "first.mp3", "-c:a", "libmp3lame", *options)
        if phase:
            trims = (0, 1, 47, 137, 288, 529) if rate in (128, 320) else (137,)
            for trim in trims:
                yield shifted(first, trim, f"{rate}-trim{trim}")
            continue
        convert(first, pcm, "-c:a", "pcm_s16le")
        yield final(pcm, f"after-lame{rate}")
        if rate == 320:
            # Exploratory score only. The threshold is specific to final 320.
            yield final(pcm, "320-to-192", 192)
        if rate in (128, 320):
            for label, effect in (("trim137", "atrim=start_sample=137"),
                                  ("trim576", "atrim=start_sample=576"),
                                  ("gain", "volume=-5dB")):
                convert(first, pcm, "-af", effect, "-c:a", "pcm_s16le")
                yield final(pcm, f"{rate}-{label}")
    for rate in (128, 256):
        aac = convert(base, directory / "first.m4a", "-c:a", "aac", "-b:a", f"{rate}k")
        yield final(convert(aac, pcm, "-c:a", "pcm_s16le"), f"after-aac{rate}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("paths", type=Path, nargs="+")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--benchmark", action="store_true", help="use seconds 20–50 of each FLAC")
    mode.add_argument("--sweep", action="store_true",
                      help="test 320 to 320 at one evenly spaced phase per FLAC")
    mode.add_argument("--passages", action="store_true",
                      help="scan MP3s with phase search and report three later passages separately")
    mode.add_argument("--reencode", action="store_true", help="encode 30 seconds of each MP3 at three start offsets")
    parser.add_argument("--phase", action="store_true",
                        help="also search shifted MP3 grids, use the trim matrix in benchmark mode")
    parser.add_argument("--jobs", type=int, default=3)
    args = parser.parse_args()
    if args.jobs < 1:
        parser.error("--jobs must be positive")
    use_flac = args.benchmark or args.sweep
    extension = ".flac" if use_flac else ".mp3"
    paths = set()
    for root in args.paths:
        if not root.exists():
            parser.error(f"missing input: {root}")
        for path in root.rglob("*") if root.is_dir() else [root]:
            if path.suffix.lower() == extension and path.is_file():
                paths.add(path.resolve())
    if not paths:
        parser.error(f"no {extension} files")
    sources = list(unique_files(sorted(paths))) if use_flac else sorted(paths)
    counts = defaultdict(Counter)
    shifts = defaultdict(Counter)
    failures = 0
    with tempfile.TemporaryDirectory(prefix="takes-pairs-") as tmp:
        use_phase = args.phase or args.sweep or args.passages
        tools = build(Path(tmp)), mp3_phase.build(Path(tmp)) if use_phase else None

        def run(entry):
            index, source = entry
            try:
                if not use_flac and not args.reencode:
                    row = scan(tools, source)
                    if args.passages and "phase" in row:
                        row["laterPassages"] = list(mp3_phase.later_passages(tools[1], source))
                    return [row]
                with tempfile.TemporaryDirectory(dir=tmp) as work:
                    if args.reencode:
                        return list(reencode(tools, source, Path(work)))
                    trim = None
                    if args.sweep:
                        trim = (2 * index + 1) * mp3_phase.HOP // (2 * len(sources))
                    return list(benchmark(tools, source, Path(work), trim))
            except (ValueError, KeyError, IndexError, subprocess.CalledProcessError) as error:
                print(f"{source}: {error}", file=sys.stderr)
                return []

        with ThreadPoolExecutor(max_workers=args.jobs) as pool:
            for source, rows in zip(sources, pool.map(run, enumerate(sources))):
                if not rows:
                    failures += 1
                for row in rows:
                    print(json.dumps(dict(row, source=str(source)), sort_keys=True), flush=True)
                    case = row.get("case", "scan")
                    counts[case][row["finding"]] += 1
                    if "phase" in row:
                        phase = row["phase"]
                        shifts[case][phase["finding"]] += 1
                        if (phase["finding"] == "possible-shift" and "expectedPhase" in row
                                and phase["peak"] != row["expectedPhase"]):
                            shifts[case]["wrong-phase"] += 1
    for case, values in counts.items():
        print(case, dict(values), file=sys.stderr)
        if shifts[case]:
            print("  phase", dict(shifts[case]), file=sys.stderr)
    if failures:
        raise SystemExit(f"{failures} of {len(sources)} inputs failed")


if __name__ == "__main__":
    main()

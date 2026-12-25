#!/usr/bin/env python3
"""Measure Takes on paired encodes without inferring history from filenames."""
import argparse
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor, as_completed
import json
from pathlib import Path
import subprocess
import sys
import tempfile

from transcode_audio import convert, excerpt, probe, unique_files

CLI = Path(__file__).resolve().with_name("analysis-benchmark.sh")
AAC = {"apple": "aac_at", "ffmpeg": "aac"}
ENCODERS = {
    "lame320": ("libmp3lame", "-b:a", "320k"),
    "lameV0": ("libmp3lame", "-q:a", "0"),
    "ffmpeg256": ("aac", "-b:a", "256k"),
    "apple256": ("aac_at", "-b:a", "256k"),
}


def encode(base, directory, name):
    encoder, option, value = ENCODERS[name]
    suffix = ".mp3" if encoder == "libmp3lame" else ".m4a"
    return convert(base, directory / (name + suffix), "-c:a", encoder, option, value)


def measure(path, directory, case, expected=None, *, compare=True):
    command = [CLI, "transcode-json", path]
    if compare:
        # Untrimmed float PCM includes differences in decoder delay and padding.
        command.append(convert(path, directory / "decode.wav", "-c:a", "pcm_f32le"))
    record = json.loads(subprocess.check_output(command))
    if expected and expected not in {grid["family"] for grid in record["native"]["grids"]}:
        raise ValueError(f"{case}: detector did not test the expected {expected} grid")
    return dict(record, case=case, expected=expected)


def library(source, directory, family):
    yield measure(source, directory, "original")
    base = excerpt(source, directory)
    yield measure(base, directory, "decoded", family)
    for name in ENCODERS:
        encoded = encode(base, directory, name)
        # The PCM grid cannot distinguish repeated use of the same family.
        same = (family == "MP3") == (encoded.suffix == ".mp3")
        yield measure(encoded, directory, name, None if same else family)


def paired(source, directory):
    for rate in ("44100", "48000"):
        base = excerpt(source, directory, rate)
        yield measure(base, directory, "control")
        filtered = convert(base, directory / "filtered.wav", "-af", f"aresample=32000,aresample={rate}")
        yield measure(filtered, directory, "filtered")
        for name in ENCODERS:
            encoded = encode(base, directory, name)
            family = "MP3" if encoded.suffix == ".mp3" else "AAC"
            wrapped = convert(encoded, directory / "wrapped.wav", "-c:a", "pcm_s16le")
            yield measure(wrapped, directory, name, family)
            # Check the same samples in three containers, including weak
            # high-band MP3 traces close to the decision boundary.
            if name == "lame320":
                for codec, ext in (("flac", "flac"), ("alac", "m4a")):
                    copy = convert(wrapped, directory / f"wrapped.{ext}", "-c:a", codec)
                    yield measure(copy, directory, f"{name}-{codec}", family)


def cross(source, directory):
    base = excerpt(source, directory, "44100")
    mp3 = convert(base, directory / "first.mp3", "-c:a", "libmp3lame", "-b:a", "128k")
    decoded = convert(mp3, directory / "first.wav", "-c:a", "pcm_s16le")
    yield measure(decoded, directory, "lame128", "MP3")
    for name in ("ffmpeg256", "apple256"):
        for label, path, expected in (("direct", base, None), ("afterMP3", decoded, "MP3")):
            encoded = encode(path, directory, name)
            row = measure(encoded, directory, f"{label}-{name}", expected)
            row["output"] = probe(encoded)
            yield row


def first_passes(base, directory, *, extra_mp3=False):
    """Each result shares the worker's scratch space until the next iteration."""
    for name, encoder in {"lame": "libmp3lame", **AAC}.items():
        mp3 = name == "lame"
        first = directory / ("first.mp3" if mp3 else "first.m4a")
        rates = (128, 160, 192, 256, 320, "V0") if mp3 and extra_mp3 else (128, 192, 256, 320)
        for rate in rates:
            options = ("-q:a", "0") if rate == "V0" else ("-b:a", f"{rate}k")
            convert(base, first, "-c:a", encoder, *options)
            stream = probe(first)
            if not mp3 and stream.get("profile") != "LC":
                raise ValueError(f"{name}{rate}: expected AAC-LC")
            pcm = convert(first, directory / "intermediate.wav", "-c:a", "pcm_s16le")
            yield name, rate, stream, pcm


def mp3_320(source, directory, full):
    """Hold the final encoder fixed and vary only the preceding generation."""
    base = source if full else excerpt(source, directory)
    yield measure(base, directory, "control")

    def final(path, case, expected=None):
        output = encode(path, directory, "lame320")
        stream = probe(output)
        if stream["codec_name"] != "mp3" or int(stream["bit_rate"]) != 320000:
            raise ValueError(f"{case}: expected a 320 kbps MP3")
        row = measure(output, directory, case, expected)
        row["output"] = stream
        return row

    direct = final(base, "direct")
    yield direct
    # Separate question: can Takes find that single 320 encode in PCM?
    pcm = directory / "intermediate.wav"
    convert(directory / "lame320.mp3", pcm, "-c:a", "pcm_s16le")
    yield measure(pcm, directory, "decoded320", "MP3")
    convert(base, pcm, "-af", f"aresample=32000,aresample={direct['sampleRate']}", "-c:a", "pcm_s16le")
    yield final(pcm, "filtered-direct")

    for name, rate, stream, pcm in first_passes(base, directory, extra_mp3=True):
        # The detector cannot distinguish two MP3 generations.
        row = final(pcm, f"after-{name}{rate}", "AAC" if name in AAC else None)
        row["first"] = stream
        yield row


def recovery(source, directory):
    """Compare a lossless wrapper and another AAC encode using the native detector."""
    yield measure(source, directory, "original", compare=False)
    base = excerpt(source, directory)

    def final(path, name, label, expected=None):
        out = convert(path, directory / "final.m4a", "-c:a", AAC[name], "-b:a", "320k")
        row = measure(out, directory, f"{label}-to-{name}320", expected, compare=False)
        row["output"] = probe(out)
        return row

    for name in AAC:
        yield final(base, name, "direct")
    for name, rate, stream, pcm in first_passes(base, directory):
        label = f"{name}{rate}"
        mp3 = name == "lame"
        flac = convert(pcm, directory / "wrapped.flac", "-c:a", "flac")
        wrapped = measure(flac, directory, f"{label}-to-flac", "MP3" if mp3 else "AAC", compare=False)
        wrapped["first"] = stream
        yield wrapped
        if rate < 320:
            for last in (AAC if mp3 else [name]):
                row = final(pcm, last, label, "MP3" if mp3 else None)
                row["first"] = stream
                yield row


def verify(source, mode):
    audio = probe(source)
    family = audio["codec_name"].upper()
    minimum = 2 if mode == "mp3-320-full" else 50
    if int(audio["channels"]) != 2 or float(audio["duration"]) < minimum:
        raise ValueError(f"expected at least {minimum} seconds of stereo audio")
    if mode != "library":
        if family != "FLAC":
            raise ValueError("expected FLAC")
    elif (family not in ("MP3", "AAC") or (family == "AAC" and audio.get("profile") != "LC")
          or int(audio["sample_rate"]) not in (44100, 48000)):
        raise ValueError("expected 44.1/48 kHz MP3 or AAC-LC")
    with tempfile.TemporaryDirectory(prefix="takes-verify-") as tmp:
        if mode == "library":
            rows = library(source, Path(tmp), family)
        elif mode == "cross":
            rows = cross(source, Path(tmp))
        elif mode in ("mp3-320", "mp3-320-full"):
            rows = mp3_320(source, Path(tmp), full=mode == "mp3-320-full")
        elif mode == "recovery":
            rows = recovery(source, Path(tmp))
        else:
            rows = paired(source, Path(tmp))
        return [dict(row, source=str(source), input=audio, mode=mode) for row in rows]


def decision(result):
    return tuple(grid["family"] for grid in result["grids"] if grid["match"]) or (result["finding"],)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("paths", type=Path, nargs="+", help="files or directories to search recursively")
    parser.add_argument("--jobs", type=int, default=3)
    parser.add_argument("--mode", choices=("library", "paired", "cross", "mp3-320", "mp3-320-full", "recovery"),
                        default="library", help="library takes MP3/AAC, other modes take FLAC. "
                        "Use mp3-320 for seconds 20–50 or mp3-320-full for entire tracks. "
                        "Recovery tests FLAC and AAC 320 destinations with native decoding.")
    parser.add_argument("--exclude", action="append", default=[], help="directory name to skip")
    args = parser.parse_args()
    if args.jobs < 1:
        parser.error("--jobs must be positive")
    for root in args.paths:
        if not root.exists():
            parser.error(f"missing input: {root}")
    extensions = (".mp3", ".m4a") if args.mode == "library" else (".flac",)
    sources = sorted({p.resolve() for root in args.paths
                      for p in (root.rglob("*") if root.is_dir() else [root])
                      if p.suffix.lower() in extensions and p.is_file()
                      and not set(args.exclude).intersection(p.parts)})
    sources = list(unique_files(sources))
    if not sources:
        parser.error("no matching files")
    # Build once before workers invoke the wrapper concurrently.
    subprocess.run([CLI, "build"], check=True)
    counts = defaultdict(Counter)
    errors = 0
    with ThreadPoolExecutor(max_workers=args.jobs) as pool:
        futures = {pool.submit(verify, p, args.mode): p for p in sources}
        for future in as_completed(futures):
            try:
                rows = future.result()
            except (ValueError, KeyError, IndexError, subprocess.CalledProcessError) as error:
                print(f"{futures[future]}: {error}", file=sys.stderr)
                errors += 1
                continue
            for row in rows:
                print(json.dumps(row, sort_keys=True), flush=True)
                key = row["input"]["codec_name"], row["sampleRate"], row["case"]
                native = decision(row["native"])
                counts[key]["+".join(native)] += 1
                if "ffmpeg" in row and native != decision(row["ffmpeg"]):
                    counts[key]["disagreements"] += 1
    for key, values in sorted(counts.items()):
        print(*key, dict(values), file=sys.stderr)
    if errors:
        raise SystemExit(f"{errors} of {len(sources)} sources failed")


if __name__ == "__main__":
    main()

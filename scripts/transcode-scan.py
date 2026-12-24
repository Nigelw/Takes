#!/usr/bin/env python3
"""Scan files or generate known encoding chains for the Swift history detector."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile

CLI = Path(__file__).resolve().with_name("analysis-benchmark.sh")


def ffmpeg(source, destination, *args):
    subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-y", "-i", source,
                    "-map", "0:a:0", "-map_metadata", "-1", *args, destination], check=True)


def scan(source, directory):
    data = subprocess.check_output([
        "ffprobe", "-v", "error", "-select_streams", "a:0",
        "-show_entries", "stream=codec_name,profile,bit_rate", "-of", "json", source
    ])
    audio = json.loads(data)["streams"][0]
    name = audio["codec_name"]
    if name.startswith("pcm_"):
        codec = "PCM"
    elif name == "aac" and audio.get("profile") == "LC":
        codec = "AAC"
    else:
        codec = {"alac": "Apple Lossless", "mp3": "MP3", "flac": "FLAC"}.get(name)
    if not codec:
        raise ValueError(f"Unsupported codec or profile in {source}")
    pcm = directory / "decoded.wav"
    ffmpeg(source, pcm, "-c:a", "pcm_f32le")
    rate = int(audio.get("bit_rate", 0)) / 1000
    environment = os.environ.copy()
    environment.setdefault("CLANG_MODULE_CACHE_PATH", str(CLI.parent.parent / ".build" / "clang"))
    result = subprocess.check_output([CLI, "transcode-pcm", codec, str(rate), source, pcm],
                                     text=True, env=environment)
    print(f"{source.name}\t{result.strip()}", flush=True)
    return result.split("\t")[0]


def paired(source, directory):
    """Reproduce the music experiment with any local source."""
    print(source.name, flush=True)
    base = directory / "control.wav"
    ffmpeg(source, base, "-ss", "20", "-t", "30", "-ar", "44100", "-c:a", "pcm_s16le")
    scan(base, directory)
    for encoder, ext, rates in [("libmp3lame", "mp3", (128, 320)), ("aac", "m4a", (128, 256, 320))]:
        for rate in rates:
            encoded = directory / f"{encoder}-{rate}.{ext}"
            wrapped = encoded.with_suffix(".wav")
            ffmpeg(base, encoded, "-c:a", encoder, "-b:a", f"{rate}k")
            ffmpeg(encoded, wrapped, "-c:a", "pcm_s16le")
            scan(wrapped, directory)
            if rate == 320:
                scan(encoded, directory)
            if rate == 128:
                for final, suffix in [("libmp3lame", "mp3"), ("aac", "m4a")]:
                    chain = directory / f"{encoder}-128-to-{final}-320.{suffix}"
                    ffmpeg(wrapped, chain, "-c:a", final, "-b:a", "320k")
                    scan(chain, directory)


def benchmark(directory):
    # A seeded stereo source, no prior lossy encoding. Keep matched controls
    # for filtering and each final lossy codec. All intermediates are private.
    raw = directory / "original.flac"
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i",
                    "anoisesrc=c=pink:s=42:r=44100:d=20:a=0.4", "-f", "lavfi", "-i",
                    "anoisesrc=c=pink:s=43:r=44100:d=20:a=0.4", "-filter_complex",
                    "amerge=inputs=2", "-c:a", "flac", raw], check=True)
    failures = []

    def check(source, *allowed):
        finding = scan(source, directory)
        if finding not in allowed:
            failures.append(f"{source.name}: {finding}, expected {allowed}")

    check(raw, "inconclusive")
    filtered = directory / "filtered.flac"
    ffmpeg(raw, filtered, "-af", "aresample=32000,aresample=44100", "-c:a", "flac")
    check(filtered, "review", "inconclusive")
    for encoder, ext, other, other_ext in [
        ("libmp3lame", "mp3", "aac", "m4a"), ("aac", "m4a", "libmp3lame", "mp3")
    ]:
        for rate in (128, 192, 256, 320):
            encoded = directory / f"{encoder}-{rate}.{ext}"
            ffmpeg(raw, encoded, "-c:a", encoder, "-b:a", f"{rate}k")
            check(encoded, "inconclusive", "review")
            wrapped = encoded.with_suffix(".flac")
            ffmpeg(encoded, wrapped, "-c:a", "flac", "-sample_fmt", "s16")
            if rate == 128:
                check(wrapped, "evidence")
                trimmed = directory / f"{encoder}-trimmed.wav"
                ffmpeg(wrapped, trimmed, "-af", "atrim=start_sample=137,volume=-5dB")
                check(trimmed, "evidence")
                for final, suffix in [(encoder, ext), (other, other_ext)]:
                    chain = directory / f"{encoder}-128-to-{final}-320.{suffix}"
                    ffmpeg(encoded, chain, "-c:a", final, "-b:a", "320k")
                    if final == encoder:
                        check(chain, "inconclusive", "review")
                    else:
                        check(chain, "evidence")
            else:
                scan(wrapped, directory)  # measure misses at high rates
    if failures:
        raise SystemExit("\n".join(failures))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--benchmark", action="store_true")
    parser.add_argument("--paired", action="store_true",
                        help="compare seconds 20–50 against fresh MP3 and AAC round trips")
    parser.add_argument("files", type=Path, nargs="*")
    args = parser.parse_args()
    if not args.benchmark and not args.files:
        parser.error("provide files or --benchmark")
    with tempfile.TemporaryDirectory(prefix="takes-history-") as tmp:
        for file in args.files:
            if args.paired:
                paired(file.resolve(), Path(tmp))
            else:
                scan(file.resolve(), Path(tmp))
        if args.benchmark:
            benchmark(Path(tmp))

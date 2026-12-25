"""Shared audio conversions for the local transcode experiments."""
import hashlib
import json
import subprocess


def probe(path):
    result = subprocess.check_output([
        "ffprobe", "-v", "error", "-select_streams", "a:0", "-show_entries",
        "stream=codec_name,profile,sample_rate,bit_rate,duration,channels", "-of", "json", path])
    return json.loads(result)["streams"][0]


def convert(source, destination, *options):
    result = subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-y", "-i", source,
                             "-map", "0:a:0", "-map_metadata", "-1", *options, destination],
                            stderr=subprocess.PIPE, text=True)
    if result.stderr:
        print(f"{source}: {result.stderr.rstrip()}", file=sys.stderr)
    result.check_returncode()
    return destination


def excerpt(source, directory, rate=None):
    options = ["-ar", rate] if rate else []
    base = convert(source, directory / "base.wav", "-ss", "20", "-t", "30",
                   *options, "-c:a", "pcm_s16le")
    if float(probe(base)["duration"]) < 29.99:
        raise ValueError("incomplete excerpt at seconds 20–50")
    return base


def unique_files(paths):
    seen = set()
    for path in paths:
        digest = hashlib.sha256()
        with path.open("rb") as stream:
            for block in iter(lambda: stream.read(1 << 20), b""):
                digest.update(block)
        if digest.digest() not in seen:
            yield path
            seen.add(digest.digest())

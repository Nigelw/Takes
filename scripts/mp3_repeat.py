"""Shared double MP3 scanner and line-oriented worker for the Analysis window."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

import mp3_phase


def build(directory):
    prefix = os.environ.get("MPG123_PREFIX")
    if not prefix:
        prefix = subprocess.check_output(["brew", "--prefix", "mpg123"], text=True).strip()
    source = mp3_phase.source_file("mp3-pairs.c")
    binary = directory / "mp3-pairs"
    subprocess.run(["cc", "-O3", "-std=c11", "-Wall", "-Wextra", f"-I{prefix}/include",
                    f"-L{prefix}/lib", source, "-lmpg123", "-lm", "-o", binary], check=True)
    return binary


def scan(tools, path):
    binary, phase = tools
    row = json.loads(subprocess.check_output([binary, path]))
    if phase and row["finding"] != "unsupported":
        row["pairsFinding"] = row["finding"]
        row["phase"] = mp3_phase.scan(phase, path)
        if row["phase"]["finding"] == "possible-shift":
            row["finding"] = "possible-repeat"
        elif row["finding"] == "insufficient" and row["phase"]["finding"] == "inconclusive":
            row["finding"] = "inconclusive"
    return row


def serve():
    # One request at a time. Prepare the decoder and synthesis basis once
    # per batch, and release them when Takes closes the input pipe.
    with tempfile.TemporaryDirectory(prefix="takes-repeat-") as tmp:
        try:
            tools = build(Path(tmp)), mp3_phase.build(Path(tmp))
        except (OSError, subprocess.CalledProcessError, ValueError):
            print(json.dumps({"error": "Could not prepare the MP3 checks. Check the Xcode command line tools, FFmpeg and mpg123."}), flush=True)
            return
        for line in sys.stdin:
            try:
                request = json.loads(line)
                path = Path(request["path"])
                if "start" in request:
                    start = request["start"]
                    result = mp3_phase.scan(tools[1], path, start, request.get("end"))
                    result["startSample"] = start
                else:
                    # The app requests disjoint timing passages separately.
                    # Never promote the CLI's opening peak to an aligned finding.
                    result = scan((tools[0], None), path)
            except (OSError, ValueError, subprocess.CalledProcessError):
                result = {"error": "The MP3 scanner could not decode this file."}
            print(json.dumps(result), flush=True)


if __name__ == "__main__":
    serve()

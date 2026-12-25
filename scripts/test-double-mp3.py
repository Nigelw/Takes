#!/usr/bin/env python3
"""Regression checks for the experimental MP3 coefficient scanner."""
import json
from pathlib import Path
import subprocess
import tempfile
import unittest

import mp3_phase
from transcode_audio import convert

SCANNER = Path(__file__).with_name("double-mp3.py")


class DoubleMP3Tests(unittest.TestCase):
    def test_phase_guards(self):
        def group(peak, extra, active=128):
            counts = [1000 + i % 7 for i in range(mp3_phase.HOP)]
            counts[0] += 500
            counts[peak] += extra
            return [active, *counts]

        valid = group(407, 500)
        self.assertEqual(mp3_phase.measure([valid, valid])["peak"], 407)
        self.assertEqual(mp3_phase.measure([valid, valid])["finding"], "possible-shift")
        self.assertEqual(mp3_phase.measure([valid, group(407, 0)])["finding"], "inconclusive")
        self.assertEqual(mp3_phase.measure([valid, group(407, 500, 31)])["finding"], "insufficient")
        near = group(575, 500)
        self.assertEqual(mp3_phase.measure([near, near])["finding"], "inconclusive")

    def test_matched_encodes_and_abstentions(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            source = root / "source.wav"
            subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i",
                            "anoisesrc=c=pink:s=1:r=44100:d=14:a=0.3", "-f", "lavfi", "-i",
                            "anoisesrc=c=pink:s=2:r=44100:d=14:a=0.3", "-filter_complex",
                            "amerge=inputs=2", "-c:a", "pcm_s16le", source], check=True)
            expected = {}

            def encode(name, path, finding, *args, rate="320k"):
                expected[name] = finding
                return convert(path, root / (name + ".mp3"), *args, "-c:a", "libmp3lame", "-b:a", rate)

            direct = encode("direct", source, "inconclusive")
            first = encode("first", source, "unsupported", rate="128k")
            for i, mp3 in enumerate((first, direct)):
                decoded = convert(mp3, root / "decoded.wav", "-c:a", "pcm_s16le")
                encode(f"aligned-{i}", decoded, "possible-repeat")
                encode(f"shifted-{i}", decoded, "inconclusive", "-af", "atrim=start_sample=137")
            encode("short", source, "insufficient", "-t", "1")
            encode("silent", source, "insufficient", "-af", "volume=0")
            encode("mono", source, "unsupported", "-ac", "1")
            encode("48k", source, "unsupported", "-ar", "48000")

            files = set(root.iterdir())
            records = [json.loads(line) for line in subprocess.check_output(
                [SCANNER, root], text=True).splitlines()]
            self.assertEqual(set(root.iterdir()), files)
            self.assertEqual({Path(r["source"]).stem: r["finding"] for r in records}, expected)
            for r in records:
                if r["finding"] in ("inconclusive", "possible-repeat"):
                    self.assertAlmostEqual(r["ratio"], 2 * r["equal"] / r["adjacent"], places=7)
                    self.assertLess(r["discarded"], 0.01 * r["bands"])

            shifted = [json.loads(line) for line in subprocess.check_output(
                [SCANNER, "--phase", root], text=True).splitlines()]
            self.assertEqual(set(root.iterdir()), files)
            self.assertEqual(len(shifted), len(expected))
            for row in shifted:
                name = Path(row["source"]).stem
                with self.subTest(name=name):
                    if expected[name] == "unsupported":
                        self.assertEqual(row["finding"], "unsupported")
                        self.assertNotIn("phase", row)
                        continue
                    self.assertEqual(row["pairsFinding"], expected[name])
                    phase = row["phase"]
                    if name.startswith("shifted-"):
                        self.assertEqual(phase["peak"], 576 - 137)
                        self.assertEqual(phase["finding"], "possible-shift")
                        self.assertEqual(row["finding"], "possible-repeat")
                    else:
                        self.assertEqual(row["finding"], expected[name])
                        self.assertEqual(phase["finding"], "insufficient" if name in
                                         ("short", "silent") else "inconclusive")


if __name__ == "__main__":
    unittest.main()

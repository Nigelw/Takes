"""Look for an earlier MP3 granule grid in a 44.1 kHz stereo 320 kbps MP3."""
from array import array
from pathlib import Path
import statistics
import subprocess

HOP = 576
WIDTH = 1632
LINES = 504
SEARCH = range(16, HOP - 15)


def _frame(line=None):
    """MPEG-1 Layer III, mono, 320 kbps, 44.1 kHz, no padding or reservoir."""
    # Long blocks, no scalefactor bits. In Huffman table 1, '1' is (0,0).
    # Finish with a positive (1,0) or (0,1) in granule one. Granule two is silent.
    if line is None:
        first, data = '0' * 59, ''
    else:
        pairs = line // 2 + 1
        data = '1' * (pairs - 1) + ('0010' if line % 2 else '010')
        first = (f'{len(data):012b}{pairs:09b}{186:08b}' + '0' * 5
                 + '00001' * 3 + '0' * 10)
    bits = '0' * 18 + first + '0' * 59 + data
    body = int(bits.ljust(1040 * 8, '0'), 2).to_bytes(1040, 'big')
    return bytes.fromhex('fffbe0c0') + body


def _write_basis(path):
    # Decode isolated spectral lines to include the decoder's alias reduction
    # and synthesis filter. Two frames per line keep responses from overlapping.
    silence = _frame()
    stream = silence * 2 + b''.join(_frame(i) + silence for i in range(LINES)) + silence
    pcm = subprocess.check_output([
        'ffmpeg', '-v', 'error', '-xerror', '-f', 'mp3', '-i', 'pipe:0',
        '-f', 'f32le', 'pipe:1'], input=stream)
    values = array('f', pcm)
    stride = 4 * HOP
    if len(values) != (LINES + 1) * stride + 2 * HOP:
        raise ValueError("unexpected MP3 synthesis response length")
    with path.open('wb') as output:
        for i in range(1, LINES + 1):
            block = values[i * stride:(i + 1) * stride]
            if not 0.06 < sum(x * x for x in block) < 0.08 or any(block[WIDTH:]):
                raise ValueError("unexpected MP3 synthesis response")
            block[:WIDTH].tofile(output)


def source_file(name):
    # Xcode copies the individual scanner resources into one directory.
    root = Path(__file__).resolve().parent
    return root / name if (root / name).exists() else root / "analysis-cli" / name


def build(directory):
    binary = directory / "mp3-phase"
    source = source_file("mp3-phase.c")
    subprocess.run(["cc", "-O3", "-std=c11", "-Wall", "-Wextra", source,
                    "-framework", "Accelerate", "-o", binary], check=True)
    basis = directory / "basis.bin"
    _write_basis(basis)
    return binary, basis


def _standardize(values):
    background = values[SEARCH.start:SEARCH.stop]
    mean = statistics.mean(background)
    sd = statistics.pstdev(background)
    return [(v - mean) / sd for v in values] if sd else [0.0] * HOP


def _contrast(values):
    # Remove slow variation without including the center or its immediate neighbors.
    return [14 * v - sum(values[i - 8:i - 1]) - sum(values[i + 2:i + 9]) if i in SEARCH else 0
            for i, v in enumerate(values)]


def classify(score, weaker, global_score):
    # A lower-rate first encode can dominate the final grid. The bitstream
    # already establishes the final codec, so its own score is diagnostic only.
    if score >= 6 and weaker >= 3 and global_score >= 2:
        return "possible-shift"
    return "inconclusive"


def measure(groups):
    active = [g[0] for g in groups]
    if min(active) < 32:
        return dict(finding="insufficient", active=active)
    a, b = [g[1:] for g in groups]
    raw = _standardize([x + y for x, y in zip(a, b)])
    ca, cb = _contrast(a), _contrast(b)
    local = _standardize([x + y for x, y in zip(ca, cb)])
    even, odd = _standardize(ca), _standardize(cb)
    # Single encodes can have a sharp peak at multiples of 32, especially
    # 288. Require a strong global peak there before considering local contrast.
    candidates = [i for i in SEARCH if i % 32 or raw[i] >= 6]
    peak = max(candidates, key=local.__getitem__)
    weaker = min(even[peak], odd[peak])
    finding = classify(local[peak], weaker, raw[peak])
    return dict(finding=finding, active=active, peak=peak, score=local[peak],
                weaker=weaker, globalScore=raw[peak], currentScore=raw[0])


def scan(tools, path, start=0, end=None):
    # Suppress gapless trimming on the FINAL decode only. Removing encoder
    # padding here would move the current grid away from phase zero.
    bounds = f"start_sample={start}"
    if end is not None:
        bounds += f":end_sample={end}"
    trim = ["-af", f"atrim={bounds},asetpts=PTS-STARTPTS"] if start or end is not None else []
    with subprocess.Popen([
        "ffmpeg", "-nostdin", "-v", "error", "-xerror", "-flags2", "+skip_manual",
        "-i", path, "-map", "0:a:0", *trim, "-t", "30", "-f", "f32le", "pipe:1"
    ], stdout=subprocess.PIPE) as decoder:
        output = subprocess.check_output(tools, stdin=decoder.stdout, text=True)
        if decoder.wait():
            raise subprocess.CalledProcessError(decoder.returncode, decoder.args)
    groups = [list(map(int, line.split())) for line in output.splitlines()]
    if len(groups) != 2 or any(len(group) != HOP + 1 for group in groups):
        raise ValueError("invalid MP3 phase counts")
    return measure(groups)


def later_passages(tools, path):
    # Round 30 seconds up to a whole granule to preserve the same phase origin.
    stride = ((30 * 44100 + HOP - 1) // HOP) * HOP
    for index in range(1, 4):
        start = index * stride
        yield dict(scan(tools, path, start), startSample=start)

// Experimental CLI only. mpg123 exposes Layer III spectral values before
// alias reduction, after inverse quantization and mid/side stereo decoding.
// See docs/transcode-detection.md for the empirical scope of this statistic.
#include <math.h>
#include <mpg123.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

// MPEG-1 44.1 kHz long-block scalefactor bands 0...17 (below 9.12 kHz).
// Keeping the high end out avoids measuring the encoder's lowpass directly.
static const int edges[] = {0,4,8,12,16,20,24,30,36,44,52,62,74,90,110,134,162,196,238};
enum { max_frames = 4000, bands = 18 };

typedef struct {
    uint64_t equal, adjacent;
    int used, discarded;
} Counts;

static void count_band(Counts *counts, const struct mpg123_moreinfo *mi,
                       int gr, int ch, int band, int ms) {
    // Undo the two stereo sums and the gain. mpg123 includes the preflag
    // adjustment in sfb and applies the 1/sqrt(2) normalization before mixing.
    double scale = exp2((210 - mi->qss[gr][ch]) * .25 - mi->sfb[gr][ch][band]);
    if (ms) scale *= sqrt(.5);
    int hist[256] = {0};
    for (int i = edges[band]; i < edges[band + 1]; i++) {
        double x = mi->xr[gr][ch][i];
        if (ms) x = mi->xr[gr][0][i] + (ch ? -1 : 1) * mi->xr[gr][1][i];
        double magnitude = pow(fabs(x) * scale, .75);
        // A very quiet side channel can lose precision in the stereo sums.
        // Drop the whole band instead of rounding dubious values into peaks.
        if (!isfinite(magnitude) || magnitude > 8206.02 ||
            fabs(magnitude - round(magnitude)) > .02) {
            counts->discarded++;
            return;
        }
        int q = (int)round(magnitude);
        if (q < 256) hist[q]++;
    }

    // Within this channel, granule and band only, compare repeated values
    // to values one step away on either side. Omit zeros and the steep
    // peak at small magnitudes. Equal pairs exclude pairing a bin with itself.
    for (int k = 4; k <= 254; k++) {
        counts->equal += hist[k] * (hist[k] - 1);
        counts->adjacent += hist[k] * (hist[k - 1] + hist[k + 1]);
    }
    counts->used++;
}

static double score(Counts c) {
    return c.adjacent ? 2.0 * c.equal / c.adjacent : 0;
}

static int usable(Counts c) {
    return c.used >= 1000 && c.discarded * 100 <= c.used &&
           c.equal + c.adjacent >= 25000 && c.adjacent > 0;
}

static int scan(mpg123_handle *handle, const struct mpg123_moreinfo *mi) {
    Counts halves[2] = {0};
    int frames = 0, bitrate = 0;
    while (frames < max_frames) {
        off_t index;
        unsigned char *audio;
        size_t bytes;
        int status = mpg123_decode_frame(handle, &index, &audio, &bytes);
        if (status == MPG123_NEW_FORMAT) continue;
        if (status == MPG123_DONE) break;
        struct mpg123_frameinfo2 info;
        if (status != MPG123_OK || mpg123_info2(handle, &info) != MPG123_OK) {
            fprintf(stderr, "MP3 decode failed: %s\n", mpg123_strerror(handle));
            return 1;
        }
        if (info.version != MPG123_1_0 || info.layer != 3 || info.rate != 44100 ||
            (info.mode != MPG123_M_STEREO && info.mode != MPG123_M_JOINT) ||
            (info.mode == MPG123_M_JOINT && (info.mode_ext & 1)) ||
            (frames && info.bitrate != bitrate)) {
            puts("{\"finding\":\"unsupported\"}");
            return 0;
        }
        bitrate = info.bitrate;
        int ms = info.mode == MPG123_M_JOINT && (info.mode_ext & 2);
        Counts *counts = &halves[frames % 2];
        for (int gr = 0; gr < 2; gr++) {
            for (int ch = 0; ch < 2; ch++) {
                if (mi->blocktype[gr][ch] == 2 || !mi->mainbits[gr][ch]) continue;
                for (int b = 0; b < bands; b++) count_band(counts, mi, gr, ch, b, ms);
            }
        }
        frames++;
    }

    Counts total = {halves[0].equal + halves[1].equal,
                    halves[0].adjacent + halves[1].adjacent,
                    halves[0].used + halves[1].used,
                    halves[0].discarded + halves[1].discarded};
    double ratio = score(total), weaker = fmin(score(halves[0]), score(halves[1]));
    const char *finding = bitrate == 320 ? "insufficient" : "unsupported";
    if (bitrate == 320 && frames >= 200 && usable(halves[0]) && usable(halves[1])) {
        finding = ratio >= 1.12 && weaker >= 1.08 ? "possible-repeat" : "inconclusive";
    }
    printf("{\"finding\":\"%s\",\"kbps\":%d,\"frames\":%d,\"ratio\":%.8f,"
           "\"weaker\":%.8f,\"equal\":%llu,\"adjacent\":%llu,\"bands\":%d,\"discarded\":%d}\n",
           finding, bitrate, frames, ratio, weaker, (unsigned long long)total.equal,
           (unsigned long long)total.adjacent, total.used, total.discarded);
    return 0;
}

int main(int argc, char **argv) {
    if (argc != 2 || mpg123_init() != MPG123_OK) return 1;
    mpg123_handle *handle = mpg123_new(NULL, NULL);
    struct mpg123_moreinfo mi = {0};
    int result = 1;
    if (handle && mpg123_open(handle, argv[1]) == MPG123_OK) {
        if (mpg123_set_moreinfo(handle, &mi) != MPG123_OK)
            fprintf(stderr, "mpg123 requires decoder analysis support\n");
        else
            result = scan(handle, &mi);
        mpg123_close(handle);
    } else {
        fprintf(stderr, "Cannot open MP3: %s\n", argv[1]);
    }
    if (handle) mpg123_delete(handle);
    mpg123_exit();
    return result;
}

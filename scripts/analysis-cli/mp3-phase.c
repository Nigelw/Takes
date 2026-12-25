// Project raw stereo PCM onto long-block synthesis responses for all MP3
// granule phases. The caller retains decoder padding so phase zero is known.
#define ACCELERATE_NEW_LAPACK
#include <Accelerate/Accelerate.h>
#include <math.h>
#include <stdio.h>

enum { hop = 576, width = 1632, lines = 504, windows = 256, limit = 44100 * 30 };
static float basis[lines][width], samples[limit][2];
static float input[hop][width], projected[2][hop][lines];
static int counts[2][hop], active[2];

static void accumulate(int start, int group) {
    for (int ch = 0; ch < 2; ch++) {
        for (int phase = 0; phase < hop; phase++) {
            for (int j = 0; j < width; j++)
                input[phase][j] = samples[start + phase + j][ch];
        }
        cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasTrans, hop, lines, width,
                    1, input[0], width, basis[0], width, 0, projected[ch][0], lines);
    }

    int support = 0;
    for (int phase = 0; phase < hop; phase++) {
        const float *left = projected[0][phase], *right = projected[1][phase];
        // Cover both stereo coding modes without assuming the earlier mode.
        float magnitude[4][lines];
        for (int j = 0; j < lines; j++) {
            magnitude[0][j] = fabsf(left[j]);
            magnitude[1][j] = fabsf(right[j]);
            magnitude[2][j] = fabsf(left[j] + right[j]) * 0.70710678f;
            magnitude[3][j] = fabsf(left[j] - right[j]) * 0.70710678f;
        }
        int count = 0;
        for (int ch = 0; ch < 4; ch++) {
            const float *v = magnitude[ch];
            for (int j = 40; j < lines - 1; j++) {
                float neighbors = v[j - 1] + v[j + 1];
                // Count small projections twice, moderately small ones once.
                int usable = neighbors > 0.00005f;
                support += usable;
                count += usable * ((v[j] < 0.075f * neighbors) + (v[j] < 0.15f * neighbors));
            }
        }
        counts[group][phase] += count;
    }
    if (support >= 100 * hop) active[group]++;
}

int main(int argc, char **argv) {
    if (argc != 2) return 1;
    FILE *file = fopen(argv[1], "rb");
    if (!file || fread(basis, 1, sizeof basis, file) != sizeof basis) return 1;
    fclose(file);
    int frames = (int)fread(samples, sizeof samples[0], limit, stdin);
    if (ferror(stdin) || fgetc(stdin) != EOF) return 1;
    // Keep the two groups interleaved across the same stretch of music.
    if (frames >= 44100 * 5) {
        for (int w = 0; w < windows; w++) {
            int start = hop * (3 + (frames / hop - 9) * (w + 1) / (windows + 1));
            accumulate(start, w % 2);
        }
    }
    for (int g = 0; g < 2; g++) {
        printf("%d", active[g]);
        for (int i = 0; i < hop; i++) printf(" %d", counts[g][i]);
        putchar('\n');
    }
    return 0;
}

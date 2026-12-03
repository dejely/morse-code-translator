#define _POSIX_C_SOURCE 200809L
#include "audio.h"
#include "commands.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* These values must agree with the assembly field offsets and i386 pointer size. */
_Static_assert(offsetof(struct decoder, tone_weights) == 48 &&
               sizeof(struct decoder) == 52, "NASM decoder layout");
int prepare_decoder(struct decoder *d, size_t frames)
{
    /* Round to about 5 ms and reserve one slot per possible window or run.
       Output cannot grow faster than the run count, plus the terminator. */
    d->window = (d->rate + 100) / 200;
    if (d->window < 2)
        d->window = 2;  /* Variance needs at least two sample values to detect a tone. */
    size_t windows = (frames - 1) / d->window + 1;  /* Round up and include the final partial window. */
    d->energy = calloc(windows, sizeof(*d->energy));  /* Store one measured amplitude per window. */
    d->runs = calloc(windows, sizeof(*d->runs));  /* Each window can add at most one run. */
    d->text = malloc(windows + 1);
    d->candidate = malloc(windows + 1);  /* Render alternatives here without overwriting the best result. */
    return d->energy && d->runs && d->text && d->candidate;
}

void release_decoder(struct decoder *d)
{
    free((void *)d->pcm);
    free(d->energy);
    free(d->runs);
    free(d->text);
    free(d->candidate);
}

const char *listen_morse(size_t speed, unsigned tone_hz)
{
    if (!tone_hz)
        tone_hz = TONE_HZ;
    /* Poll captured speech/audio every 100 ms. Two seconds of quiet end a
       segment, and the 30-second cap bounds the PCM and scratch buffers. */
    enum { BLOCK = AUDIO_RATE / 10, PAUSE = AUDIO_RATE * 2, LIMIT = AUDIO_RATE * 30 };
    struct decoder d = {.wpm = speed, .rate = AUDIO_RATE, .channels = 1, .settle = PAUSE};
    int16_t *pcm = malloc(LIMIT * sizeof(*pcm));
    d.pcm = pcm;
    if (!pcm || !prepare_decoder(&d, LIMIT)) {
        release_decoder(&d);
        return "out of memory";
    }
    /* At 8 kHz the decoder always uses 40 frames per window. These weights
       stay alive on this stack frame for the entire capture session. */
    double weights[AUDIO_RATE / 200][2];
    const double turn = 6.283185307179586;
    for (size_t i = 0; i < d.window; ++i) {
        // Hann taper reduces leakage from frequencies away from the beep.
        double taper = 0.5 - 0.5 * cos(turn * i / d.window);
        double phase = turn * tone_hz * i / AUDIO_RATE;  /* Convert the sample position to radians at the target pitch. */
        weights[i][0] = taper * cos(phase);
        weights[i][1] = taper * sin(phase);
    }
    d.tone_weights = weights;  /* Select narrowband measurement in the assembly decoder. */
    /* arecord writes headerless signed 16-bit PCM to its stdout pipe. */
    FILE *capture = popen("arecord -q -t raw -f S16_LE -c 1 -r 8000", "r");
    if (!capture) {
        release_decoder(&d);
        return "cannot start arecord";
    }
    fprintf(stderr, "Listening for %u Hz. Pause for two seconds to finish a message. Press Ctrl-C to stop.\n",
            tone_hz);
    int output_error = 0;
    size_t count;
    while ((count = fread(pcm + d.frames, sizeof(*pcm), BLOCK, capture)) != 0) {
        d.frames += count;  /* Append to the current segment rather than replacing it. */
        /* At EOF or near capacity, allow decoding without the full pause.
           Otherwise the decoder may return early before scoring timings. */
        int boundary = d.frames + BLOCK > LIMIT || count < BLOCK;
        d.settle = boundary ? 0 : PAUSE;  /* Disable the trailing-silence requirement when flushing. */
        int status = decode_morse(&d);
        if (status == 1 && d.frames >= PAUSE) {
            /* Keep a quiet reference window for the next recording. */
            memmove(pcm, pcm + d.frames - d.window, d.window * sizeof(*pcm));
            d.frames = d.window;  /* Retain only the quiet reference window. */
        } else if (d.trailing >= PAUSE || boundary) {
            if (status == 0)
                output_error = puts(d.text) == EOF || fflush(stdout) == EOF;
            else if (status == 2)
                fputs("Ambiguous timing, try --wpm.\n", stderr);
            d.frames = 0;
            if (output_error)
                break;
        }
    }
    /* An exact block-aligned EOF can leave a final segment to flush here. */
    int failed = ferror(capture);
    d.settle = 0;
    if (d.frames && !failed && !output_error && decode_morse(&d) == 0)
        output_error = puts(d.text) == EOF || fflush(stdout) == EOF;
    int capture_status = pclose(capture);  /* Close the pipe and collect the arecord exit status. */
    release_decoder(&d);
    if (output_error)
        return "cannot write decoded text";
    return failed || capture_status ? "microphone capture failed; check arecord and the default ALSA input" : NULL;
}

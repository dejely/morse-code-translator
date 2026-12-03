#ifndef MORSE_AUDIO_H
#define MORSE_AUDIO_H

#include <stdint.h>
#include <stddef.h>

/* Shared format for generated WAV and raw microphone capture. */
enum { AUDIO_RATE = 8000, TONE_HZ = 650 };

/* Shared 32-bit C/NASM layout. See decoder_layout.inc for byte offsets.
   frames counts time samples per channel, so stereo PCM has 2 * frames samples.
   window, runs, trailing and settle are measured in frames.
   C owns all pointers. NASM fills energy, runs, text and candidate scratch.
   tone_weights is NULL for WAV decoding and points to [cosine, sine] pairs
   for each position in a microphone window. */
struct decoder {
    const int16_t *pcm;
    size_t frames, rate, channels, window, wpm;
    double *energy;
    size_t *runs;
    char *text, *candidate;
    size_t trailing, settle;
    const double (*tone_weights)[2];
};

/* Returns 0 for decoded text, 1 for no tone, 2 for ambiguous timing,
   or 3 when there is a tone but the requested trailing pause is incomplete. */
int decode_morse(struct decoder *input);
/* Allocate scratch for up to frames input frames. Call release_decoder
   even after partial allocation failure. release_decoder also frees pcm. */
int prepare_decoder(struct decoder *d, size_t frames);
void release_decoder(struct decoder *d);
/* Write canonical Morse text as mono PCM. Return 1 on success or 0 on failure. */
int write_wav(const char *path, const char *morse, size_t speed);

#endif

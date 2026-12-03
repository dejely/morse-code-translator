#ifndef MORSE_AUDIO_H
#define MORSE_AUDIO_H

#include <stdint.h>
#include <stddef.h>

enum { AUDIO_RATE = 8000, TONE_HZ = 650 };

struct decoder {
    const int16_t *pcm;
    size_t frames, rate, channels, window, wpm;
    double *energy;
    size_t *runs;
    char *text, *candidate;
    size_t trailing, settle;
    const double (*tone_weights)[2];
};

int decode_morse(struct decoder *input);
int prepare_decoder(struct decoder *d, size_t frames);
void release_decoder(struct decoder *d);
int write_wav(const char *path, const char *morse, size_t speed);

#endif

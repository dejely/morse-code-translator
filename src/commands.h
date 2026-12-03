#ifndef MORSE_COMMANDS_H
#define MORSE_COMMANDS_H

#include <stddef.h>

/* All handlers return NULL on success or a diagnostic on failure.
   A speed of zero means automatic decoding or the default encoding speed. */
const char *decode_file(const char *path, size_t speed);
/* input is literal text unless from_file is set. A NULL input means stdin. */
const char *convert_text(const char *input, int from_file, int encode,
                         const char *wav, size_t speed);
/* A tone_hz of zero selects the same pitch as the WAV encoder. */
const char *listen_morse(size_t speed, unsigned tone_hz);

#endif

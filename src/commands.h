#ifndef MORSE_COMMANDS_H
#define MORSE_COMMANDS_H

#include <stddef.h>

const char *decode_file(const char *path, size_t speed);
const char *convert_text(const char *input, int from_file, int encode,
                         const char *wav, size_t speed);
const char *listen_morse(size_t speed, unsigned tone_hz);

#endif

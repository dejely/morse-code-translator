#include "audio.h"
#include "commands.h"

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

extern int decode_written(const char *morse, char *text);
extern int encode_morse(const char *text, char *morse);

static char *read_text(FILE *file)
{
    size_t length = 0;
    size_t capacity = 256;
    char *text = malloc(capacity);
    if (!text)
        return NULL;
    int c;
    while ((c = fgetc(file)) != EOF) {
        if (c == 0) {
            free(text);
            return NULL;
        }
        if (length + 1 == capacity) {
            if (capacity > SIZE_MAX / 2) {
                free(text);
                return NULL;
            }
            char *larger = realloc(text, capacity * 2);
            if (!larger) {
                free(text);
                return NULL;
            }
            text = larger;
            capacity *= 2;
        }
        text[length++] = (char)c;
    }
    if (ferror(file)) {
        free(text);
        return NULL;
    }
    text[length] = 0;
    return text;
}

const char *convert_text(const char *input, int from_file, int encode,
                                const char *wav, size_t speed)
{
    char *owned = NULL;
    if (!input || from_file) {
        FILE *file = input ? fopen(input, "r") : stdin;
        if (!file)
            return strerror(errno);
        owned = read_text(file);
        if (file != stdin)
            fclose(file);
        if (!owned)
            return "cannot read text input";
        input = owned;
    }

    size_t size = strlen(input);
    char *out = size <= (SIZE_MAX - 1) / 8 ? malloc(size * 8 + 1) : NULL;
    const char *error = NULL;
    if (!out)
        error = "out of memory";
    else if (encode && encode_morse(input, out))
        error = "enter at least one letter or digit; only A-Z, 0-9 and whitespace are supported";
    else if (!encode && decode_written(input, out))
        error = "invalid written Morse; use dots and dashes, spaces between letters, and / between words";
    else if (wav && !write_wav(wav, out, speed ? speed : 20))
        error = "cannot write WAV output";
    else if (puts(out) == EOF || fflush(stdout) == EOF)
        error = "cannot write translated text";

    free(owned);
    free(out);
    return error;
}

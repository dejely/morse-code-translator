#include "src/commands.h"

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void usage(FILE *out)
{
    fputs("Usage:\n"
          "  translate [--wpm N] recording.wav\n"
          "  translate decode-wav [--wpm N] recording.wav\n"
          "  translate encode [--wpm N] [--wav output.wav] [MESSAGE | --file path]\n"
          "  translate decode-text [MORSE | --file path]\n"
          "  translate listen [--wpm N] [--tone-hz HZ]\n"
          "Text modes read standard input when no message or file is given.\n", out);
}

int main(int argc, char **argv)
{
    if (argc == 2 && !strcmp(argv[1], "--help")) {
        usage(stdout);
        return 0;
    }
    enum { WAV, ENCODE, WRITTEN, LIVE } mode = WAV;
    int i = 1;
    if (i < argc && !strcmp(argv[i], "encode"))
        mode = ENCODE, ++i;
    else if (i < argc && !strcmp(argv[i], "decode-text"))
        mode = WRITTEN, ++i;
    else if (i < argc && !strcmp(argv[i], "listen"))
        mode = LIVE, ++i;
    else if (i < argc && !strcmp(argv[i], "decode-wav"))
        ++i;

    const char *input = NULL, *wav = NULL;
    size_t speed = 0;
    unsigned tone_hz = 0;
    int from_file = 0;
    for (; i < argc; ++i) {
        const char *arg = argv[i];
        if (!strcmp(arg, "--wpm") && !speed && mode != WRITTEN && i + 1 < argc) {
            char *end;
            errno = 0;
            long value = strtol(argv[++i], &end, 10);
            if (errno || *end || value < 5 || value > 30) {
                fputs("translate: --wpm must be an integer from 5 to 30\n", stderr);
                return 1;
            }
            speed = (size_t)value;
        } else if (!strcmp(arg, "--tone-hz") && mode == LIVE && !tone_hz && i + 1 < argc) {
            char *end;
            errno = 0;
            long value = strtol(argv[++i], &end, 10);
            if (errno || *end || value < 300 || value > 2000) {
                fputs("translate: --tone-hz must be an integer from 300 to 2000\n", stderr);
                return 1;
            }
            tone_hz = (unsigned)value;
        } else if (!strcmp(arg, "--wav") && mode == ENCODE && !wav && i + 1 < argc) {
            wav = argv[++i];
        } else if (!strcmp(arg, "--file") && (mode == ENCODE || mode == WRITTEN) &&
                   !input && i + 1 < argc) {
            input = argv[++i];
            from_file = 1;
        } else if (!input && mode != LIVE && strncmp(arg, "--", 2)) {
            input = arg;
        } else {
            usage(stderr);
            return 1;
        }
    }
    if ((mode == WAV && !input) || (mode == ENCODE && speed && !wav)) {
        usage(stderr);
        return 1;
    }

    const char *error;
    if (mode == WAV)
        error = decode_file(input, speed);
    else if (mode == LIVE)
        error = listen_morse(speed, tone_hz);
    else
        error = convert_text(input, from_file, mode == ENCODE, wav, speed);
    if (error)
        fprintf(stderr, "translate: %s\n", error);
    return error != NULL;
}

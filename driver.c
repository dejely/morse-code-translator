#include "src/commands.h"

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* Print the command syntax to stdout for help or stderr for invalid arguments. */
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

/* Select the mode first so each option can be checked against its valid modes. */
int main(int argc, char **argv)
{
    if (argc == 2 && !strcmp(argv[1], "--help")) {
        usage(stdout);
        return 0;
    }
    /* A bare WAV path is equivalent to the explicit decode-wav command. */
    enum { WAV, ENCODE, WRITTEN, LIVE } mode = WAV;
    int i = 1;  /* Skip argv[0], which is the executable name. */
    if (i < argc && !strcmp(argv[i], "encode"))
        mode = ENCODE, ++i;
    else if (i < argc && !strcmp(argv[i], "decode-text"))
        mode = WRITTEN, ++i;
    else if (i < argc && !strcmp(argv[i], "listen"))
        mode = LIVE, ++i;
    else if (i < argc && !strcmp(argv[i], "decode-wav"))
        ++i;

    /* Zero speed means automatic decoding or default encoding speed.
       A NULL text input means stdin in the text modes. */
    const char *input = NULL, *wav = NULL;
    size_t speed = 0;
    unsigned tone_hz = 0;  /* Let live mode choose its default pitch. */
    int from_file = 0;
    for (; i < argc; ++i) {
        const char *arg = argv[i];
        if (!strcmp(arg, "--wpm") && !speed && mode != WRITTEN && i + 1 < argc) {
            char *end;
            errno = 0;
            long value = strtol(argv[++i], &end, 10);  /* Consume the option value and parse it as base 10. */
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
            from_file = 1;  /* The text handler must open input as a path. */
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

    /* Mode handlers return NULL on success, or a diagnostic for stderr. */
    const char *error;
    if (mode == WAV)
        error = decode_file(input, speed);
    else if (mode == LIVE)
        error = listen_morse(speed, tone_hz);
    else
        error = convert_text(input, from_file, mode == ENCODE, wav, speed);
    if (error)
        fprintf(stderr, "translate: %s\n", error);
    return error != NULL;  /* Exit with status 1 after a mode reports an error. */
}

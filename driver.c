#define _POSIX_C_SOURCE 200809L
#define _FILE_OFFSET_BITS 64
#include <errno.h>
#include <math.h>
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct decoder {
    const int16_t *pcm;
    size_t frames, rate, channels, window, wpm;
    double *energy;
    size_t *runs;
    char *text, *candidate;
    size_t trailing, settle;
};

_Static_assert(offsetof(struct decoder, trailing) == 40 &&
               sizeof(struct decoder) == 48, "NASM decoder layout");
extern int decode_morse(struct decoder *input);
extern int decode_written(const char *morse, char *text);
extern int encode_morse(const char *text, char *morse);
extern int next_morse_run(const char **cursor, int *after_tone);

static unsigned le16(const unsigned char *p)
{
    return (unsigned)p[0] | (unsigned)p[1] << 8;
}

static uint32_t le32(const unsigned char *p)
{
    return le16(p) | (uint32_t)le16(p + 2) << 16;
}

static const char *read_wav(FILE *file, struct decoder *d)
{
    unsigned char header[16];
    if (fread(header, 1, 12, file) != 12 ||
        memcmp(header, "RIFF", 4) || memcmp(header + 8, "WAVE", 4))
        return "expected a RIFF/WAVE file";

    uint32_t riff_size = le32(header + 4);
    if (fseeko(file, 0, SEEK_END) != 0)
        return "cannot seek in WAV file";
    off_t file_size = ftello(file);
    if (file_size < 0 || riff_size < 4 ||
        (uint64_t)riff_size + 8 > (uint64_t)file_size)
        return "invalid or truncated RIFF container";

    off_t data_offset = 0;
    uint32_t data_size = 0;
    int have_format = 0;
    uint64_t end = (uint64_t)riff_size + 8;
    for (uint64_t offset = 12; offset < end;) {
        if (end - offset < 8 || fseeko(file, (off_t)offset, SEEK_SET) ||
            fread(header, 1, 8, file) != 8)
            return "truncated WAV chunk header";
        uint32_t size = le32(header + 4);
        uint64_t payload = offset + 8;
        offset = payload + size + (size & 1);
        if (offset > end)
            return "truncated WAV chunk";

        if (!have_format && !memcmp(header, "fmt ", 4)) {
            if (size < 16 || fread(header, 1, 16, file) != 16)
                return "invalid WAV format chunk";
            d->channels = le16(header + 2);
            d->rate = le32(header + 4);
            if (le16(header) != 1 || le16(header + 14) != 16 ||
                (d->channels != 1 && d->channels != 2))
                return "expected 16-bit PCM WAV with one or two channels";
            if (!d->rate || le16(header + 12) != d->channels * 2 ||
                d->rate > INT32_MAX - 100 ||
                le32(header + 8) != (uint64_t)d->rate * d->channels * 2)
                return "invalid WAV sample rate or frame layout";
            have_format = 1;
        } else if (!data_offset && !memcmp(header, "data", 4)) {
            data_offset = (off_t)payload;
            data_size = size;
        }
    }

    if (!have_format || !data_offset)
        return "WAV is missing a format or data chunk";
    if (data_size % (d->channels * 2))
        return "WAV data ends with an incomplete frame";
    if (!data_size)
        return "WAV contains no samples";

    int16_t *pcm = malloc(data_size);
    if (!pcm)
        return "out of memory";
    d->pcm = pcm;
    if (fseeko(file, data_offset, SEEK_SET) ||
        fread(pcm, 1, data_size, file) != data_size)
        return "cannot read WAV samples";
    d->frames = data_size / (d->channels * 2);
    return NULL;
}

static int prepare_decoder(struct decoder *d, size_t frames)
{
    d->window = (d->rate + 100) / 200;
    if (d->window < 2)
        d->window = 2;
    size_t windows = (frames - 1) / d->window + 1;
    d->energy = calloc(windows, sizeof(*d->energy));
    d->runs = calloc(windows, sizeof(*d->runs));
    d->text = malloc(windows + 1);
    d->candidate = malloc(windows + 1);
    return d->energy && d->runs && d->text && d->candidate;
}

static void release_decoder(struct decoder *d)
{
    free((void *)d->pcm);
    free(d->energy);
    free(d->runs);
    free(d->text);
    free(d->candidate);
}

static const char *decode_file(const char *path, size_t speed)
{
    struct decoder d = {.wpm = speed};
    FILE *file = fopen(path, "rb");
    if (!file)
        return strerror(errno);
    const char *error = read_wav(file, &d);
    fclose(file);
    if (!error && !prepare_decoder(&d, d.frames))
        error = "out of memory";
    if (!error) {
        int status = decode_morse(&d);
        if (status == 1)
            error = "no Morse tones detected";
        else if (status == 2)
            error = "ambiguous timing; supply the sending speed with --wpm";
        else if (puts(d.text) == EOF || fflush(stdout) == EOF)
            error = "cannot write decoded text";
    }
    release_decoder(&d);
    return error;
}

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

enum { AUDIO_RATE = 8000, TONE_HZ = 650 };

static void put_le(unsigned char *dest, uint32_t value, size_t bytes)
{
    for (size_t i = 0; i < bytes; ++i) {
        dest[i] = (unsigned char)value;
        value >>= 8;
    }
}

static int write_wav(const char *path, const char *morse, size_t speed)
{
    const char *cursor = morse;
    int after_tone = 0;
    uint32_t dot_frames = (AUDIO_RATE * 6 / 5 + speed / 2) / speed;
    uint64_t bytes = 0;
    int run;
    while ((run = next_morse_run(&cursor, &after_tone)) != 0) {
        bytes += (uint64_t)abs(run) * dot_frames * 2;
        if (bytes > UINT32_MAX - 36)
            return 0;
    }

    unsigned char header[44] = "RIFF\0\0\0\0WAVEfmt \x10\0\0\0\1\0\1";
    memcpy(header + 36, "data", 4);
    put_le(header + 4, (uint32_t)bytes + 36, 4);
    put_le(header + 24, AUDIO_RATE, 4);
    put_le(header + 28, AUDIO_RATE * 2, 4);
    put_le(header + 32, 2, 2);
    put_le(header + 34, 16, 2);
    put_le(header + 40, (uint32_t)bytes, 4);

    FILE *file = fopen(path, "wb");
    if (!file)
        return 0;
    int ok = fwrite(header, 1, sizeof(header), file) == sizeof(header);
    cursor = morse;
    after_tone = 0;
    while (ok && (run = next_morse_run(&cursor, &after_tone)) != 0) {
        unsigned frames = (unsigned)abs(run) * dot_frames;
        for (unsigned i = 0; i < frames && ok; ++i) {
            int16_t sample = run > 0 ?
                (int16_t)(12000 * sin(6.283185307179586 * TONE_HZ * i / AUDIO_RATE)) : 0;
            unsigned char packed[2];
            put_le(packed, (uint16_t)sample, 2);
            ok = fwrite(packed, 1, sizeof(packed), file) == sizeof(packed);
        }
    }
    return fclose(file) == 0 && ok;
}

static const char *convert_text(const char *input, int from_file, int encode,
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

static const char *listen_morse(size_t speed)
{
    enum { BLOCK = AUDIO_RATE / 10, PAUSE = AUDIO_RATE * 2, LIMIT = AUDIO_RATE * 30 };
    struct decoder d = {.wpm = speed, .rate = AUDIO_RATE, .channels = 1, .settle = PAUSE};
    int16_t *pcm = malloc(LIMIT * sizeof(*pcm));
    d.pcm = pcm;
    if (!pcm || !prepare_decoder(&d, LIMIT)) {
        release_decoder(&d);
        return "out of memory";
    }
    FILE *capture = popen("arecord -q -t raw -f S16_LE -c 1 -r 8000", "r");
    if (!capture) {
        release_decoder(&d);
        return "cannot start arecord";
    }
    fputs("Listening. Pause for two seconds to finish a message. Press Ctrl-C to stop.\n", stderr);
    int output_error = 0;
    size_t count;
    while ((count = fread(pcm + d.frames, sizeof(*pcm), BLOCK, capture)) != 0) {
        d.frames += count;
        int boundary = d.frames + BLOCK > LIMIT || count < BLOCK;
        d.settle = boundary ? 0 : PAUSE;
        int status = decode_morse(&d);
        if (status == 1 && d.frames >= PAUSE) {
            /* Keep a quiet reference window for the next recording. */
            memmove(pcm, pcm + d.frames - d.window, d.window * sizeof(*pcm));
            d.frames = d.window;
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
    int failed = ferror(capture);
    d.settle = 0;
    if (d.frames && !failed && !output_error && decode_morse(&d) == 0)
        output_error = puts(d.text) == EOF || fflush(stdout) == EOF;
    int capture_status = pclose(capture);
    release_decoder(&d);
    if (output_error)
        return "cannot write decoded text";
    return failed || capture_status ? "microphone capture failed; check arecord and the default ALSA input" : NULL;
}

static void usage(FILE *out)
{
    fputs("Usage:\n"
          "  translate [--wpm N] recording.wav\n"
          "  translate decode-wav [--wpm N] recording.wav\n"
          "  translate encode [--wpm N] [--wav output.wav] [MESSAGE | --file path]\n"
          "  translate decode-text [MORSE | --file path]\n"
          "  translate listen [--wpm N]\n"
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
        error = listen_morse(speed);
    else
        error = convert_text(input, from_file, mode == ENCODE, wav, speed);
    if (error)
        fprintf(stderr, "translate: %s\n", error);
    return error != NULL;
}

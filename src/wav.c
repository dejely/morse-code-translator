#define _POSIX_C_SOURCE 200809L
#define _FILE_OFFSET_BITS 64
#include "audio.h"
#include "commands.h"

#include <errno.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

extern int next_morse_run(const char **cursor, int *after_tone);

/* Read little-endian RIFF fields bytewise so alignment is irrelevant. */
static unsigned le16(const unsigned char *p)
{
    return (unsigned)p[0] | (unsigned)p[1] << 8;
}

static uint32_t le32(const unsigned char *p)
{
    return le16(p) | (uint32_t)le16(p + 2) << 16;
}

/* Parse chunk headers inside the declared RIFF boundary. Unknown chunks are
   skipped. PCM storage, if allocated, is owned by the decoder context. */
static const char *read_wav(FILE *file, struct decoder *d)
{
    /* Canonical 44-byte RIFF header with a PCM fmt chunk and one data chunk. */
    unsigned char header[16];
    if (fread(header, 1, 12, file) != 12 ||
        memcmp(header, "RIFF", 4) || memcmp(header + 8, "WAVE", 4))
        return "expected a RIFF/WAVE file";

    uint32_t riff_size = le32(header + 4);  /* RIFF stores a size that excludes its first eight bytes. */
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
        uint64_t payload = offset + 8;  /* Skip the chunk ID and payload-size fields. */
        /* RIFF pads odd-sized payloads to an even offset. */
        offset = payload + size + (size & 1);
        if (offset > end)
            return "truncated WAV chunk";

        if (!have_format && !memcmp(header, "fmt ", 4)) {
            if (size < 16 || fread(header, 1, 16, file) != 16)
                return "invalid WAV format chunk";
            d->channels = le16(header + 2);  /* Read channel count from the PCM format payload. */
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
            data_offset = (off_t)payload;  /* Remember the data location for reading after validation. */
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
    /* A frame includes one 16-bit sample for each channel. */
    d->frames = data_size / (d->channels * 2);
    return NULL;
}

/* Drive the file input path with no trailing-pause requirement. */
const char *decode_file(const char *path, size_t speed)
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

/* Write the low bytes of an integer in little-endian order. */
static void put_le(unsigned char *dest, uint32_t value, size_t bytes)
{
    for (size_t i = 0; i < bytes; ++i) {
        dest[i] = (unsigned char)value;
        value >>= 8;
    }
}

int write_wav(const char *path, const char *morse, size_t speed)
{
    const char *cursor = morse;
    int after_tone = 0;
    uint32_t dot_frames = (AUDIO_RATE * 6 / 5 + speed / 2) / speed;  /* Round 1.2 seconds per WPM to the nearest frame. */
    /* Scan timing runs first because RIFF stores the final data size up front. */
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
    put_le(header + 40, (uint32_t)bytes, 4);  /* Write the data payload size, excluding the chunk header. */

    FILE *file = fopen(path, "wb");
    if (!file)
        return 0;
    int ok = fwrite(header, 1, sizeof(header), file) == sizeof(header);
    cursor = morse;
    after_tone = 0;
    /* Scan the same runs again. Positive runs emit a sine wave, while
       negative runs emit zero-valued PCM frames for the same duration. */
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
    return fclose(file) == 0 && ok;  /* Catch write failures reported during the final flush. */
}

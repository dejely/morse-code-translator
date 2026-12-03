# Send Dot Message

A Linux Morse encoder and decoder built with 32-bit x86 NASM and a C driver. It converts English letters and digits between plain text, written Morse, and WAV audio. The `listen` command decodes from the default microphone.

## Project Structure

| File | Role |
| --- | --- |
| `driver.c` | Command-line parsing and dispatch |
| `encoder.asm` | Plain text to Morse and Morse-to-audio timing |
| `decoder.asm` | Speed estimation and conversion from timed runs to ASCII |
| `src/audio.c` | Microphone capture and decoder buffer management |
| `src/wav.c`, `src/text.c` | WAV parsing and generation, and written text input and output |
| `src/signal.asm` | Audio measurement, tone detection, and run segmentation |
| `src/alphabet.asm`, `src/alphabet.inc` | Written Morse decoding and the shared alphabet |
| `Makefile` | 32-bit build and verification commands |
| `sample.wav` | Known recording that decodes to `SOS 123` |

## Cloning the Repository

```sh
git clone https://github.com/dejely/morse-code-translator.git
cd morse-code-translator
```

## Design Notes

- Written Morse uses spaces between letters and `/` between words. Plain text is normalized to uppercase and repeated whitespace becomes a word break.
- WAV input accepts mono or stereo 16-bit PCM. WAV output is mono 16-bit PCM at 8 kHz. Dots and dashes use the same 650 Hz tone and differ in duration. Audio timing follows International Morse spacing. [ITU-R M.1677](https://www.itu.int/rec/R-REC-M.1677/en)
- The decoder estimates speed from 5 to 30 WPM for each recording or live message. Use `--wpm` for short or ambiguous messages such as one isolated beep. Background audio near the signal level and irregular hand keying can reduce accuracy.
- The text modes support A–Z and 0–9. WAV decoding also recognizes the original prototype's punctuation.

## Solution Architecture

C passes interleaved PCM and scratch buffers to NASM using the 32-bit cdecl convention. NASM measures the energy in 5 ms windows, estimates a noise floor, groups tone and silence windows into runs, and matches the run lengths against Morse timing. For encoding, NASM produces a written Morse sequence and signed timing runs. C renders those runs as WAV samples.

Live mode reads raw 8 kHz PCM from ALSA's `arecord` and listens near 650 Hz, the pitch of the encoder and sample. For a different source, set its pitch with `./translate listen --tone-hz 880` (300–2000 Hz). Frequency filtering reduces interference from other pitches. It prints a message after a two-second pause and estimates the speed again for the next message. A capture segment is capped at 30 seconds.

## Instructions for Running the Repository

Build with Make, NASM, and a C compiler with 32-bit libc development support. On an x86-64 host the compiler needs multilib support. The decoder uses SSE2. Install ALSA's `arecord` for microphone mode and Python 3 for the verification suite.

```sh
make
./translate sample.wav
# SOS 123

./translate encode --wav message.wav --wpm 20 'SOS 123'
# ... --- ... / .---- ..--- ...--

./translate encode --file message.txt
printf 'sos 123\n' | ./translate encode
./translate decode-text '... --- ... / .---- ..--- ...--'
./translate decode-wav message.wav
./translate listen
make check
```

; struct decoder, i386 cdecl layout.
; Keep these byte offsets synchronized with struct decoder in src/audio.h.
; On this i386 build each pointer and size_t field occupies four bytes.
%define PCM 0
%define FRAMES 4
%define RATE 8
%define CHANNELS 12
%define WINDOW 16
%define WPM 20
%define ENERGY 24
%define RUNS 28
%define OUTPUT 32
%define CANDIDATE 36
%define TRAILING 40
%define SETTLE 44
%define TONE_WEIGHTS 48

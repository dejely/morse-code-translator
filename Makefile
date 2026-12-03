CC ?= cc
NASM ?= nasm
CFLAGS ?= -O2 -g -Wall -Wextra -Wpedantic

# C uses the 32-bit ABI. NASM assembles ELF32 objects with explicit suffixes.
C_OBJECTS := driver.o src/audio.o src/text.o src/wav.o
ASM_OBJECTS := decoder32.o encoder32.o src/alphabet32.o src/signal32.o

translate: $(C_OBJECTS) $(ASM_OBJECTS)
	$(CC) $(LDFLAGS) -m32 -no-pie -o $@ $^ -lm

%.o: %.c
	$(CC) $(CPPFLAGS) $(CFLAGS) -m32 -c -o $@ $<

%32.o: %.asm
	$(NASM) -f elf32 -g -F dwarf -o $@ $<

# Recompile consumers when a C header or NASM layout/table include changes.
$(C_OBJECTS): src/commands.h
src/audio.o src/text.o src/wav.o: src/audio.h
decoder32.o src/signal32.o: src/decoder_layout.inc
src/alphabet32.o: src/alphabet.inc

.PHONY: clean
clean:
	rm -f translate $(C_OBJECTS) $(ASM_OBJECTS)

.PHONY: check
# Run the CLI suite against the built binary using generated and bundled fixtures.
check: translate
	python3 tests/check.py

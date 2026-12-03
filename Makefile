CC ?= cc
NASM ?= nasm
CFLAGS ?= -O2 -g -Wall -Wextra -Wpedantic

translate: driver.o decoder32.o encoder32.o
	$(CC) $(LDFLAGS) -m32 -no-pie -o $@ $^ -lm

driver.o: driver.c
	$(CC) $(CPPFLAGS) $(CFLAGS) -m32 -c -o $@ $<

decoder32.o: decoder.asm alphabet.inc
	$(NASM) -f elf32 -g -F dwarf -o $@ $<

encoder32.o: encoder.asm
	$(NASM) -f elf32 -g -F dwarf -o $@ $<

.PHONY: clean
clean:
	rm -f translate driver.o decoder32.o encoder32.o

.PHONY: check
check: translate
	python3 tests/check.py

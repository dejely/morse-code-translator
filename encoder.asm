bits 32
global encode_morse
global next_morse_run
extern morse_lookup

section .text
; int encode_morse(const char *text, char *out)
; Caller provides at least eight bytes per input byte, plus a terminator.
encode_morse:
    push ebx
    push esi
    push edi
    mov esi, [esp + 16]  ; Read the input argument after three register saves.
    mov edi, [esp + 20]  ; Load the caller-owned output buffer.
    ; Separator state: 0 before any symbol, 1 after a symbol, 2 after whitespace.
    xor edx, edx
.next:
    lodsb
    test al, al
    jz .finish
    cmp al, ' '
    je .space
    cmp al, 9
    jb .character
    cmp al, 13
    jbe .space
.character:
    cmp al, 'a'
    jb .uppercase
    cmp al, 'z'
    ja .uppercase
    sub al, 'a' - 'A'  ; Normalize ASCII lowercase before searching the table.
.uppercase:
    mov bl, al
    mov ecx, 2  ; Start at the first valid index, a single dot.
; Reverse the shared lookup by searching the supported one-to-five-mark codes.
.lookup:
    mov eax, ecx
    call morse_lookup
    cmp al, bl
    jne .advance
    cmp al, '?'
    je .invalid

    mov al, ' '
    test edx, edx
    jz .symbol
    stosb
    cmp edx, 2
    jne .symbol
    mov al, '/'
    stosb
    mov al, ' '
    stosb
; Find the leading 1 with bsr, then print every bit below it from left to right.
.symbol:
    bsr ebx, ecx  ; Find the leading length bit so it is skipped during emission.
.bits:
    dec ebx
    bt ecx, ebx  ; Copy the next mark bit into the carry flag.
    mov al, '.'
    jnc .emit
    mov al, '-'
.emit:
    stosb
    test ebx, ebx
    jnz .bits
    mov edx, 1
    jmp .next
.advance:
    inc ecx
    cmp ecx, 64
    jb .lookup
.invalid:
    mov eax, 1
    jmp .return
.space:
    test edx, edx
    jz .next
    mov edx, 2  ; Remember that the next symbol needs a word separator.
    jmp .next
; Empty or all-whitespace input is invalid. Otherwise write the final NUL.
.finish:
    test edx, edx
    jz .invalid
    xor eax, eax
    stosb
.return:
    pop edi
    pop esi
    pop ebx
    ret

; int next_morse_run(const char **cursor, int *after_tone).
; Positive values are tone units, negative values are gap units.
; after_tone tracks whether the cursor is due for an intra-letter gap.
next_morse_run:
    mov edx, [esp + 4]
    mov ecx, [edx]
    movzx eax, byte [ecx]
    test eax, eax
    jz .done
    cmp al, ' '
    je .space
    mov eax, [esp + 8]
    cmp dword [eax], 0
    je .tone
    ; Return the one-unit gap without consuming the mark. The next call emits it.
    mov dword [eax], 0
    mov eax, -1
    ret
.tone:
    mov dword [eax], 1
    inc dword [edx]  ; Consume this mark so the next call can emit a gap or delimiter.
    mov eax, 1
    cmp byte [ecx], '.'
    je .done
    mov eax, 3
.done:
    ret
.space:
    mov eax, [esp + 8]
    mov dword [eax], 0
    inc ecx
    mov eax, -3
    cmp byte [ecx], '/'
    jne .save
    add ecx, 2
    mov eax, -7  ; Skip the literal slash and separate the words by seven units.
.save:
    mov [edx], ecx
    ret

section .note.GNU-stack noalloc noexec nowrite progbits

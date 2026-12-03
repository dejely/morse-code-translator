bits 32

global decode_written, morse_lookup, morse_table

section .text
; int decode_written(const char *morse, char *text).
; Whitespace separates letters; slash separates words.
decode_written:
    push esi
    push edi
    mov esi, [esp + 12]
    mov edi, [esp + 16]
    ; ecx is the prefixed Morse index. edx marks a pending word boundary.
    mov ecx, 1  ; Start with only the length bit, before reading any marks.
    xor edx, edx
.next:
    lodsb
    cmp al, '.'
    je .dot
    cmp al, '-'
    je .dash
    test al, al
    jz .flush
    cmp al, '/'
    je .flush
    cmp al, ' '
    je .flush
    cmp al, 9
    jb .invalid
    cmp al, 13
    ja .invalid
; Keep the delimiter in ah while loading the decoded character into al.
; Emit a pending word space only when we have a valid following character.
.flush:
    mov ah, al  ; Save the delimiter before using AL for the table result.
    cmp ecx, 1
    je .separator
    mov al, [morse_table + ecx]
    cmp al, '0'
    jb .invalid
    cmp al, '9'
    jbe .emit
    cmp al, 'A'
    jb .invalid
.emit:
    test edx, edx
    jz .letter
    mov byte [edi], ' '
    inc edi
    xor edx, edx
.letter:
    stosb
    mov ecx, 1
.separator:
    test ah, ah
    jz .done
    cmp ah, '/'
    jne .next
    cmp edi, [esp + 16]
    je .invalid
    test edx, edx
    jnz .invalid
    mov edx, 1  ; Defer the word space until another letter is accepted.
    jmp .next
.dot:
    add ecx, ecx
    jmp .check
.dash:
    lea ecx, [ecx * 2 + 1]  ; Append a dash to the index.
; Prefixed indices 2 through 63 represent one through five marks.
.check:
    cmp ecx, 64
    jb .next
.invalid:
    mov eax, 1
    jmp .return
.done:
    test edx, edx
    jnz .invalid
    cmp edi, [esp + 16]
    je .invalid
    mov byte [edi], 0  ; Terminate the validated ASCII string.
    xor eax, eax
.return:
    pop edi
    pop esi
    ret

; Internal shared alphabet, indexed by the encoded dot/dash bit string.
morse_lookup:
    movzx eax, byte [morse_table + eax]  ; Return the table byte zero-extended as an integer.
    ret

section .rodata
; Input entries are sorted by index. Fill any unmapped slots with "?".
%macro morse 2
    times (%1 - ($ - morse_table)) db '?'
    db %2
%endmacro
morse_table:
%include "src/alphabet.inc"
    times (256 - ($ - morse_table)) db '?'

section .note.GNU-stack noalloc noexec nowrite progbits

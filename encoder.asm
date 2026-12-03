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
    mov esi, [esp + 16]
    mov edi, [esp + 20]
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
    sub al, 'a' - 'A'
.uppercase:
    mov bl, al
    mov ecx, 2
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
.symbol:
    bsr ebx, ecx
.bits:
    dec ebx
    bt ecx, ebx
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
    mov edx, 2
    jmp .next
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
    mov dword [eax], 0
    mov eax, -1
    ret
.tone:
    mov dword [eax], 1
    inc dword [edx]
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
    mov eax, -7
.save:
    mov [edx], ecx
    ret

section .note.GNU-stack noalloc noexec nowrite progbits

bits 32
global decode_morse
global morse_lookup
global decode_written

; struct decoder, i386 cdecl layout.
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

section .text
; ebx = decoder, edi = run count, xmm0 = frames per dot.
decode_morse:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    push edi
    sub esp, 12
    mov ebx, [ebp + 8]
    call measure_windows
    call collect_runs
    mov edi, eax
    mov eax, 1
    test edi, edi
    jz .done
    mov eax, 3
    mov ecx, [ebx + SETTLE]
    cmp [ebx + TRAILING], ecx
    jb .done
    mov eax, [ebx + WPM]
    test eax, eax
    jz .infer
    cvtsi2sd xmm0, dword [ebx + RATE]
    mulsd xmm0, [seconds_per_word]
    cvtsi2sd xmm1, eax
    divsd xmm0, xmm1
    mov edx, [ebx + OUTPUT]
    call render_runs
    jmp .success

.infer:
    cmp edi, 1
    je .ambiguous
    movsd xmm1, [infinity]
    movsd [ebp - 20], xmm1
    mov esi, 40
.score:
    call milliseconds_to_frames
    call score_runs
    ucomisd xmm1, [ebp - 20]
    jae .next
    movsd [ebp - 20], xmm1
    mov [ebp - 24], esi
.next:
    inc esi
    cmp esi, 240
    jle .score

    mov esi, [ebp - 24]
    call milliseconds_to_frames
    mov edx, [ebx + OUTPUT]
    call render_runs
    movsd xmm1, [ebp - 20]
    addsd xmm1, [ambiguity_margin]
    movsd [ebp - 20], xmm1
    mov esi, 40
.compare_speed:
    cmp esi, [ebp - 24]
    je .next_candidate
    call milliseconds_to_frames
    call score_runs
    ucomisd xmm1, [ebp - 20]
    ja .next_candidate
    mov edx, [ebx + CANDIDATE]
    call render_runs
    mov edx, [ebx + OUTPUT]
    mov ecx, [ebx + CANDIDATE]
.compare_text:
    mov al, [edx]
    cmp al, [ecx]
    jne .ambiguous
    inc edx
    inc ecx
    test al, al
    jnz .compare_text
.next_candidate:
    inc esi
    cmp esi, 240
    jle .compare_speed
.success:
    xor eax, eax
    jmp .done
.ambiguous:
    mov eax, 2
.done:
    add esp, 12
    pop edi
    pop esi
    pop ebx
    pop ebp
    ret

; Measure each channel independently using variance, which removes DC.
; Return peak RMS in xmm0 and quietest complete window RMS in xmm7.
measure_windows:
    push ebp
    mov ebp, esp
    sub esp, 20
    mov esi, [ebx + PCM]
    mov edi, [ebx + ENERGY]
    mov eax, [ebx + FRAMES]
    mov [ebp - 4], eax
    pxor xmm0, xmm0
    movsd xmm7, [infinity]
.window:
    mov ecx, [ebx + WINDOW]
    cmp ecx, [ebp - 4]
    cmova ecx, [ebp - 4]
    mov [ebp - 8], ecx
    cvtsi2sd xmm4, ecx
    pxor xmm3, xmm3
    mov dword [ebp - 12], 0
.channel:
    mov eax, [ebp - 12]
    lea edx, [esi + eax * 2]
    mov ecx, [ebp - 8]
    pxor xmm1, xmm1
    pxor xmm2, xmm2
    mov eax, [ebx + CHANNELS]
    add eax, eax
    mov [ebp - 16], eax
.sample:
    movsx eax, word [edx]
    cvtsi2sd xmm5, eax
    addsd xmm1, xmm5
    mulsd xmm5, xmm5
    addsd xmm2, xmm5
    add edx, [ebp - 16]
    dec ecx
    jnz .sample
    divsd xmm1, xmm4
    mulsd xmm1, xmm1
    divsd xmm2, xmm4
    subsd xmm2, xmm1
    maxsd xmm3, xmm2
    inc dword [ebp - 12]
    mov eax, [ebp - 12]
    cmp eax, [ebx + CHANNELS]
    jb .channel
    sqrtsd xmm3, xmm3
    movsd [edi], xmm3
    maxsd xmm0, xmm3
    mov eax, [ebp - 8]
    cmp eax, [ebx + WINDOW]
    jne .advance
    minsd xmm7, xmm3
.advance:
    add edi, 8
    mov ecx, eax
    imul ecx, [ebp - 16]
    add esi, ecx
    sub [ebp - 4], eax
    jnz .window
    leave
    ret

; Use both peak and noise floor. Skip isolated changes shorter than 10 ms
; by preserving a window's previous state when its neighbors agree.
collect_runs:
    push ebp
    mov ebp, esp
    sub esp, 24
    mov eax, [ebx + FRAMES]
    mov [ebp - 4], eax
    mov [ebx + TRAILING], eax
    movapd xmm1, xmm7
    mulsd xmm1, [noise_ratio]
    ucomisd xmm1, xmm0
    jb .threshold
    ; A file may start and end on a single uninterrupted pulse.
    ; Without a quiet window, only admit a short, nonzero file pulse.
    cmp dword [ebx + SETTLE], 0
    jne .empty
    pxor xmm2, xmm2
    ucomisd xmm0, xmm2
    jbe .empty
    mov eax, [ebx + RATE]
    cmp [ebx + FRAMES], eax
    ja .empty
    pxor xmm1, xmm1
.threshold:
    mulsd xmm0, [threshold]
    maxsd xmm0, xmm1
    mov esi, [ebx + ENERGY]
    mov edi, [ebx + RUNS]
    mov dword [ebp - 8], 0  ; count
    mov dword [ebp - 12], 0 ; current length
    mov dword [ebp - 16], 0 ; current state
    mov dword [ebp - 20], 0 ; previous raw state
.window:
    mov ecx, [ebx + WINDOW]
    cmp ecx, [ebp - 4]
    cmova ecx, [ebp - 4]
    xor eax, eax
    ucomisd xmm0, [esi]
    setb al
    mov edx, eax
    cmp [ebp - 4], ecx
    je .remember
    ucomisd xmm0, [esi + 8]
    setb dl
    cmp edx, [ebp - 20]
    cmovne edx, eax
.remember:
    mov [ebp - 20], eax
    mov eax, [ebp - 8]
    test eax, eax
    jnz .active
    test edx, edx
    jz .advance
    inc dword [ebp - 8]
    mov [ebp - 16], edx
.active:
    cmp edx, [ebp - 16]
    je .extend
    mov [ebp - 16], edx
    mov edx, [ebp - 12]
    mov [edi + eax * 4 - 4], edx
    inc dword [ebp - 8]
    mov dword [ebp - 12], 0
.extend:
    add [ebp - 12], ecx
.advance:
    add esi, 8
    sub [ebp - 4], ecx
    jnz .window
    mov eax, [ebp - 8]
    test eax, eax
    jz .empty
    mov edx, [ebp - 12]
    cmp dword [ebp - 16], 0
    je .trim_gap
    mov [edi + eax * 4 - 4], edx
    mov dword [ebx + TRAILING], 0
    leave
    ret
.trim_gap:
    mov [ebx + TRAILING], edx
    dec eax
    leave
    ret
.empty:
    xor eax, eax
    leave
    ret

milliseconds_to_frames:
    cvtsi2sd xmm0, esi
    cvtsi2sd xmm1, dword [ebx + RATE]
    mulsd xmm0, xmm1
    divsd xmm0, [milliseconds_per_second]
    ret

classify_run:
    mov eax, [ebx + RUNS]
    cvtsi2sd xmm2, dword [eax + ecx * 4]
    divsd xmm2, xmm0
    movsd xmm3, [one]
    ucomisd xmm2, [two]
    jb .done
    movsd xmm3, [three]
    test cl, 1
    jz .done
    ucomisd xmm2, [five]
    jb .done
    movsd xmm3, [seven]
.done:
    ret

score_runs:
    xor ecx, ecx
    pxor xmm1, xmm1
.run:
    call classify_run
    subsd xmm2, xmm3
    divsd xmm2, xmm3
    mulsd xmm2, xmm2
    addsd xmm1, xmm2
    inc ecx
    cmp ecx, edi
    jb .run
    cvtsi2sd xmm2, edi
    divsd xmm1, xmm2
    ret

render_runs:
    push esi
    xor ecx, ecx
    mov esi, 1
.run:
    call classify_run
    cvttsd2si eax, xmm3
    test cl, 1
    jnz .gap
    cmp esi, 128
    jae .next
    shr eax, 1
    lea esi, [esi * 2 + eax]
    jmp .next
.gap:
    cmp eax, 1
    je .next
    mov ah, al
    mov al, [morse_table + esi]
    mov [edx], al
    inc edx
    mov esi, 1
    cmp ah, 7
    jne .next
    mov byte [edx], ' '
    inc edx
.next:
    inc ecx
    cmp ecx, edi
    jb .run
    mov al, [morse_table + esi]
    mov [edx], al
    mov byte [edx + 1], 0
    pop esi
    ret

; int decode_written(const char *morse, char *text).
; Whitespace separates letters; slash separates words.
decode_written:
    push esi
    push edi
    mov esi, [esp + 12]
    mov edi, [esp + 16]
    mov ecx, 1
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
.flush:
    mov ah, al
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
    mov edx, 1
    jmp .next
.dot:
    add ecx, ecx
    jmp .check
.dash:
    lea ecx, [ecx * 2 + 1]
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
    mov byte [edi], 0
    xor eax, eax
.return:
    pop edi
    pop esi
    ret

; Internal shared alphabet, indexed by the encoded dot/dash bit string.
morse_lookup:
    movzx eax, byte [morse_table + eax]
    ret

section .rodata
align 8
one: dq 1.0
two: dq 2.0
three: dq 3.0
five: dq 5.0
seven: dq 7.0
seconds_per_word: dq 1.2
milliseconds_per_second: dq 1000.0
threshold: dq 0.2
noise_ratio: dq 2.0
ambiguity_margin: dq 0.02
infinity: dq 0x7ff0000000000000

%macro morse 2
    times (%1 - ($ - morse_table)) db '?'
    db %2
%endmacro
morse_table:
%include "alphabet.inc"
    times (256 - ($ - morse_table)) db '?'

section .note.GNU-stack noalloc noexec nowrite progbits

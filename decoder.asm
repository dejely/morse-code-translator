bits 32

global decode_morse
extern measure_windows, measure_tone_windows, collect_runs, morse_table

%include "src/decoder_layout.inc"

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
    cmp dword [ebx + TONE_WEIGHTS], 0
    je .broadband
    call measure_tone_windows
    jmp .segment
.broadband:
    call measure_windows
.segment:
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

section .rodata
align 8
one: dq 1.0
two: dq 2.0
three: dq 3.0
five: dq 5.0
seven: dq 7.0
seconds_per_word: dq 1.2
milliseconds_per_second: dq 1000.0
ambiguity_margin: dq 0.02
infinity: dq 0x7ff0000000000000

section .note.GNU-stack noalloc noexec nowrite progbits

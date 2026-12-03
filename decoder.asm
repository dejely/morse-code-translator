bits 32

global decode_morse
extern measure_windows, measure_tone_windows, collect_runs, morse_table

%include "src/decoder_layout.inc"

section .text
; ebx = decoder, edi = run count, xmm0 = frames per dot.
; cdecl: input pointer at [ebp + 8] after creating the stack frame.
; Return status in eax. Save the registers the C caller expects preserved.
; Locals [ebp - 20] and [ebp - 24] hold the timing score and winning speed.
decode_morse:
    push ebp
    mov ebp, esp
    push ebx
    push esi
    push edi
    sub esp, 12  ; Reserve eight bytes for the best score and four for its dot length.
    mov ebx, [ebp + 8]  ; Read the C argument after the saved frame pointer and return address.
    cmp dword [ebx + TONE_WEIGHTS], 0
    je .broadband
    call measure_tone_windows
    jmp .segment
.broadband:
    call measure_windows
.segment:
    call collect_runs
    mov edi, eax  ; Save the tone/gap run count across timing helper calls.
    mov eax, 1
    test edi, edi
    jz .done
    mov eax, 3  ; Default to waiting while the trailing pause is incomplete.
    mov ecx, [ebx + SETTLE]
    cmp [ebx + TRAILING], ecx
    jb .done
    ; With explicit speed, a dot lasts 1.2 / WPM seconds.
    mov eax, [ebx + WPM]
    test eax, eax
    jz .infer
    cvtsi2sd xmm0, dword [ebx + RATE]
    mulsd xmm0, [seconds_per_word]
    cvtsi2sd xmm1, eax
    divsd xmm0, xmm1  ; Convert the explicit WPM to frames per dot.
    mov edx, [ebx + OUTPUT]
    call render_runs
    jmp .success

; Try every whole-millisecond dot duration for 5 through 30 WPM. A lone
; pulse could be a dot or dash, so require an explicit speed for it.
.infer:
    cmp edi, 1
    je .ambiguous
    movsd xmm1, [infinity]
    movsd [ebp - 20], xmm1
    mov esi, 40  ; Start at the shortest candidate, corresponding to 30 WPM.
.score:
    call milliseconds_to_frames
    call score_runs
    ucomisd xmm1, [ebp - 20]
    jae .next
    movsd [ebp - 20], xmm1
    mov [ebp - 24], esi  ; Save the dot length that produced the lowest score so far.
.next:
    inc esi
    cmp esi, 240
    jle .score

    mov esi, [ebp - 24]
    call milliseconds_to_frames
    mov edx, [ebx + OUTPUT]
    call render_runs
    movsd xmm1, [ebp - 20]
    addsd xmm1, [ambiguity_margin]  ; Accept candidates within this score distance for comparison.
    movsd [ebp - 20], xmm1
    mov esi, 40
; Near-tied timing scores only matter if they change the decoded message.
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
    jne .ambiguous  ; Two plausible speeds yielded different ASCII text.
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

; esi = candidate dot duration in milliseconds. Return frames per dot in xmm0.
milliseconds_to_frames:
    cvtsi2sd xmm0, esi
    cvtsi2sd xmm1, dword [ebx + RATE]
    mulsd xmm0, xmm1
    divsd xmm0, [milliseconds_per_second]
    ret

; ecx = run index. Even indices are tones and odd indices are silences.
; xmm2 receives the observed duration in dot units. xmm3 receives the ideal
; duration using midpoint boundaries at 2 and 5 dot units.
classify_run:
    mov eax, [ebx + RUNS]
    cvtsi2sd xmm2, dword [eax + ecx * 4]  ; Load the run duration from the frame-count array.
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

; Return mean squared relative error in xmm1. Normalizing by ideal length
; limits how much an individual long gap can dominate the timing score.
score_runs:
    xor ecx, ecx
    pxor xmm1, xmm1
.run:
    call classify_run
    subsd xmm2, xmm3  ; Subtract ideal duration from observed duration.
    divsd xmm2, xmm3  ; Normalize the error by the ideal duration.
    mulsd xmm2, xmm2
    addsd xmm1, xmm2
    inc ecx
    cmp ecx, edi
    jb .run
    cvtsi2sd xmm2, edi
    divsd xmm1, xmm2
    ret

; edx = destination buffer. esi starts as the leading 1 of a Morse table
; index. Shift in 0 for dot and 1 for dash, then emit on a letter/word gap.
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
    lea esi, [esi * 2 + eax]  ; Append the current mark bit to the running table index.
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
    ; Run lists end on a tone. Flush that last symbol and terminate the string.
    mov al, [morse_table + esi]
    mov [edx], al
    mov byte [edx + 1], 0  ; Terminate the output after emitting the last character.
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

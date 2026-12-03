bits 32

global measure_windows, measure_tone_windows, collect_runs

%include "src/decoder_layout.inc"

section .text
; Internal decoder convention: ebx points to struct decoder.
; These routines may change esi, edi and caller-saved registers.

; Measure each channel independently using variance, which removes DC.
; Return peak RMS in xmm0 and quietest complete window RMS in xmm7.
measure_windows:
    push ebp
    mov ebp, esp
    sub esp, 20
    mov esi, [ebx + PCM]
    mov edi, [ebx + ENERGY]
    mov eax, [ebx + FRAMES]
    ; Locals track frames remaining, current window size, channel index and stride.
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
    movsx eax, word [edx]  ; Read one signed 16-bit PCM value with its sign extended.
    cvtsi2sd xmm5, eax
    addsd xmm1, xmm5
    mulsd xmm5, xmm5
    addsd xmm2, xmm5
    add edx, [ebp - 16]  ; Step to the same channel in the next interleaved frame.
    dec ecx
    jnz .sample
    ; Variance = mean(sample squared) - mean(sample) squared. Keep the louder
    ; channel so a quiet stereo channel cannot dilute the active one.
    divsd xmm1, xmm4
    mulsd xmm1, xmm1
    divsd xmm2, xmm4
    subsd xmm2, xmm1  ; Subtract the squared mean from the mean square.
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
    minsd xmm7, xmm3  ; Track the quietest full window as the floor estimate.
.advance:
    add edi, 8
    mov ecx, eax
    imul ecx, [ebp - 16]
    add esi, ecx
    sub [ebp - 4], eax
    jnz .window
    leave
    ret

; Project each mono microphone window onto tapered sine and cosine
; references. The magnitude detects the target beep at any phase.
; As with broadband measurement, return the peak and quietest full window.
measure_tone_windows:
    sub esp, 8
    mov eax, [ebx + WINDOW]
    shl eax, 4
    add eax, [ebx + TONE_WEIGHTS]
    ; Keep both the full-window end and the current window end on the stack.
    ; A partial final window contributes energy but cannot set the noise floor.
    mov [esp + 4], eax
    cvtsi2sd xmm5, dword [ebx + WINDOW]
    mulsd xmm5, [tone_energy_floor]
    mov esi, [ebx + PCM]
    mov edi, [ebx + ENERGY]
    mov ecx, [ebx + FRAMES]
    pxor xmm0, xmm0
    movsd xmm7, [infinity]
.window:
    mov edx, [ebx + WINDOW]
    cmp edx, ecx
    cmova edx, ecx
    sub ecx, edx
    ; Accumulate both projections and the unfiltered input energy.
    pxor xmm1, xmm1
    pxor xmm4, xmm4
    mov eax, [ebx + TONE_WEIGHTS]
    shl edx, 4
    add edx, eax
    mov [esp], edx
.sample:
    movsx edx, word [esi]
    cvtsi2sd xmm2, edx
    unpcklpd xmm2, xmm2  ; Duplicate the sample for the cosine and sine lanes.
    movapd xmm3, xmm2
    mulsd xmm3, xmm3
    addsd xmm4, xmm3
    movupd xmm3, [eax]
    mulpd xmm2, xmm3  ; Weight both lanes in this sample position.
    addpd xmm1, xmm2
    add esi, 2
    add eax, 16
    cmp eax, [esp]
    jb .sample
    mulpd xmm1, xmm1
    movapd xmm2, xmm1
    unpckhpd xmm2, xmm2  ; Move the squared sine projection into the low lane.
    addsd xmm1, xmm2  ; Combine squared projections into phase-independent energy.
    ; Suppress windows where target energy is too small relative to
    ; broadband energy. This keeps ambient noise from opening a new run.
    mulsd xmm4, xmm5
    ucomisd xmm1, xmm4
    jae .detected
    pxor xmm1, xmm1
.detected:
    sqrtsd xmm1, xmm1
    movsd [edi], xmm1
    maxsd xmm0, xmm1  ; Keep the largest measured target amplitude.
    cmp eax, [esp + 4]
    jne .advance
    minsd xmm7, xmm1
.advance:
    add edi, 8
    test ecx, ecx
    jnz .window
    add esp, 8
    ret

; Use both peak and noise floor. Skip isolated changes shorter than 10 ms
; by preserving a window's previous state when its neighbors agree.
collect_runs:
    push ebp
    mov ebp, esp
    sub esp, 24
    mov eax, [ebx + FRAMES]
    mov [ebp - 4], eax
    mov [ebx + TRAILING], eax  ; Treat the full buffer as quiet until a tone is found.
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
; The per-window gate is the greater of 20% of the peak or twice the floor.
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
    setb al  ; Set tone state when the current window exceeds the gate.
    mov edx, eax
    ; Look ahead only when another window exists. If the previous and next
    ; raw states agree, use their state to suppress a one-window spike or dip.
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
    inc dword [ebp - 8]  ; Open the first run only when tone starts.
    mov [ebp - 16], edx
.active:
    cmp edx, [ebp - 16]
    je .extend
    mov [ebp - 16], edx
    mov edx, [ebp - 12]
    mov [edi + eax * 4 - 4], edx  ; Store the completed run in its zero-based slot.
    inc dword [ebp - 8]
    mov dword [ebp - 12], 0
.extend:
    add [ebp - 12], ecx  ; Accumulate the actual frame count, including a partial window.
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
; Trailing quiet ends live capture but is excluded from timing estimation.
.trim_gap:
    mov [ebx + TRAILING], edx
    dec eax  ; Drop the final quiet run from the timing input.
    leave
    ret
.empty:
    xor eax, eax
    leave
    ret

section .rodata
align 8
threshold: dq 0.2
tone_energy_floor: dq 0.0004
noise_ratio: dq 2.0
infinity: dq 0x7ff0000000000000

section .note.GNU-stack noalloc noexec nowrite progbits

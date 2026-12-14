; Every sound device that source/sound_ports.v adds, one after another, with
; its name on the screen. 3.5MHz. For the MIDI part something has to be
; listening on the MIDI pin.
;
;   tools/pasmo.exe --tapbas testapp/sndtest/sndtest.asm testapp/sndtest/sndtest.tap

	org 32768

start:	ld a,2
	call $1601		; the upper screen
	ld hl,t_covox
	call print
	ld de,$fbfb
	call tone
	ld hl,t_sdl
	call print
	ld de,$0f1f
	call tone
	ld hl,t_sdr
	call print
	ld de,$4f5f
	call tone
	ld hl,t_saa
	call print
	call saa
	ld hl,t_midi
	call print
	call midi
	ld hl,t_end
print:	ld a,(hl)
	or a
	ret z
	rst $10
	inc hl
	jr print

; ---- a sine of some 440Hz for a second into the ports D and E
tone:	di
	ld ix,440
t_per:	ld hl,sine
	ld b,32
t_smp:	ld a,(hl)
	inc hl
	ld c,d
	out (c),a
	ld c,e
	out (c),a
	ld c,12
t_wait:	dec c
	jr nz,t_wait
	djnz t_smp
	dec ix
	ld a,ixh
	or ixl
	jr nz,t_per
	ei
pause:	ld b,25
wait:	halt
	djnz wait
	ret

; ---- C on the left, E in the middle, G on the right, then all off
saa:	ld hl,s_regs
s_next:	ld a,(hl)
	cp $ff
	jr z,s_end
	inc hl
	cp $80
	jr z,s_wait
	ld bc,$01ff
	out (c),a
	ld a,(hl)
	inc hl
	dec b
	out (c),a
	jr s_next
s_wait:	call pause
	jr s_next
s_end:	ld bc,$fffd
	out (c),a		; $FF: its clock stopped
	jr pause

s_regs:	db $1c,$02, $1c,$00, $15,$00, $18,$00, $19,$00
	db $00,$0f, $01,$bb, $02,$f0
	db $08,33,  $09,132, $0a,192, $10,$33, $11,$03
	db $14,$01, $1c,$01, $80, $14,$03, $80, $14,$07, $80, $80
	db $14,$00, $1c,$00, $ff

; ---- a scale, piano, channel 1
midi:	ld bc,$fffd
	ld a,$fe
	out (c),a		; the first AY
	ld a,14			; the line idle first, then port A an output:
	out (c),a		; the other way round it would blip
	ld b,$bf
	ld a,$fe
	out (c),a
	ld b,$ff
	ld a,7
	out (c),a
	ld b,$bf
	ld a,$ff
	out (c),a
	ld b,$ff
	ld a,14
	out (c),a
	halt
	ld a,$c0
	call send
	xor a
	call send
	ld hl,scale
m_note:	ld a,(hl)
	or a
	ret z
	push hl
	push af
	ld a,$90
	call send
	pop af
	push af
	call send
	ld a,$70
	call send
	ld b,15
	call wait
	ld a,$80
	call send
	pop af
	call send
	ld a,$40
	call send
	pop hl
	inc hl
	jr m_note
scale:	db 60,62,64,65,67,69,71,72,0

; A to MIDI: 31250 baud, 112 T a bit, register 14 already selected
send:	di
	ld bc,$bffd
	ld d,a
	ld a,$fa
	out (c),a
	ld a,r			; 9
	ld e,8			; 7
b_next:	ld l,3			; 50 with the loop
b_wait:	dec l
	jr nz,b_wait
	nop
	nop
	rr d
	sbc a,a
	and 4
	or $fa
	out (c),a
	dec e
	jr nz,b_next
	ld l,5			; 82
b_last:	dec l
	jr nz,b_last
	ld a,$fe
	out (c),a
	ld l,8
b_stop:	dec l
	jr nz,b_stop
	ei
	ret

sine:	db 128,152,176,198,218,234,245,253,255,253,245,234,218,198,176,152
	db 128,103,79,57,37,21,10,2,0,2,10,21,37,57,79,103

t_covox: db "Covox $FB",13,0
t_sdl:	db "SounDrive left $0F $1F",13,0
t_sdr:	db "SounDrive right $4F $5F",13,0
t_saa:	db "SAA1099: left, both, right",13,0
t_midi:	db "MIDI, pin 72",13,0
t_end:	db "Done",13,0

	end start

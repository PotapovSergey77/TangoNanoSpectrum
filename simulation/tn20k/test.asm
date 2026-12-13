; Put in place of the 48K ROM by tb_tn20k.v. Writes a screen, then walks
; RAM banks through $7FFD writing and reading back, for as long as the
; run lasts. Good and bad passes are counted at $8000 and $8002.
	org 0
	di
	ld sp,$bff0
	ld a,2
	out ($fe),a
	ld hl,$4000
	ld de,$4001
	ld bc,6143
	ld (hl),$0f
	ldir
; attributes: 0,1,2.. 255 and round again
	ld hl,$5800
	ld bc,768
	xor a
at:	ld (hl),a
	inc hl
	inc a
	ld d,a
	dec bc
	ld a,b
	or c
	ld a,d
	jr nz,at
	ld hl,0
	ld ($8000),hl
	ld ($8002),hl
	ld ($8004),hl
	ld ($8006),hl
	ld ix,$a5
pass:	ld e,0
wb:	ld bc,$7ffd
	out (c),e
	ld hl,$c100+3
	ld d,40
w1:	ld a,l
	xor e
	xor ixl
	ld (hl),a
	ld a,l
	add a,h
	ld l,a
	inc h
	ld a,h
	or $c0
	ld h,a
	dec d
	jr nz,w1
	inc e
	bit 3,e
	jr z,wb
	ld e,0
rb:	ld bc,$7ffd
	out (c),e
	ld hl,$c100+3
	ld d,40
r1:	ld a,l
	xor e
	xor ixl
	cp (hl)
	jr z,ok
	ld bc,($8002)
	inc bc
	ld ($8002),bc
ok:	ld a,l
	add a,h
	ld l,a
	inc h
	ld a,h
	or $c0
	ld h,a
	dec d
	jr nz,r1
	inc e
	bit 3,e
	jr z,rb
	ld bc,($8000)
	inc bc
	ld ($8000),bc
	inc ixl
; General Sound: the status at rest, with a command just written, and one
; pass later, to $8004 to $8006. $FF is no card.
	ld bc,$00bb
	in a,(c)
	ld ($8006),a
	inc a
	jr z,nogs
	ld a,($8005)
	or a
	jr nz,nogs
	in a,(c)
	ld ($8004),a
	out (c),b
	in a,(c)
	ld ($8005),a
nogs:	ld bc,$7ffd
	xor a
	out (c),a
	jp pass


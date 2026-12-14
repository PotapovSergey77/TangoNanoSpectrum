/* 8K, the program first and the stack down from the top */
SECTIONS
{
	. = 0;
	.text : { *(.start) *(.text*) *(.rodata*) *(.srodata*) *(.data*) *(.sdata*) }
	.bss (NOLOAD) : { *(.bss*) *(.sbss*) *(COMMON) end = .; }
	ASSERT(end < 0x2000 - 256, "no room for the stack")
}

/* Linker script for the architecture tests on our SoC (rtl/soc_map.vh): RAM at 0, where
 * the CPU starts. 256 KiB, more than the board's 32: the largest test (I-jal-00) is
 * 141 KB, so make arch builds run_tb with WORDS = 65536. RAM_LENGTH must match the RAM
 * region in sail.json. The layout is the framework's (from its SERV config).
 */
RAM_ORIGIN = 0x00000000;
RAM_LENGTH = 0x40000;
TEST_BASE = RAM_ORIGIN;
NUM_HARTS = 1;

/* For C tests only: assembly tests set their own (the framework passes 128 bytes). */
STACK_SIZE = 0x4000;

OUTPUT_ARCH( "riscv" )
ENTRY(rvtest_entry_point)

MEMORY
{
  ram (rwx) : ORIGIN = RAM_ORIGIN, LENGTH = RAM_LENGTH
}

PROVIDE(__stack_size = STACK_SIZE);
PROVIDE(__num_harts = NUM_HARTS);

SECTIONS
{
  ASSERT(TEST_BASE >= ORIGIN(ram) && TEST_BASE < ORIGIN(ram) + LENGTH(ram), "TEST_BASE is outside RAM")

  .text.init   TEST_BASE : { *(.text.init) } > ram
  .text.rvtest . : { *(.text.rvtest) *(.text.rvtest.*) } > ram

  . = ALIGN(0x4000);
  .rodata . : { *(.rodata) *(.rodata.*) *(.srodata) *(.srodata.*) } > ram
  .data   . : { *(.data) *(.data.*) *(.sdata) *(.sdata.*) } > ram

  . = ALIGN(16);
  .bss . : {
    __bss_start = .;
    *(.sbss) *(.sbss.*) *(.bss) *(.bss.*) *(COMMON)
    . = ALIGN(16);
    __bss_end = .;
  } > ram

  . = ALIGN(16);
  __stack_bottom = .;
  . += __stack_size * __num_harts;
  __stack_top = .;

  /* Our code (rvmodel_macros.h) after the data: the self-checking ELF and the one Sail
     runs (whose printing and halting are Sail's) then agree on every data address. */
  . = ALIGN(0x1000);
  .text.rvmodel . : { *(.text.rvmodel) *(.text.rvmodel.*) *(.text) *(.text.*) } > ram

  . = ALIGN(0x1000);
  _end = .;

  ASSERT(_end <= ORIGIN(ram) + LENGTH(ram), "test exceeds RAM: raise RAM_LENGTH here, the RAM region in sail.json and WORDS in the Makefile")
}

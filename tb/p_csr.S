# p_csr.S — the CSR instructions and the two counters, cycle and instret.
#
# instret counts instructions, so its values are the same on every core and
# memory: soc_tb checks them exactly. cycle depends on the memory (and, later,
# on the pipeline), so for cycle the program checks properties itself and
# leaves 0/1 answers. (So the retire log differs between memories in one
# line: x8, the number of cycles a stretch took.)
#
# Test data follows the rule "a wrong implementation gives a different answer":
# set/clear use bit patterns where OR differs from XOR and AND-NOT from AND;
# the counters are pushed to 0xFFFFFFFF so a missing carry into the high half
# shows; the illegal accesses target a register holding a value nothing else
# produces.
    .text
    .globl _start
_start:
    # --- instret is exact: count instructions, loads included ---
    rdinstret x1                # 0: nothing has retired before the first instruction
    rdcycle   x2                # cycles so far: some value
    rdinstret x3                # 2
    lw    x4, 0(x0)             # a load may stall for cycles on slow memory,
    lw    x4, 4(x0)             # but it is one instruction
    lw    x4, 8(x0)
    rdinstret x5                # 6
    rdcycle   x6
    sub   x7, x5, x3            # 4: the three loads and the rdinstret at x3
    sub   x8, x6, x2            # cycles across 6 instructions (x2's read .. x5's)
    sltiu x9, x8, 6             # 0: at least one cycle per instruction
    sltiu x10, x8, 100          # 1: and not a counter running wild

    # --- write, set, clear: on minstreth (it moves only on a carry) ---
    li     x11, 0xF0F0F0F0
    csrrw  x12, minstreth, x11  # x12 = 0 (old); minstreth = F0F0F0F0
    li     x13, 0x0F00000F
    csrrs  x14, minstreth, x13  # x14 = F0F0F0F0; minstreth = FFF0F0FF (XOR would match: next)
    csrrci x15, minstreth, 0x11 # x15 = FFF0F0FF; minstreth = FFF0F0EE
    csrrsi x16, minstreth, 0x18 # x16 = FFF0F0EE; minstreth = FFF0F0FE (bit 3 already set: XOR gives F6)
    li     x17, 0xFF0000FF
    csrrc  x0, minstreth, x17   # rd = x0: write only; minstreth = 00F0F000
    csrrwi x18, minstreth, 0x15 # x18 = 00F0F000; minstreth = 15
    csrr   x19, instreth        # 15, through the read-only copy

    # --- carries into the high halves ---
    li     x20, -2
    csrw   mcycle, x20          # mcycle = FFFFFFFE (mcycleh is 0: 2^32 cycles away)
    nop
    nop
    csrr   x21, mcycleh         # 1: the low half has wrapped (>= 2 cycles later)
    csrr   x22, cycleh          # 1: the same counter, read-only copy
    li     x23, 0x77
    csrw   minstreth, x23
    li     x24, -1
    csrw   minstret, x24        # a write beats the increment: the next reads FFFFFFFF
    csrr   x25, minstret        # FFFFFFFF; as it retires the counter wraps to 0
    csrr   x26, minstreth       # 78: 77 + the carry

    # --- illegal: no effect, and not counted ---
    li     x27, 0x5A5A5A5A      # (instret low half: 0 after the wrap, 1 after x26,
    li     x30, 0               #  so these three instructions make it 4)
    rdinstret x28               # 4
    csrrw  x27, cycle, x11      # a write to a read-only CSR
    csrrs  x27, cycle, x30      # set bits from a register (holding 0): a write too
    csrrs  x27, 0x7C0, x0       # a CSR that does not exist
    rdtime x27                  # time: not yet (it needs a timer)
    ecall                       # SYSTEM with funct3 000: not until traps
    rdinstret x29               # 5: none of the five illegal ones retired
    sub    x31, x29, x28        # 1

loop:
    jal   x0, loop

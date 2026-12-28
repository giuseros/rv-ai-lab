# DE10-Nano reference documents

Vendor documents this board's files were written from. They are copyrighted by
their publishers, so they aren't in the repo (`.gitignore`: `boards/*/reference/*.pdf`);
download them into this folder.

## DE10-Nano User Manual (Terasic)

- **Official source:** terasic.com.tw → DE10-Nano → Resources → *DE10-Nano User Manual*
  (also in the board's System CD, folder `Manual/`).
- **Edition used:** 31 December 2019.
  - SHA-256 `cd709cb8c9cf425a81404a49f6b9ed1f67283767954657fe0ca2232fd84d84b2`.
- **Save as:** `DE10-Nano_User_Manual.pdf`

Used for `pins.tcl`: the pin tables in §3.6.1 (keys, switches, LEDs) and the clock
table; cross-checked against `DE10_NANO_SoC_GHRD.qsf` in the same System CD.

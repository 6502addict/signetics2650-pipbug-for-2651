<img width="3320" height="2080" alt="system_pipbug" src="https://github.com/user-attachments/assets/b011f3d6-887f-4bf2-b60a-5b3a4e926f81" />
# signetics2650-pipbug-for-2651

A Signetics 2650 computer on a Tang Nano 9K, written in VHDL. It runs PIPBUG
modified to talk to a Signetics 2651 serial port, and it has an HDMI text
terminal (40 or 80 columns) with a USB keyboard.

<img width="3320" height="2080" alt="system_pipbug" src="https://github.com/user-attachments/assets/b011f3d6-887f-4bf2-b60a-5b3a4e926f81" />

## What you get

- A Signetics 2650 CPU core, running from 2 MHz (the speed of the real 2650A) up to 10 MHz.
- PIPBUG in a 1 KB ROM, adapted for the 2651 (the original PIPBUG uses the SENSE and FLAG pins).
- A 2651 serial port (PCI), on the USB-serial adapter and on the screen.
- RAM from 2 KB up to 32 KB, in the FPGA block RAM.
- An HDMI text terminal, 640x480 at 60 Hz, 80x30 or 40x30 characters (the button changes the mode).
- A USB keyboard, through a XIAO RP2040 that sends the characters over a serial line.

## What you need

- A Tang Nano 9K board and the Gowin EDA software.
- A 3.3 V USB-serial adapter, for the terminal on the PC.
- A monitor with an HDMI input (see "Known problems" for TVs).
- Optional: a XIAO RP2040 and a USB keyboard.

## Memory map

| Address     | What                                  |
|-------------|---------------------------------------|
| 0000-03FF   | ROM: PIPBUG for the 2651 (1 KB)       |
| 0400-7FFB   | RAM (size set by `MEMORY_SIZE_KB`)    |
| 7FFC-7FFF   | Signetics 2651 serial port            |

PIPBUG keeps its variables at 0400-0436. Programs for the RAM start above that.

## Configuration

Everything you may want to change is in the "Board Configuration Parameters"
section at the top of the top-level file (`src/pipbug2651_top.vhd`).
You do not need to look inside the other modules.

| Constant         | Meaning                                         | Default |
|------------------|-------------------------------------------------|---------|
| `CLOCK_HZ`       | Board clock                                     | 27 MHz  |
| `VIDEO_CLOCK_HZ` | Pixel clock made by the PLL (do not change)     | 25.2 MHz|
| `CPU_SPEED_MHZ`  | CPU speed, 1 to 10 (2650A = 2)                  | 2       |
| `CPU_BAUD`       | Serial line to the PC                           | 9600    |
| `MEMORY_SIZE_KB` | Memory, 2 to 32 (power of two, ROM included)    | 32      |
| `KBD_BAUD`       | Serial line of the keyboard                     | 9600    |
| `KBD_UPPERCASE`  | Keyboard sends capital letters only             | true    |

The serial speed is made by dividing the 27 MHz clock by a whole number.
Use these speeds; they are accurate to better than 0.2 %:

| Baud  | Error   |
|-------|---------|
| 300   | -0.02 % |
| 600   | +0.02 % |
| 1200  | +0.02 % |
| 2400  | -0.12 % |
| 4800  | -0.12 % |
| 9600  | -0.12 % |
| 19200 | -0.12 % |
| 38400 | -0.12 % |

Do not use 57600 (-2.3 %) or 115200 (+4.6 %).

## Build and load

1. Open Gowin EDA, create a project for the GW1NR-LV9QN88PC6/I5.
2. Add all the `.vhd` files of `src/`, the constraints `src/pipbug.cst`
   and the timing constraints `src/pipbug.sdc`.
3. Set `pipbug2651_top` as the top-level module.
4. Run Synthesize, then Place & Route, then program the board.
5. Open a terminal program on the PC at the `CPU_BAUD` speed, 8 bits, no parity, 1 stop bit.
   Press the reset button: PIPBUG answers on the terminal and on the screen.

## Using PIPBUG

Type a command letter at the prompt. The letters in the ROM are
A, B, C, D, G, L and S (alter, breakpoints, dump, go, load, status);
see the Signetics PIPBUG documentation for the exact syntax.
For example, `D 0000 0050` dumps the memory from 0000 to 0050.

## Pins

| Signal                | Pin(s)         | Notes                         |
|-----------------------|----------------|-------------------------------|
| `clk`                 | 52             | 27 MHz                        |
| `reset_n`             | 4              | button                        |
| `mode_btn_n`          | 3              | button: 40 / 80 columns       |
| `serial_in`           | 18             | from the USB-serial adapter   |
| `serial_out`          | 17             | to the USB-serial adapter     |
| `kbd_rx`              | 25             | from the XIAO RP2040          |
| `tmds_clk_p/n`        | 69 / 68        | HDMI                          |
| `tmds_d_p/n(0)`       | 71 / 70        | HDMI                          |
| `tmds_d_p/n(1)`       | 73 / 72        | HDMI                          |
| `tmds_d_p/n(2)`       | 75 / 74        | HDMI                          |

The HDMI pins and their settings come from the Sipeed Tang Nano 9K HDMI example.

## Warnings in the Gowin report

These warnings are normal and do not stop the design from working:

- `TA1117 Can't calculate clocks' relationship` for `tty/clk16_cpu`,
  `computer/serial_clk_*` and `pixel_clk`: the serial clocks are slow divided
  clocks, independent from the pixel clock. The signals that cross between them are
  re-synchronised with two flip-flops.
- `NL0002 ... clock_divider ... is swept`: Gowin merges two identical clock dividers
  (same speed). 9600 check why it shows for `kbd_baud_clock` in the default configuration.

## Known problems

- **Some TVs do not display the HDMI output.** It works on PC monitors. The cause is not
  yet known (the +5 V on the HDMI connector, or the signal levels). A composite output is planned.
- **The board may refuse to be programmed with the XIAO connected on pin 25.**
  Disconnect the XIAO line while programming.


## Project layout

/impl                               gowin binary files (impl/pnr/pipbug.fs contains the binary file for tang nano 9k
/src                                projects source files
/src/modules                        standard vhdl modules
/src/terminal_hdmi                  hdmi terminal modules
/softwares/usb-to-ascii-kbd-serial  keyboard xiao source code for the ascii keyboard (binary in usb-to-ascii-kbd-serial.uf2)
/softwares/tools                    source code for the assembler and disassembler
/softwares/rom                      source code for pipbug2651 (run `make` to assemble it and build pipbug2651_rom.vhd)

## Credits and licence

- The text font is koi8x16 from the X.Org `font-misc-cyrillic` package, which may be
  distributed and modified without restrictions.
- The HDMI pin definitions come from the Sipeed Tang Nano 9K examples.
- PIPBUG is a Signetics monitor. rebuild from https://frank.pocnet.net/other/sos/Philips_2650/Philips_(Signetics)_2650_SS50.pdf
- The keyboard firmware uses the Raspberry Pi pico-sdk.
- this development would have never existed without the help of claude sonnet
  a great source of information, compilation of date, creation of some modules from my old code 
  (example converting my mc6850 uart into pci2650.so) recreation of pipbug source from pdf.
  
The code in this repository is under the BSD 3-Clause licence, see `LICENSE`.

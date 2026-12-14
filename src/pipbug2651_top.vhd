--------------------------------------------------------------------------------
--  pipbug2651_hdmi.vhd : PIPBUG 2650 computer + HDMI screen + XIAO keyboard
--
--  The computer is pipbug2651 (unchanged).  The terminal wires are those of the
--  NIBL machine :
--      the computer TxD  -> terminal (the screen)  and -> serial_out (the USB serial)
--      the computer RxD  <- serial_in (the USB serial)  AND  the terminal keyboard line
--  (both lines idle high, so the AND merges them : a key typed on the XIAO and a
--  character typed in the USB terminal both arrive at the 2651).
--
--      clk         27 MHz (pin 52)
--      reset_n     push button S2 (pin 4), active low
--      mode_btn_n  push button S1 (pin 3), active low : each press switches the
--                  screen between 80 and 40 columns
--      kbd_rx      serial line of the XIAO (9600 baud, 8N1)
--      tmds_*      the HDMI connector
--
--  Clocks : the computer runs on the 27 MHz clock, the terminal and the screen on
--  the 25.2 MHz pixel clock made by dvi_tx.  The serial lines between the two
--  domains are slow and are resynchronised by two flip-flops on each side.
--------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

entity pipbug2651_top is
    port (
        clk         : in  std_logic;
        reset_n     : in  std_logic;
        mode_btn_n  : in  std_logic;

        serial_in   : in  std_logic;
        serial_out  : out std_logic;
        kbd_rx      : in  std_logic;

        tmds_clk_p  : out std_logic;
        tmds_clk_n  : out std_logic;
        tmds_d_p    : out std_logic_vector(2 downto 0);
        tmds_d_n    : out std_logic_vector(2 downto 0)
    );
end entity pipbug2651_top;

architecture rtl of pipbug2651_top is

    component pipbug2651_core is
      generic (
        CLOCK_HZ  : positive := 27000000;
        CPU_HZ    : positive := 2000000;           -- the clock of the 2650 (2 MHz is the 2650A maximum)
        BAUD      : positive := 9600;              -- the serial line, MR2 of the 2651 is not used
        ADDR_BITS : positive := 15                 -- limit of ram area
      );
      port (
        clk        : in  std_logic;
        reset_n    : in  std_logic;               -- push button, active low
        serial_in  : in  std_logic;
        serial_out : out std_logic
      );
    end component;

    component terminal_hdmi is
        generic (
            CLOCK_HZ      : positive := 25_200_000;
            CPU_BAUD      : positive := 9600;     -- the serial line of the computer
            KBD_BAUD      : positive := 9600;     -- the serial line of the keyboard
            KBD_UPPERCASE : boolean  := true
        );
        port (
            clock     : in  std_logic;            -- the pixel clock, 25.2 MHz
            reset_n   : in  std_logic;

            from_cpu  : in  std_logic;
            to_cpu    : out std_logic;
            kbd_rx    : in  std_logic;

            wide      : in  std_logic;            -- '1' = 80 columns, '0' = 40

            red       : out std_logic_vector(7 downto 0);
            green     : out std_logic_vector(7 downto 0);
            blue      : out std_logic_vector(7 downto 0);
            de        : out std_logic;
            hsync     : out std_logic;
            vsync     : out std_logic
        );
    end component;

    component dvi_output is
        port (
            clock_27  : in  std_logic;
            reset_n   : in  std_logic;

            pixel_clk : out std_logic;              -- 25.2 MHz
            locked    : out std_logic;              -- the PLL is locked

            red       : in  std_logic_vector(7 downto 0);
            green     : in  std_logic_vector(7 downto 0);
            blue      : in  std_logic_vector(7 downto 0);
            de        : in  std_logic;
            hsync     : in  std_logic;
            vsync     : in  std_logic;

            tmds_clk_p  : out std_logic;
            tmds_clk_n  : out std_logic;
            tmds_d_p    : out std_logic_vector(2 downto 0);
            tmds_d_n    : out std_logic_vector(2 downto 0)
        );
    end component;

    -- number of address bits needed for a given size in bytes (rounded up)
    function log2_ceil (value : positive) return natural is
        variable bits : natural  := 0;
        variable size : positive := 1;
    begin
        while size < value loop
            size := size * 2;
            bits := bits + 1;
        end loop;
        return bits;
    end function log2_ceil;

    --------------------------------------------------------------------------
    -- Notes about the serial speed
    --------------------------------------------------------------------------
    -- the serial speed (BAUD) must be chosen in this table:
    --
    -- BAUD  error of the real rate, with a 27 MHz clock (serial_clk divider in pipbug2651_core)
    --
    --   BAUD    ERROR
    --     300   -0.02 %
    --     600   +0.02 %
    --    1200   +0.02 %
    --    2400   -0.12 %
    --    4800   -0.12 %
    --    9600   -0.12 %
    --   19200   -0.12 %
    --   38400   -0.12 %
    --
    -- Above 38400 the error grows (57600: -2.3 %, 115200: +4.6 %): do not use.

    --------------------------------------------------------------------------
    -- standard configuration for pipbug
    --------------------------------------------------------------------------
--  constant CLOCK_HZ       : positive := 27_000_000;         -- FPGA clock speed
--  constant VIDEO_CLOCK_HZ : positive := 25_200_000;         -- must match the pll settings
--  constant CPU_SPEED_MHZ  : positive range 1 to 10 := 2;    -- CPU speed in MHz: 1, 2 ... 10 (2650A = 2)    
--  constant CPU_BAUD       : positive := 9600;               -- the serial line, MR2 of the 2651 is not used
--  constant MEMORY_SIZE_KB : positive range 2 to 32 := 4;    -- memory in KB: 2, 4, 8, 16, 32 (ROM included)  
--  constant KBD_BAUD       : positive := 9600;               -- usb keyboard serial line speed
--  constant KBD_UPPERCASE  : boolean  := true;               -- pipbug wants uppercase

    -- microworld basic need at least 8K ram

    --------------------------------------------------------------------------
    -- maximum configuration
    --------------------------------------------------------------------------
--   constant CLOCK_HZ       : positive := 27_000_000;         -- FPGA clock speed
--   constant VIDEO_CLOCK_HZ : positive := 25_200_000;         -- must match the pll settings
--   constant CPU_SPEED_MHZ  : positive range 1 to 10 := 10;   -- CPU speed in MHz: 1, 2 ... 10 (2650A = 2)    
--   constant CPU_BAUD       : positive := 9600;               -- the serial line, MR2 of the 2651 is not used
--   constant MEMORY_SIZE_KB : positive range 2 to 32 := 32;   -- memory in KB: 2, 4, 8, 16, 32 (ROM included)  
--   constant KBD_BAUD       : positive := 9600;               -- usb keyboard serial line speed
--   constant KBD_UPPERCASE  : boolean  := true;               -- pipbug wants uppercase

    --------------------------------------------------------------------------
    -- Board Configuration Parameters 
    --------------------------------------------------------------------------
    constant CLOCK_HZ       : positive := 27_000_000;          -- FPGA clock speed
    constant VIDEO_CLOCK_HZ : positive := 25_200_000;
    constant CPU_SPEED_MHZ  : positive range 1 to 10 := 10;    -- CPU speed in MHz: 1, 2 ... 10 (2650A = 2)    
    constant CPU_BAUD       : positive := 9600;                -- the serial line, MR2 of the 2651 is not used
    constant MEMORY_SIZE_KB : positive range 2 to 32 := 32;     -- memory in KB: 2, 4, 8, 16, 32 (ROM included)  
    constant KBD_BAUD       : positive := 9600;               -- usb keyboard serial line speed
    constant KBD_UPPERCASE  : boolean  := true;

    --------------------------------------------------------------------------
    -- Derived parameters do not modify
    --------------------------------------------------------------------------
    -- do not edit: derived from CPU_SPEED_MHZ
    constant CPU_HZ        : positive := CPU_SPEED_MHZ * 1_000_000;
    -- do not edit: derived from MEMORY_SIZE_KB
    constant ADDR_BITS      : positive := log2_ceil(MEMORY_SIZE_KB * 1024);

    signal pixel_clk     : std_logic;
    signal pll_locked    : std_logic;
    signal reset_pix_n   : std_logic := '0';
    signal reset_meta    : std_logic := '0';

    signal cpu_tx        : std_logic;                 -- TxD of the 2651
    signal cpu_rx        : std_logic;                 -- RxD of the 2651
    signal term_to_cpu   : std_logic;
    signal rx_meta       : std_logic := '1';
    signal rx_sync       : std_logic := '1';

    signal wide          : std_logic := '1';
    signal btn_meta      : std_logic := '1';
    signal btn_sync      : std_logic := '1';
    signal btn_stable    : std_logic := '1';
    signal btn_count     : unsigned(19 downto 0) := (others => '0');   -- 41 ms at 25.2 MHz

    signal red, green, blue : std_logic_vector(7 downto 0);
    signal de, hsync, vsync : std_logic;

begin
    assert 2 ** ADDR_BITS = MEMORY_SIZE_KB * 1024
      report "MEMORY_SIZE_KB must be a power of two: 2, 4, 8, 16 or 32"
      severity failure;

    assert CLOCK_HZ * 3 / CPU_HZ >= 8
      report "CPU_SPEED_MHZ is too high for this clock: the core needs at least 8 clocks per machine cycle"
      severity failure;

    ----------------------------------------------------------------------------
    --  the computer
    ----------------------------------------------------------------------------
    computer : pipbug2651_core  generic map (CLOCK_HZ   => CLOCK_HZ,
                                             CPU_HZ     => CPU_HZ,
                                             BAUD       => CPU_BAUD,
                                             ADDR_BITS  => ADDR_BITS)
                                   port map (clk        => clk,
                                             reset_n    => reset_n,
                                             serial_in  => cpu_rx,
                                             serial_out => cpu_tx);

    serial_out <= cpu_tx;

    -- USB serial AND keyboard, resynchronised on the 27 MHz clock
    merge : process (clk)
    begin
        if rising_edge(clk) then
            rx_meta <= serial_in and term_to_cpu;
            rx_sync <= rx_meta;
        end if;
    end process merge;
    cpu_rx <= rx_sync;

    ----------------------------------------------------------------------------
    --  the screen
    ----------------------------------------------------------------------------
    video_out : dvi_output         port map (clock_27   => clk,
                                             reset_n    => reset_n,
                                             pixel_clk  => pixel_clk,
                                             locked     => pll_locked,
                                             red        => red,
                                             green      => green,
                                             blue       => blue,
                                             de         => de,
                                             hsync      => hsync,
                                             vsync      => vsync,
                                             tmds_clk_p => tmds_clk_p,
                                             tmds_clk_n => tmds_clk_n,
                                             tmds_d_p   => tmds_d_p,
                                             tmds_d_n   => tmds_d_n);

    -- reset of the pixel domain : the button and the PLL, released synchronously
    pixel_reset : process (pixel_clk)
    begin
        if rising_edge(pixel_clk) then
            reset_meta  <= reset_n and pll_locked;
            reset_pix_n <= reset_meta;
        end if;
    end process pixel_reset;

    tty : terminal_hdmi         generic map (CLOCK_HZ        => VIDEO_CLOCK_HZ,
                                             CPU_BAUD        => CPU_BAUD,
                                             KBD_BAUD        => KBD_BAUD,
                                             KBD_UPPERCASE   => KBD_UPPERCASE)
                                   port map (clock    => pixel_clk,
                                             reset_n  => reset_pix_n,
                                             from_cpu => cpu_tx,
                                             to_cpu   => term_to_cpu,
                                             kbd_rx   => kbd_rx,
                                             wide     => wide,
                                             red      => red,
                                             green    => green,
                                             blue     => blue,
                                             de       => de,
                                             hsync    => hsync,
                                             vsync    => vsync);

    ----------------------------------------------------------------------------
    --  80 / 40 columns : each press of the button toggles
    ----------------------------------------------------------------------------
    mode_button : process (pixel_clk)
    begin
        if rising_edge(pixel_clk) then
            btn_meta <= mode_btn_n;
            btn_sync <= btn_meta;
            if btn_sync = btn_stable then
                btn_count <= (others => '0');
            else
                btn_count <= btn_count + 1;
                if btn_count = x"FFFFF" then               -- the level has been stable for a while
                    btn_stable <= btn_sync;
                    if btn_sync = '0' then                 -- pressed
                        wide <= not wide;
                    end if;
                end if;
            end if;
        end if;
    end process mode_button;

end architecture rtl;
-- pipbug2651.vhd : Signetics 2650A + PIPBUG for the 2651, smallest possible system
--
--   0000-03FF  ROM  (PIPBUG for the 2651, 1 KB, block RAM)
--   0400-7FFB  RAM  (3 KB, block RAM; PIPBUG keeps its variables at 0400-0436)
--   7FFC-7FFF  Signetics 2651 PCI (pci2651.vhd) : RHR/THR, status, mode, command
--   anything else: reads FF, writes are ignored
--
-- The console is the 2651 : 8 bits, no parity, 1 stop bit, BAUD (default 9600).
--   serial_in  -> RxD of the 2651   (idle = 1)
--   serial_out <- TxD of the 2651   (idle = 1)
-- The pins SENSE and FLAG of the 2650 are not used any more (SENSE is tied to 1).
-- PIPBUG programs the 2651 itself (MR1 4E, MR2 3E, CR 27) at its first character, see
-- pipbug2651.asm.  The baud rate does not depend on the speed of the CPU any more :
-- it is the one of serial_clk, 16 x BAUD made here from the clock.
--
-- Timing: the core gets one "ce" pulse per machine cycle (3 periods of the 2650 clock).
--   With a 27 MHz clock, ce comes every CLOCK_HZ * 3 / CPU_HZ clocks.
--   The core needs at most one ce every 8 clocks.
--
-- Reset is active low (push button), plus a short reset after power up.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity pipbug2651_core is
  generic (
    CLOCK_HZ  : positive := 27000000;
    CPU_HZ    : positive := 27000000;          -- the clock of the 2650 (2 MHz is the 2650A maximum)
    BAUD      : positive := 9600;              -- the serial line, MR2 of the 2651 is not used
    ADDR_BITS : positive := 15                 -- limit of ram area
  );
  port (
    clk        : in  std_logic;
    reset_n    : in  std_logic;               -- push button, active low
    serial_in  : in  std_logic;
    serial_out : out std_logic
  );
end entity pipbug2651_core;

architecture rtl of pipbug2651_core is

    component cpu2650 is
      port (
        clk         : in  std_logic;
        reset_n     : in  std_logic;
        ce          : in  std_logic;                       -- one pulse per machine cycle

        mem_addr    : out std_logic_vector(14 downto 0);
        mem_din     : in  std_logic_vector(7 downto 0);
        mem_dout    : out std_logic_vector(7 downto 0);
        mem_rd      : out std_logic;
        mem_wr      : out std_logic;

        io_kind     : out std_logic_vector(1 downto 0);    -- 00 data, 01 control, 10 extended
        io_addr     : out std_logic_vector(7 downto 0);    -- REDE, WRTE
        io_dout     : out std_logic_vector(7 downto 0);
        io_din      : in  std_logic_vector(7 downto 0);
        io_rd       : out std_logic;
        io_wr       : out std_logic;

        sense       : in  std_logic;
        flag        : out std_logic;

        int_req     : in  std_logic;
        int_vector  : in  std_logic_vector(7 downto 0);
        int_ack     : out std_logic;

        halted      : out std_logic;                       -- the HALT instruction was executed

        dbg_start   : out std_logic;                       -- one pulse at the start of each instruction
        dbg_pc      : out std_logic_vector(14 downto 0);   -- ... with its address
        dbg_r0      : out std_logic_vector(7 downto 0);
        dbg_psu     : out std_logic_vector(7 downto 0);
        dbg_psl     : out std_logic_vector(7 downto 0)
      );
    end component;

    component pci2651 is
      port (
        clk         : in  std_logic;                      -- system clock (the CPU bus side)
        serial_clk  : in  std_logic;                      -- 16x baud clock
        reset_n     : in  std_logic;

        -- CPU interface
        cs_n        : in  std_logic;
        rd          : in  std_logic;                      -- read strobe  (mem_rd)
        wr          : in  std_logic;                      -- write strobe (mem_wr)
        addr        : in  std_logic_vector(1 downto 0);   -- A1:A0
        data_in     : in  std_logic_vector(7 downto 0);
        data_out    : out std_logic_vector(7 downto 0);

        -- interrupt style outputs, active low (open drain on the real chip)
        rxrdy_n     : out std_logic;
        txrdy_n     : out std_logic;
        txemt_n     : out std_logic;

        -- modem control
        dsr_n       : in  std_logic := '0';
        dcd_n       : in  std_logic := '0';
        dtr_n       : out std_logic;
        rts_n       : out std_logic;

        -- serial line
        rxd         : in  std_logic;
        txd         : out std_logic
      );
    end component;

    component pipbug2651_rom is
        port (
            clock:    in std_logic;
            address:  in std_logic_vector(9 downto 0); 
            cs_n:     in std_logic;
            data_out: out std_logic_vector(7 downto 0)
        );
    end component;

    component ram_block is
      generic (
        ADDR_BITS : positive := 16
      );
      port (
        clk  : in  std_logic;
        we   : in  std_logic;                                  -- write enable, active high
        addr : in  std_logic_vector(ADDR_BITS - 1 downto 0);
        din  : in  std_logic_vector(7 downto 0);
        dout : out std_logic_vector(7 downto 0)
      );
    end component;

    -- a machine cycle of the 2650 lasts 3 periods of its clock
    constant CE_DIVIDER : positive := (CLOCK_HZ * 3 + CPU_HZ / 2) / CPU_HZ;

    signal rom_data   : std_logic_vector(7 downto 0);
    signal ram_data   : std_logic_vector(7 downto 0);
    signal ram_we     : std_logic;

    signal power_on_count : unsigned(7 downto 0) := (others => '0');
    signal core_reset_n   : std_logic;

    signal ce_count   : natural range 0 to CE_DIVIDER - 1 := 0;
    signal ce         : std_logic := '0';

    signal mem_addr   : std_logic_vector(14 downto 0);
    signal mem_din    : std_logic_vector(7 downto 0);
    signal mem_dout   : std_logic_vector(7 downto 0);
    signal mem_wr     : std_logic;
    signal mem_rd     : std_logic;

    signal rom_select : std_logic;
    signal ram_select : std_logic;
    signal pci_select : std_logic;
    signal pci_cs_n   : std_logic;
    signal pci_data   : std_logic_vector(7 downto 0);

    -- serial_clk = 16 x BAUD : half a period is a count of clocks
    constant SERIAL_HALF : positive := (CLOCK_HZ + 16 * BAUD) / (32 * BAUD);
    signal serial_count  : natural range 0 to SERIAL_HALF - 1 := 0;
    signal serial_clk    : std_logic := '0';

begin

    -- reset: the push button, plus a short reset after power up
    power_on : process (clk)
    begin
      if rising_edge(clk) then
        if power_on_count /= x"FF" then
          power_on_count <= power_on_count + 1;
        end if;
      end if;
    end process power_on;

  core_reset_n <= '1' when (reset_n = '1' and power_on_count = x"FF") else '0';

    -- ce : one pulse per machine cycle
    ce_generator : process (clk)
    begin
      if rising_edge(clk) then
        if ce_count = CE_DIVIDER - 1 then
          ce_count <= 0;
          ce       <= '1';
        else
          ce_count <= ce_count + 1;
          ce       <= '0';
        end if;
      end if;
    end process ce_generator;

  -- first we attach the cpu 2650
  cpu : cpu2650         port map (clk        => clk,
                                  reset_n    => core_reset_n,
                                  ce         => ce,
                                  mem_addr   => mem_addr,
                                  mem_din    => mem_din,
                                  mem_dout   => mem_dout,
                                  mem_rd     => mem_rd,
                                  mem_wr     => mem_wr,
                                  io_kind    => open,
                                  io_addr    => open,
                                  io_dout    => open,
                                  io_din     => x"FF",
                                  io_rd      => open,
                                  io_wr      => open,
                                  sense      => '1',
                                  flag       => open,
                                  int_req    => '0',
                                  int_vector => x"00",
                                  int_ack    => open,
                                  halted     => open,
                                  dbg_start  => open,
                                  dbg_pc     => open,
                                  dbg_r0     => open,
                                  dbg_psu    => open,
                                  dbg_psl    => open);

    -- the pipbug rom modified to use the 2651
    rom: pipbug2651_rom port map (clock     => clk,
                                  address   => mem_addr(9 downto 0),
                                  cs_n      => '0',
                                  data_out  => rom_data);

    -- the 2650 ram
    ram: ram_block   generic map (ADDR_BITS => ADDR_BITS)
                        port map (clk       => clk,
                                  we        => ram_we,
                                  addr      => mem_addr(ADDR_BITS - 1 downto 0),
                                  din       => mem_dout,
                                  dout      => ram_data);

    -- the 2651 serial port
    pci : pci2651       port map (clk        => clk,
                                  serial_clk => serial_clk,
                                  reset_n    => core_reset_n,
                                  cs_n       => pci_cs_n,
                                  rd         => mem_rd,
                                  wr         => mem_wr,
                                  addr       => mem_addr(1 downto 0),
                                  data_in    => mem_dout,
                                  data_out   => pci_data,
                                  rxrdy_n    => open,
                                  txrdy_n    => open,
                                  txemt_n    => open,
                                  dtr_n      => open,
                                  rts_n      => open,
                                  rxd        => serial_in,
                                  txd        => serial_out);



    -- address decoding
    rom_select <= '1' when mem_addr(14 downto 10) = "00000" else '0';


    ram_select <= '1' when mem_addr(14 downto 10) /= "00000"
                       and to_integer(unsigned(mem_addr)) < 2 ** ADDR_BITS
                       and pci_select = '0'
                  else '0';

    -- 7FFC-7FFF : the 2651
    pci_select <= '1' when mem_addr(14 downto 2) = "1111111111111" else '0';
    pci_cs_n   <= not pci_select;

    -- the 16x clock of the serial line
    serial_clock : process (clk)
    begin
      if rising_edge(clk) then
        if serial_count = SERIAL_HALF - 1 then
          serial_count <= 0;
          serial_clk   <= not serial_clk;
        else
          serial_count <= serial_count + 1;
        end if;
      end if;
    end process serial_clock;

    -- RAM: synchronous read and write, becomes block RAM
    ram_we <= mem_wr and ram_select;

    --  end process ram_access;

    -- multiplexor to return the data to the cpu
    mem_din <= rom_data when rom_select = '1' else
               ram_data when ram_select = '1' else
               pci_data when pci_select = '1' else
               x"FF";

end architecture rtl;
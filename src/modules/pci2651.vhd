--------------------------------------------------------------------------------
-- pci2651 : Signetics 2651 PCI (Programmable Communications Interface), asynchronous
--   part only, built on the validated uart_send / uart_receive of mc6850_uart.
--   (the VHDL name cannot start with a digit, so the entity is pci2651)
--
-- Reference : Signetics 2651 PCI data sheet, pp. 174-181 :
--   register addressing  Table 4  (p. 178)
--   mode register 1      Table 5  (p. 179)
--   mode register 2      Table 6  (p. 179)
--   command register     Table 7  (p. 180)
--   status register      Table 8  (p. 181)
--
-- Registers (cs_n = 0), addr = A1:A0, read / write :
--   00  RHR receive holding register   / THR transmit holding register
--   01  SR  status register            / SYN1, SYN2, DLE (synchronous, ignored here)
--   10  MR1 then MR2                   / MR1 then MR2
--   11  CR  command register           / CR
--   The mode registers share one address : an internal pointer goes MR1 -> MR2 -> MR1 at
--   each access, and is set to MR1 by reset and by a read of the command register.
--
-- What is implemented
--   * asynchronous mode only, 16x clock (serial_clk = 16 x baud rate, as in mc6850_uart)
--   * MR1 : character length 7 or 8 bits, parity enable / odd / even, 1 or 2 stop bits
--   * CR  : TxEN (CR0), DTR (CR1), RxEN (CR2), RTS (CR5), reset error (CR4)
--   * SR  : TxRDY, RxRDY, TxEMT, PE, OE, DCD, DSR
--
-- What is NOT implemented (the 2651 has it, this module does not)
--   * synchronous mode, SYN1 / SYN2 / DLE, transparent mode
--   * baud rate generator : MR2 is stored and read back, but the baud rate is the one of
--     serial_clk.  MR1 bits 1:0 (clock multiplier) are stored and ignored too.
--   * 5 and 6 bit characters, 7 bits without parity, 8 bits with parity and 2 stop bits :
--     the validated uart_send / uart_receive have no such format (MC6850 has 8 formats),
--     they fall back to 8 bits, no parity, 1 stop bit
--   * 1.5 stop bit is sent as 2 stop bits
--   * automatic echo, local and remote loop back, break (CR3, CR6, CR7)
--   * framing error (SR5 is always 0) : uart_receive does not check the stop bit
--   * CTS gating of the transmitter, the DCD / DSR change detection of TxEMT/DSCHG
--   * the transmit holding register is not double buffered : TxRDY and TxEMT come back
--     together, when the character is completely sent (same behaviour as mc6850_uart)
--
-- CPU bus : made for the strobes of cpu2650 (mem_rd, mem_wr) :
--   a write is a one clock period strobe : detected on the rising edge of wr
--   a read is mem_rd high for about two periods and the core samples data_out at the end
--   of it, so data_out is combinatorial (the registers) and the side effects of a read
--   (RxRDY cleared, mode register pointer) happen on the falling edge of rd, after the
--   core has taken the value.
--
-- Reset : active low (reset_n).  The registers MR1, MR2 and CR are cleared by reset,
--   like the real chip : the program must write MR1, MR2 and CR (typically 4E, 3E, 27
--   for 8N1 at 9600 baud with the internal clock) before using the device.
--------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity pci2651 is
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
end entity pci2651;


architecture rtl of pci2651 is

  -- MR1 bit numbers : MR17 MR16 MR15 MR14 MR13 MR12 MR11 MR10 = bits 7 ... 0
  -- converts MR1 to the format code (CR4:CR3:CR2 of the MC6850) of uart_send / uart_receive
  --   8 bits no parity 2 stops 100   8 bits no parity 1 stop 101
  --   8 bits even 1 stop       110   8 bits odd 1 stop       111
  --   7 bits even 2 stops      000   7 bits odd 2 stops      001
  --   7 bits even 1 stop       010   7 bits odd 1 stop       011
  function mr1_to_format(mr1 : std_logic_vector(7 downto 0)) return std_logic_vector is
    variable parity_enabled : std_logic;
    variable even_parity    : std_logic;
    variable two_stops      : std_logic;
  begin
    parity_enabled := mr1(4);
    even_parity    := mr1(5);
    two_stops      := mr1(7);                         -- 10 = 1.5 stop, 11 = 2 stops

    if mr1(3 downto 2) = "11" then                    -- 8 bits
      if parity_enabled = '1' then
        return "11" & (not even_parity);
      else
        return "10" & (not two_stops);
      end if;
    elsif mr1(3 downto 2) = "10" and parity_enabled = '1' then   -- 7 bits with parity
      return "0" & (not two_stops) & (not even_parity);
    else                                              -- 5, 6 bits, 7 bits without parity
      return "101";                                   -- not available : 8N1
    end if;
  end function mr1_to_format;

  -- user registers
  signal mr1            : std_logic_vector(7 downto 0) := (others => '0');
  signal mr2            : std_logic_vector(7 downto 0) := (others => '0');
  signal cr             : std_logic_vector(7 downto 0) := (others => '0');
  signal mr_pointer     : std_logic := '0';           -- '0' MR1 is next, '1' MR2 is next
  signal mr_selected    : std_logic_vector(7 downto 0);

  signal format         : std_logic_vector(2 downto 0);

  -- bus strobes
  signal wr_previous    : std_logic := '0';
  signal rd_seen        : std_logic := '0';           -- a read was in progress at the last clock
  signal rd_address     : std_logic_vector(1 downto 0) := "00";

  -- transmitter (clk domain unless said)
  signal tx_req         : std_logic := '0';
  signal tx_req_sync    : std_logic_vector(1 downto 0) := "00";   -- serial_clk domain
  signal tx_ready       : std_logic;                              -- serial_clk domain
  signal tx_ready_sync  : std_logic_vector(1 downto 0) := "11";
  signal tx_ready_prev  : std_logic := '1';
  signal tx_ack         : std_logic;                              -- serial_clk domain
  signal tx_ack_sync    : std_logic_vector(1 downto 0) := "00";
  signal tx_ack_prev    : std_logic := '0';
  signal tx_data        : std_logic_vector(7 downto 0) := (others => '0');

  -- receiver
  signal rx_ready       : std_logic;
  signal rx_ack         : std_logic;                              -- serial_clk domain
  signal rx_ack_sync    : std_logic_vector(1 downto 0) := "00";
  signal rx_ack_prev    : std_logic := '0';
  signal rx_data        : std_logic_vector(7 downto 0);
  signal rx_parity_err  : std_logic;

  -- status register bits
  signal rhr            : std_logic_vector(7 downto 0) := (others => '0');
  signal rxrdy          : std_logic := '0';           -- SR1
  signal tdre           : std_logic := '1';           -- THR empty and nothing in the shifter
  signal parity_error   : std_logic := '0';           -- SR3
  signal overrun_error  : std_logic := '0';           -- SR4
  signal status         : std_logic_vector(7 downto 0);

begin

  format <= mr1_to_format(mr1);

  ------------------------------------------------------------------------------
  -- the two validated serial engines
  ------------------------------------------------------------------------------
  send : entity work.uart_send
    port map (
      clk     => serial_clk,
      reset_n => reset_n,
      tx      => txd,
      req     => tx_req_sync(1),
      ready   => tx_ready,
      ack     => tx_ack,
      format  => format,
      data_in => tx_data);

  receive : entity work.uart_receive
    port map (
      clk          => serial_clk,
      reset_n      => reset_n,
      rx           => rxd,
      format       => format,
      req          => '0',
      ready        => rx_ready,
      ack          => rx_ack,
      data_out     => rx_data,
      parity_error => rx_parity_err);

  -- tx_data and tx_req are written at the same clk edge : bring tx_req into the
  -- serial_clk domain through two flip-flops, so that uart_send only sees it after
  -- every bit of tx_data has settled
  tx_req_synchronizer : process (serial_clk)
  begin
    if rising_edge(serial_clk) then
      tx_req_sync <= tx_req_sync(0) & tx_req;
    end if;
  end process tx_req_synchronizer;

  ------------------------------------------------------------------------------
  -- status register (Table 8)
  --   SR7 DSR   SR6 DCD   SR5 FE (always 0)   SR4 OE   SR3 PE
  --   SR2 TxEMT SR1 RxRDY SR0 TxRDY
  ------------------------------------------------------------------------------
  status(7) <= not dsr_n;
  status(6) <= not dcd_n;
  status(5) <= '0';
  status(4) <= overrun_error;
  status(3) <= parity_error;
  status(2) <= tdre;
  status(1) <= rxrdy;
  status(0) <= tdre and cr(0);

  rxrdy_n <= not rxrdy;
  txrdy_n <= not (tdre and cr(0));
  txemt_n <= not tdre;
  dtr_n   <= not cr(1);
  rts_n   <= not cr(5);

  ------------------------------------------------------------------------------
  -- read multiplexer (Table 4)
  ------------------------------------------------------------------------------
  mr_selected <= mr1 when mr_pointer = '0' else mr2;

  with addr select
    data_out <= rhr         when "00",
                status      when "01",
                mr_selected when "10",
                cr          when others;

  ------------------------------------------------------------------------------
  -- the bus side
  ------------------------------------------------------------------------------
  bus_side : process (clk, reset_n)
  begin
    if reset_n = '0' then
      mr1           <= (others => '0');
      mr2           <= (others => '0');
      cr            <= (others => '0');
      mr_pointer    <= '0';
      wr_previous   <= '0';
      rd_seen       <= '0';
      tx_req        <= '0';
      tdre          <= '1';
      rxrdy         <= '0';
      parity_error  <= '0';
      overrun_error <= '0';
    elsif rising_edge(clk) then

      -- bring the serial_clk side handshakes into this clock domain
      tx_ack_sync   <= tx_ack_sync(0)   & tx_ack;
      tx_ack_prev   <= tx_ack_sync(1);
      rx_ack_sync   <= rx_ack_sync(0)   & rx_ack;
      rx_ack_prev   <= rx_ack_sync(1);
      tx_ready_sync <= tx_ready_sync(0) & tx_ready;
      tx_ready_prev <= tx_ready_sync(1);

      wr_previous <= wr and (not cs_n);
      rd_seen     <= rd and (not cs_n);
      if rd = '1' and cs_n = '0' then
        rd_address <= addr;
      end if;

      -- uart_send has taken the character : the request must be released at once
      if tx_ready_sync(1) = '0' and tx_ready_prev = '1' then
        tx_req <= '0';
      end if;

      -- rising edge of the ack of uart_send : the character is completely sent
      if tx_ack_sync(1) = '1' and tx_ack_prev = '0' then
        tdre <= '1';
      end if;

      -- the end of a read (falling edge of rd) : the core has the value now
      if rd_seen = '1' and (rd = '0' or cs_n = '1') then
        case rd_address is
          when "00" =>                                -- RHR
            rxrdy <= '0';

          when "10" =>                                -- MR1, then MR2
            mr_pointer <= not mr_pointer;

          when "11" =>                                -- CR : the pointers go back to MR1
            mr_pointer <= '0';

          when others =>
            null;
        end case;
      end if;

      -- receiver disabled : RxRDY, OE and PE are cleared (p. 181)
      if cr(2) = '0' then
        rxrdy         <= '0';
        parity_error  <= '0';
        overrun_error <= '0';
      end if;

      -- rising edge of the ack of uart_receive : a new character
      if rx_ack_sync(1) = '1' and rx_ack_prev = '0' and cr(2) = '1' then
        rhr <= rx_data;
        if rxrdy = '1' then
          overrun_error <= '1';
        end if;
        if rx_parity_err = '1' then
          parity_error <= '1';
        end if;
        rxrdy <= '1';
      end if;

      -- a write (rising edge of wr)
      if wr = '1' and cs_n = '0' and wr_previous = '0' then
        case addr is
          when "00" =>                                -- THR
            if cr(0) = '1' and tdre = '1' then
              tx_data <= data_in;
              tx_req  <= '1';
              tdre    <= '0';
            end if;

          when "01" =>                                -- SYN1, SYN2, DLE : ignored
            null;

          when "10" =>                                -- MR1, then MR2
            if mr_pointer = '0' then
              mr1 <= data_in;
            else
              mr2 <= data_in;
            end if;
            mr_pointer <= not mr_pointer;

          when others =>                              -- CR
            cr    <= data_in(7 downto 5) & '0' & data_in(3 downto 0);   -- CR4 resets itself
            if data_in(4) = '1' then                  -- reset error
              parity_error  <= '0';
              overrun_error <= '0';
            end if;
        end case;
      end if;

    end if;
  end process bus_side;

end architecture rtl;
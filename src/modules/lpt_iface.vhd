--------------------------------------------------------------------------------
--  lpt_iface.vhd : printer-like output port, 8 byte fifo, serial output
--
--  Same registers as altair_88_pio, same bus convention as mi2c_iface
--  (clock, reset, ce, cs_n, rs, rw).
--
--   rs  name    write                       read
--   0   STATUS  -                           bit0 the fifo can take a byte
--                                           bit1 always 1
--   1   DATA    push one byte               00
--
--  A small state machine empties the fifo into uart_send, with the same
--  req / ready handshake as altair_88_pio.  uart_send runs on serial_clk, so
--  its ready signal goes through two flip-flops.
--------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;

entity lpt_iface is
    port (
        clock      : in  std_logic;
        reset      : in  std_logic;                     -- active high
        serial_clk : in  std_logic;                     -- x16 baud clock
        format     : in  std_logic_vector(2 downto 0);  -- MC6850 CR4:CR3:CR2

        ce         : in  std_logic;                     -- bus cycle strobe
        cs_n       : in  std_logic;
        rs         : in  std_logic;                     -- 0 = status, 1 = data
        rw         : in  std_logic;                     -- '1' = read
        data_in    : in  std_logic_vector(7 downto 0);
        data_out   : out std_logic_vector(7 downto 0);

        tx         : out std_logic
    );
end entity lpt_iface;

architecture rtl of lpt_iface is

    component fifo_sync is
        generic (
            WIDTH     : integer := 8;
            ADDR_BITS : integer := 3
        );
        port (
            clk      : in  std_logic;
            reset_n  : in  std_logic;
            push     : in  std_logic;
            pop      : in  std_logic;
            data_in  : in  std_logic_vector(WIDTH - 1 downto 0);
            data_out : out std_logic_vector(WIDTH - 1 downto 0);
            empty    : out std_logic;
            full     : out std_logic
        );
    end component;

    component uart_send is
        port (
            clk     : in  std_logic;
            reset_n : in  std_logic;
            tx      : out std_logic;
            req     : in  std_logic;
            ready   : out std_logic;
            ack     : out std_logic;
            format  : in  std_logic_vector(2 downto 0);
            data_in : in  std_logic_vector(7 downto 0)
        );
    end component;

    signal reset_n   : std_logic;
    signal selected  : std_logic;
    signal push      : std_logic;
    signal pop       : std_logic := '0';
    signal head      : std_logic_vector(7 downto 0);
    signal empty     : std_logic;
    signal full      : std_logic;

    signal tx_req    : std_logic := '0';
    signal tx_ready  : std_logic;                  -- from uart_send (serial_clk domain)
    signal ready_s0  : std_logic := '1';
    signal ready_s1  : std_logic := '1';           -- tx_ready, in the clock domain
    signal tx_data   : std_logic_vector(7 downto 0) := (others => '0');

begin

    reset_n  <= not reset;
    selected <= '1' when cs_n = '0' and ce = '1' else '0';

    -- the CPU writes the data register : one push, in the bus-cycle clock
    push     <= selected and not rw and rs;

    fifo : fifo_sync
        generic map (WIDTH     => 8,
                     ADDR_BITS => 3)
        port map (clk      => clock,
                  reset_n  => reset_n,
                  push     => push,
                  pop      => pop,
                  data_in  => data_in,
                  data_out => head,
                  empty    => empty,
                  full     => full);

    sender : uart_send
        port map (clk     => serial_clk,
                  reset_n => reset_n,
                  tx      => tx,
                  req     => tx_req,
                  ready   => tx_ready,
                  ack     => open,
                  format  => format,
                  data_in => tx_data);

    process (clock)
    begin
        if rising_edge(clock) then
            ready_s0 <= tx_ready;
            ready_s1 <= ready_s0;
            pop      <= '0';                          -- one clock only

            if reset = '1' then
                ready_s0 <= '1';
                ready_s1 <= '1';
                tx_req   <= '0';
                tx_data  <= (others => '0');
            elsif tx_req = '0' then
                -- idle : give the oldest byte to uart_send as soon as it is free
                if empty = '0' and ready_s1 = '1' then
                    tx_data <= head;
                    tx_req  <= '1';                   -- hold until uart_send accepts it
                    pop     <= '1';                   -- the fifo drops it on the next clock
                end if;
            elsif ready_s1 = '0' then
                tx_req <= '0';                        -- uart_send has started, release
            end if;
        end if;
    end process;

    -- What the CPU reads
    process (rs, full)
    begin
        if rs = '0' then
            data_out <= "000000" & '1' & (not full);
        else
            data_out <= (others => '0');
        end if;
    end process;

end architecture rtl;

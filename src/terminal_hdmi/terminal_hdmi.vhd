--------------------------------------------------------------------------------
--  terminal_hdmi.vhd : stand-alone terminal with a DVI / HDMI screen
--
--  The same terminal as terminal_unit (composite video), with the screen of
--  text_terminal + video_hdmi_text (80 x 30 or 40 x 30, 640 x 480 @ 60 Hz).
--
--      from_cpu   serial line coming from the computer (idle high), shown on the screen
--      to_cpu     serial line going to the computer (idle high), the keyboard
--      kbd_rx     serial line of the keyboard (the XIAO), idle high
--      wide       '1' = 80 columns, '0' = 40 columns
--      red green blue de hsync vsync    to the dvi_tx
--
--  Screen   : from_cpu -> uart_receive -> text_terminal -> text_ram -> video_hdmi_text
--  Keyboard : kbd_rx -> uart_receive -> filter -> uart_send -> to_cpu
--             The filter : the bit 7 is cleared, LF (0AH) and NUL are dropped, and
--             if KBD_UPPERCASE the lower case becomes upper case (PIPBUG wants it).
--
--  Everything runs on pixel_clk (CLOCK_HZ = 25_200_000, from dvi_tx).  The two
--  x16 baud clocks are made by clock_divider, the signals cross between the
--  domains as in terminal_unit.  The two serial inputs are synchronised first.
--------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

entity terminal_hdmi is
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
end entity terminal_hdmi;

architecture rtl of terminal_hdmi is

    -- the two x16 clocks
    signal clk16_cpu    : std_logic;
    signal clk16_kbd     : std_logic;

    -- receiver of the computer (clk16_cpu domain)
    signal cpu_ack      : std_logic;
    signal cpu_data     : std_logic_vector(7 downto 0);

    -- receiver of the keyboard (clk16_kbd domain)
    signal kbd_ack       : std_logic;
    signal kbd_data      : std_logic_vector(7 downto 0);

    -- in the clock domain : ack synchronisers
    signal cpu_ack_sync : std_logic_vector(1 downto 0) := "00";
    signal cpu_ack_prev : std_logic := '0';
    signal kbd_ack_sync  : std_logic_vector(1 downto 0) := "00";
    signal kbd_ack_prev  : std_logic := '0';

    -- synchronised serial inputs
    signal from_cpu_sync : std_logic_vector(1 downto 0) := "11";
    signal kbd_rx_sync   : std_logic_vector(1 downto 0) := "11";

    -- the screen
    signal screen_wr     : std_logic := '0';
    signal screen_char   : std_logic_vector(6 downto 0) := (others => '0');

    -- keyboard character on its way to the computer
    signal kbd_char      : std_logic_vector(7 downto 0) := (others => '0');
    signal kbd_toggle    : std_logic := '0';

    -- the text screen
    constant ADDR_BITS   : positive := 12;
    signal ram_we        : std_logic;
    signal ram_waddr     : std_logic_vector(ADDR_BITS - 1 downto 0);
    signal ram_wdata     : std_logic_vector(6 downto 0);
    signal ram_raddr     : std_logic_vector(ADDR_BITS - 1 downto 0);
    signal ram_rdata     : std_logic_vector(6 downto 0);
    signal cursor_addr   : std_logic_vector(ADDR_BITS - 1 downto 0);
    signal start_base    : std_logic_vector(ADDR_BITS - 1 downto 0);

    -- the sender (clk16_cpu domain)
    signal toggle_sync   : std_logic_vector(1 downto 0) := "00";
    signal last_toggle   : std_logic := '0';
    signal send_req      : std_logic := '0';
    signal send_ready    : std_logic;
    signal send_data     : std_logic_vector(7 downto 0) := (others => '0');

begin

    ----------------------------------------------------------------------------
    --  baud clocks
    ----------------------------------------------------------------------------
    input_sync : process (clock)
    begin
        if rising_edge(clock) then
            from_cpu_sync <= from_cpu_sync(0) & from_cpu;
            kbd_rx_sync   <= kbd_rx_sync(0) & kbd_rx;
        end if;
    end process input_sync;

    -- the clock_divider of bonsai1 : clk_out = clk_in / divider = 16 x baud
    cpu_baud_clock : entity work.clock_divider
        generic map (divider => (CLOCK_HZ + 8 * CPU_BAUD) / (CPU_BAUD * 16))
        port map    (reset_n => reset_n, clk_in => clock, clk_out => clk16_cpu);

    kbd_baud_clock : entity work.clock_divider
        generic map (divider => (CLOCK_HZ + 8 * KBD_BAUD) / (KBD_BAUD * 16))
        port map    (reset_n => reset_n, clk_in => clock, clk_out => clk16_kbd);

    ----------------------------------------------------------------------------
    --  serial lines
    ----------------------------------------------------------------------------
    cpu_receiver : entity work.uart_receive
        port map (clk          => clk16_cpu,
                  reset_n      => reset_n,
                  rx           => from_cpu_sync(1),
                  format       => "101",              -- 8 bits, 1 stop, no parity
                  req          => '1',
                  ready        => open,
                  ack          => cpu_ack,
                  data_out     => cpu_data,
                  parity_error => open);

    kbd_receiver : entity work.uart_receive
        port map (clk          => clk16_kbd,
                  reset_n      => reset_n,
                  rx           => kbd_rx_sync(1),
                  format       => "101",
                  req          => '1',
                  ready        => open,
                  ack          => kbd_ack,
                  data_out     => kbd_data,
                  parity_error => open);

    cpu_sender : entity work.uart_send
        port map (clk     => clk16_cpu,
                  reset_n => reset_n,
                  tx      => to_cpu,
                  req     => send_req,
                  ready   => send_ready,
                  ack     => open,
                  format  => "100",                   -- 8 bits, 2 stops, no parity
                  data_in => send_data);

    ----------------------------------------------------------------------------
    --  clock domain : the bytes that arrive
    ----------------------------------------------------------------------------
    arrivals : process (clock)
        variable code : integer range 0 to 127;
    begin
        if rising_edge(clock) then
            if reset_n = '0' then
                cpu_ack_sync <= "00";
                cpu_ack_prev <= '0';
                kbd_ack_sync  <= "00";
                kbd_ack_prev  <= '0';
                screen_wr     <= '0';
                kbd_toggle    <= '0';
            else
                cpu_ack_sync <= cpu_ack_sync(0) & cpu_ack;
                cpu_ack_prev <= cpu_ack_sync(1);
                kbd_ack_sync  <= kbd_ack_sync(0) & kbd_ack;
                kbd_ack_prev  <= kbd_ack_sync(1);

                -- a character of the computer goes to the screen, one clock of wr
                screen_wr <= '0';
                if cpu_ack_sync(1) = '1' and cpu_ack_prev = '0' then
                    screen_char <= cpu_data(6 downto 0);
                    screen_wr   <= '1';
                end if;

                -- a key goes to the computer
                if kbd_ack_sync(1) = '1' and kbd_ack_prev = '0' then
                    code := to_integer(unsigned(kbd_data(6 downto 0)));     -- bit 7 dropped
                    if KBD_UPPERCASE and code >= 97 and code <= 122 then                       -- a to z
                        code := code - 32;                                   -- A to Z
                    end if;
                    if code /= 10 and code /= 0 then                         -- not LF, not NUL
                        kbd_char   <= std_logic_vector(to_unsigned(code, 8));
                        kbd_toggle <= not kbd_toggle;
                    end if;
                end if;
            end if;
        end if;
    end process arrivals;

    ----------------------------------------------------------------------------
    --  clk16_cpu domain : hand the keyboard character to the sender
    ----------------------------------------------------------------------------
    to_sender : process (clk16_cpu)
    begin
        if rising_edge(clk16_cpu) then
            if reset_n = '0' then
                toggle_sync <= "00";
                last_toggle <= '0';
                send_req    <= '0';
            else
                toggle_sync <= toggle_sync(0) & kbd_toggle;
                send_req    <= '0';                       -- a pulse of one clock

                if toggle_sync(1) /= last_toggle and send_ready = '1' and send_req = '0' then
                    send_data   <= kbd_char;
                    send_req    <= '1';
                    last_toggle <= toggle_sync(1);
                end if;
            end if;
        end if;
    end process to_sender;

    ----------------------------------------------------------------------------
    --  the screen
    ----------------------------------------------------------------------------
    terminal : entity work.text_terminal
        port map (clock       => clock,
                  reset_n     => reset_n,
                  wr          => screen_wr,
                  wdata       => screen_char,
                  wide        => wide,
                  clear_n     => '1',
                  busy        => open,
                  ram_we      => ram_we,
                  ram_addr    => ram_waddr,
                  ram_data    => ram_wdata,
                  cursor_addr => cursor_addr,
                  start_base  => start_base);

    characters : entity work.text_ram
        generic map (ADDR_BITS => ADDR_BITS)
        port map (clock => clock,
                  we    => ram_we,
                  waddr => ram_waddr,
                  wdata => ram_wdata,
                  raddr => ram_raddr,
                  rdata => ram_rdata);

    picture : entity work.video_hdmi_text
        generic map (ADDR_BITS => ADDR_BITS)
        port map (pixel_clk   => clock,
                  reset_n     => reset_n,
                  wide        => wide,
                  ram_addr    => ram_raddr,
                  ram_data    => ram_rdata,
                  start_base  => start_base,
                  cursor_addr => cursor_addr,
                  red         => red,
                  green       => green,
                  blue        => blue,
                  de          => de,
                  hsync       => hsync,
                  vsync       => vsync);

end architecture rtl;
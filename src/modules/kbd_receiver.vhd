library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity kbd_receiver is
    port (
        -- Note: serial_clk must be exactly 16x the desired baud rate
        --       e.g. MC14411 at 153600 Hz for 9600 baud
        clock      : in  std_logic;
        kbd_clk    : in  std_logic;   -- x16 baud clock
        reset_n    : in  std_logic;
        cs_n       : in  std_logic;
        rw         : in  std_logic;
        address    : in  std_logic;
        data_out   : out std_logic_vector(7 downto 0);
        key_ready  : out std_logic;   -- '1' when a key waits to be read
        rx         : in  std_logic
    );
end entity kbd_receiver;

architecture rtl of kbd_receiver is

--    "101" = 8 bits + 1 stop + no parity (MC6850 CR4:CR3:CR2 encoding)
--    constant FORMAT : std_logic_vector(2 downto 0) := "101";


    component uart_receive is
        port (
            clk          : in  std_logic;
            reset_n      : in  std_logic;
            rx           : in  std_logic;
            format       : in  std_logic_vector(2 downto 0);
            req          : in  std_logic;
            ready        : out std_logic;
            ack          : out std_logic;
            data_out     : out std_logic_vector(7 downto 0);
            parity_error : out std_logic
        );
    end component;

    -- RX signals (serial_clk domain)
    signal rx_req        : std_logic := '0';
    signal rx_ready      : std_logic;
    signal rx_ack        : std_logic;
    signal rx_ack_sync   : std_logic_vector(1 downto 0) := "00";
    signal rx_ack_prev   : std_logic;
    signal rx_data       : std_logic_vector(7 downto 0);
    signal rx_ready_sync : std_logic_vector(1 downto 0) := "00";
    signal rx_ready_prev : std_logic := '0';

    -- Keyboard buffer (clock domain)
    signal kbd_ready     : std_logic := '0';
    signal kbd_data      : std_logic_vector(7 downto 0) := (others => '0');
    


begin
    key_ready <= kbd_ready;

    -- rx_req tied low: pia_uart manages its own kbd_ready flag independently
    recv: uart_receive port map (clk         => kbd_clk,
                                reset_n      => reset_n,
                                rx           => rx,
                                format       => "101",
                                req          => '1',
                                ready        => rx_ready,
                                ack          => rx_ack,
                                data_out     => rx_data,
                                parity_error => open);
    
    -- CPU bus interface + TX req management
    process(clock)
    begin
        if rising_edge(clock) then
            if reset_n = '0' then
                kbd_ready     <= '0';
                kbd_data      <= (others => '0');

            else
                rx_ack_sync <= rx_ack_sync(0) & rx_ack;
                rx_ack_prev <= rx_ack_sync(1);

                -- rising edge of rx ack new byte received ready to capture
                if rx_ack_sync(1) = '1' and rx_ack_prev = '0' then
                    kbd_data  <= rx_data;
                    kbd_ready <= '1';
                end if;
                
                if cs_n = '0' then
                    if address = '0' then
                        if rw = '1' then
                            data_out <= kbd_ready & "0000000";
                        end if;
                    else
                        if rw = '1' then
                            data_out <= kbd_data;
                            kbd_ready <= '0';
                        end if;
                    end if;    
                end if;
            end if;
        end if;
    end process;

end architecture rtl;
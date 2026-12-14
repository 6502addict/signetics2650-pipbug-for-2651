--------------------------------------------------------------------------------
--  dvi_output.vhd : DVI (HDMI without audio) transmitter for the Tang Nano 9K
--
--  27 MHz in, 640 x 480 @ 60 Hz out :
--      rPLL     27 MHz x 14 / 3 = 126 MHz  (VCO 504 MHz, ODIV 4)  = bit clock
--      CLKDIV   126 MHz / 5             = 25.2 MHz               = pixel clock
--      3 x tmds_encoder, 4 x OSER10 (10 bits -> 1 bit, double data rate :
--      FCLK = 126 MHz, PCLK = 25.2 MHz), 4 x TLVDS_OBUF (the true LVDS pairs).
--  Channel 0 = blue (carries hsync and vsync), 1 = green, 2 = red, as in DVI.
--  The clock channel sends 0000011111 : one period per pixel.
--
--  The Gowin primitives are taken from the library gw1n of the Gowin tools.
--  pixel_clk is an output : the text screen and the terminal run on it.
--------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;

library gw1n;
    use gw1n.components.all;

entity dvi_output is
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
end entity dvi_output;

architecture rtl of dvi_output is

    signal bit_clk   : std_logic;
    signal pix_clk   : std_logic;
    signal pll_lock  : std_logic;
    signal reset     : std_logic;
    signal reset_pix_n : std_logic;

    type word_array is array (0 to 2) of std_logic_vector(9 downto 0);
    signal word      : word_array;
    signal clk_word  : std_logic_vector(9 downto 0) := "0000011111";
    signal serial    : std_logic_vector(3 downto 0);        -- 0..2 data, 3 clock
    signal blue_control : std_logic_vector(1 downto 0);

begin

    pll : rPLL             generic map (FCLKIN          => "27",
                                        DEVICE          => "GW1NR-9C",
                                        IDIV_SEL        => 2,                   -- 27 / 3
                                        FBDIV_SEL       => 13,                  -- x 14  -> 126 MHz
                                        ODIV_SEL        => 4,                   -- VCO = 504 MHz
                                        CLKFB_SEL       => "internal",
                                        CLKOUT_BYPASS   => "false",
                                        CLKOUTP_BYPASS  => "false",
                                        CLKOUTD_BYPASS  => "false",
                                        DYN_SDIV_SEL    => 2,
                                        CLKOUTD_SRC     => "CLKOUT",
                                        CLKOUTD3_SRC    => "CLKOUT")
                              port map (CLKIN           => clock_27,
                                        CLKFB           => '0',
                                        RESET           => '0',
                                        RESET_P         => '0',
                                        FBDSEL          => "000000",
                                        IDSEL           => "000000",
                                        ODSEL           => "000000",
                                        PSDA            => "0000",
                                        DUTYDA          => "0000",
                                        FDLY            => "0000",
                                        CLKOUT          => bit_clk,
                                        LOCK            => pll_lock,
                                        CLKOUTP         => open,
                                        CLKOUTD         => open,
                                        CLKOUTD3        => open);

    divider : CLKDIV       generic map (DIV_MODE        => "5", 
                                        GSREN           => "false")
                              port map (HCLKIN          => bit_clk, 
                                        RESETN          => pll_lock, 
                                        CALIB           => '0', 
                                        CLKOUT          => pix_clk);

    blue_control <= vsync & hsync;  

    pixel_clk <= pix_clk;
    locked    <= pll_lock;
    reset     <= not (reset_n and pll_lock);        -- active high, for OSER10
    reset_pix_n <= reset_n and pll_lock;

    enc_blue : entity work.tmds_encoder
        port map (clock => pix_clk, reset_n => reset_pix_n, data => blue,
                  c => blue_control, de => de, q => word(0));
    enc_green : entity work.tmds_encoder
        port map (clock => pix_clk, reset_n => reset_pix_n, data => green,
                  c => "00", de => de, q => word(1));
    enc_red : entity work.tmds_encoder
        port map (clock => pix_clk, reset_n => reset_pix_n, data => red,
                  c => "00", de => de, q => word(2));

    channels : for i in 0 to 3 generate
        signal d : std_logic_vector(9 downto 0);
    begin
        data_word : if i < 3 generate
            d <= word(i);
        end generate;

        clock_word : if i = 3 generate
            d <= clk_word;
        end generate;

        ser : OSER10       generic map (GSREN => "false", 
                                        LSREN => "true")
                              port map (Q     => serial(i),
                                        D0    => d(0), 
                                        D1    => d(1), 
                                        D2    => d(2), 
                                        D3    => d(3), 
                                        D4    => d(4),
                                        D5    => d(5), 
                                        D6    => d(6), 
                                        D7    => d(7), 
                                        D8    => d(8), 
                                        D9    => d(9),
                                        PCLK  => pix_clk,
                                        FCLK  => bit_clk,
                                        RESET => reset);

    end generate channels;

    buf_clk : ELVDS_OBUF port map (I => serial(3), O => tmds_clk_p,  OB => tmds_clk_n);
    buf_d0  : ELVDS_OBUF port map (I => serial(0), O => tmds_d_p(0), OB => tmds_d_n(0));
    buf_d1  : ELVDS_OBUF port map (I => serial(1), O => tmds_d_p(1), OB => tmds_d_n(1));
    buf_d2  : ELVDS_OBUF port map (I => serial(2), O => tmds_d_p(2), OB => tmds_d_n(2));

end architecture rtl;
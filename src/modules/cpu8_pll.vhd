--------------------------------------------------------------------------------
--  cpu8_pll.vhd : 27 MHz -> 36 MHz clock for CPU8, Gowin rPLL (GW1NZ-1)
--
--  Same parameters as the file made by the Gowin IP generator (Gowin_rPLL):
--      fout = fin * (FBDIV_SEL + 1) / (IDIV_SEL + 1) = 27 * 4 / 3 = 36 MHz
--      fvco = fout * ODIV_SEL                        = 576 MHz
--
--  The generated file does not bring the LOCK output out. This one does, so
--  that the top level can keep the CPU in reset until the clock is stable.
--
--  This file only works with Gowin tools. For simulation, use cpu8_pll_sim.vhd,
--  which has the same entity.
--------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;

entity cpu8_pll is
    port (
        clk_in  : in  std_logic;     -- 27 MHz board clock
        clk_out : out std_logic;     -- 36 MHz
        locked  : out std_logic      -- '1' when clk_out is stable
    );
end entity cpu8_pll;

architecture gowin of cpu8_pll is

    component rPLL
        generic (
            FCLKIN           : in string  := "100.0";
            DEVICE           : in string  := "GW1N-4";
            DYN_IDIV_SEL     : in string  := "false";
            IDIV_SEL         : in integer := 0;
            DYN_FBDIV_SEL    : in string  := "false";
            FBDIV_SEL        : in integer := 0;
            DYN_ODIV_SEL     : in string  := "false";
            ODIV_SEL         : in integer := 8;
            PSDA_SEL         : in string  := "0000";
            DYN_DA_EN        : in string  := "false";
            DUTYDA_SEL       : in string  := "1000";
            CLKOUT_FT_DIR    : in bit     := '1';
            CLKOUTP_FT_DIR   : in bit     := '1';
            CLKOUT_DLY_STEP  : in integer := 0;
            CLKOUTP_DLY_STEP : in integer := 0;
            CLKOUTD3_SRC     : in string  := "CLKOUT";
            CLKFB_SEL        : in string  := "internal";
            CLKOUT_BYPASS    : in string  := "false";
            CLKOUTP_BYPASS   : in string  := "false";
            CLKOUTD_BYPASS   : in string  := "false";
            CLKOUTD_SRC      : in string  := "CLKOUT";
            DYN_SDIV_SEL     : in integer := 2
        );
        port (
            CLKOUT   : out std_logic;
            LOCK     : out std_logic;
            CLKOUTP  : out std_logic;
            CLKOUTD  : out std_logic;
            CLKOUTD3 : out std_logic;
            RESET    : in  std_logic;
            RESET_P  : in  std_logic;
            CLKIN    : in  std_logic;
            CLKFB    : in  std_logic;
            FBDSEL   : in  std_logic_vector(5 downto 0);
            IDSEL    : in  std_logic_vector(5 downto 0);
            ODSEL    : in  std_logic_vector(5 downto 0);
            PSDA     : in  std_logic_vector(3 downto 0);
            DUTYDA   : in  std_logic_vector(3 downto 0);
            FDLY     : in  std_logic_vector(3 downto 0)
        );
    end component;

    -- Constant zero for the inputs that are not used
    signal gnd  : std_logic;
    signal gnd4 : std_logic_vector(3 downto 0);
    signal gnd6 : std_logic_vector(5 downto 0);

begin

    gnd  <= '0';
    gnd4 <= (others => '0');
    gnd6 <= (others => '0');

    pll : rPLL
        generic map (
            FCLKIN           => "27",
            DEVICE           => "GW1NZ-1",
            DYN_IDIV_SEL     => "false",
            IDIV_SEL         => 2,
            DYN_FBDIV_SEL    => "false",
            FBDIV_SEL        => 3,
            DYN_ODIV_SEL     => "false",
            ODIV_SEL         => 16,
            PSDA_SEL         => "0000",
            DYN_DA_EN        => "true",
            DUTYDA_SEL       => "1000",
            CLKOUT_FT_DIR    => '1',
            CLKOUTP_FT_DIR   => '1',
            CLKOUT_DLY_STEP  => 0,
            CLKOUTP_DLY_STEP => 0,
            CLKFB_SEL        => "internal",
            CLKOUT_BYPASS    => "false",
            CLKOUTP_BYPASS   => "false",
            CLKOUTD_BYPASS   => "false",
            DYN_SDIV_SEL     => 2,
            CLKOUTD_SRC      => "CLKOUT",
            CLKOUTD3_SRC     => "CLKOUT"
        )
        port map (
            CLKOUT   => clk_out,
            LOCK     => locked,
            CLKOUTP  => open,
            CLKOUTD  => open,
            CLKOUTD3 => open,
            RESET    => gnd,
            RESET_P  => gnd,
            CLKIN    => clk_in,
            CLKFB    => gnd,
            FBDSEL   => gnd6,
            IDSEL    => gnd6,
            ODSEL    => gnd6,
            PSDA     => gnd4,
            DUTYDA   => gnd4,
            FDLY     => gnd4
        );

end architecture gowin;
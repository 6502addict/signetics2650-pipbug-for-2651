--------------------------------------------------------------------------------
--  text_ram.vhd : character RAM of the HDMI screen
--
--  DEPTH cells of 7 bits (80 x 30 = 2400 are used).  One clock, one write port
--  (the terminal) and one read port (the video).  The read is synchronous : the
--  data is there one clock after the address.  It becomes block RAM.
--------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

entity text_ram is
    generic (
        ADDR_BITS : positive := 12
    );
    port (
        clock : in  std_logic;
        we    : in  std_logic;
        waddr : in  std_logic_vector(ADDR_BITS - 1 downto 0);
        wdata : in  std_logic_vector(6 downto 0);
        raddr : in  std_logic_vector(ADDR_BITS - 1 downto 0);
        rdata : out std_logic_vector(6 downto 0)
    );
end entity text_ram;

architecture rtl of text_ram is

    type ram_type is array (0 to 2 ** ADDR_BITS - 1) of std_logic_vector(6 downto 0);
    signal ram : ram_type := (others => (others => '0'));

begin

    process (clock)
    begin
        if rising_edge(clock) then
            if we = '1' then
                ram(to_integer(unsigned(waddr))) <= wdata;
            end if;
            rdata <= ram(to_integer(unsigned(raddr)));
        end if;
    end process;

end architecture rtl;
-- ram_block.vhd
--
-- Synchronous single-port RAM, 8 bits wide, 2**ADDR_BITS bytes.
-- One clock: the write and the read both happen on the rising edge, at the
-- same address.  A read during a write returns the old byte.
-- The synthesis tool maps it to block RAM.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity ram_block is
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
end entity ram_block;

architecture rtl of ram_block is

  type ram_array is array (0 to 2 ** ADDR_BITS - 1) of std_logic_vector(7 downto 0);
  signal ram : ram_array;

begin

  ram_access : process (clk)
    variable index : integer range 0 to 2 ** ADDR_BITS - 1;
  begin
    if rising_edge(clk) then
      index := to_integer(unsigned(addr));
      if we = '1' then
        ram(index) <= din;
      end if;
      dout <= ram(index);
    end if;
  end process ram_access;

end architecture rtl;

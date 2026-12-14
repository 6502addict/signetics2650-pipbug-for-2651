--------------------------------------------------------------------------------
--  cpu8_dat.vhd : dynamic address translation for CPU8
--
--  The CPU address is 12 bits: the upper 4 bits (A11..A8) select one of 16
--  logical pages of 256 bytes, the lower 8 bits (A7..A0) are the offset in
--  the page. A table of 16 entries gives the physical page (5 bits) for each
--  logical page, so the physical address is 13 bits (32 pages = 8 KB).
--
--  The table is not visible on the bus. It is reached through two registers,
--  in the same way as the 6845 CRTC:
--
--      rs = 0  (base + 0)  index register, 0..F: which table entry
--      rs = 1  (base + 1)  data register, 0..1F: physical page of that entry
--
--  Both registers can be read back. At reset the table is the identity map
--  (logical page n -> physical page n), so a 4 KB program runs unchanged.
--
--  Bus timing, as for the other peripherals of cpu8_top: a register is
--  written on the clock edge where ce = '1', cs_n = '0' and rw = '0'.
--------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

entity cpu8_dat is
    port (
        clock         : in  std_logic;
        reset         : in  std_logic;                       -- active high

        -- Register interface (two ports)
        ce            : in  std_logic;                       -- bus cycle enable
        cs_n          : in  std_logic;                       -- chip select, active low
        rs            : in  std_logic;                       -- 0 = index, 1 = data
        rw            : in  std_logic;                       -- 1 = read, 0 = write
        data_in       : in  std_logic_vector(7 downto 0);
        data_out      : out std_logic_vector(7 downto 0);

        -- Address translation
        logical_addr  : in  std_logic_vector(11 downto 0);   -- from the CPU
        physical_addr : out std_logic_vector(12 downto 0)    -- to the RAM
    );
end entity cpu8_dat;

architecture rtl of cpu8_dat is

    type page_table_t is array (0 to 15) of unsigned(4 downto 0);

    -- Logical page n -> physical page n
    function identity_map return page_table_t is
        variable table : page_table_t;
    begin
        for i in 0 to 15 loop
            table(i) := to_unsigned(i, 5);
        end loop;
        return table;
    end function;

    signal page_table    : page_table_t := identity_map;
    signal index         : unsigned(3 downto 0) := (others => '0');

    signal logical_page  : unsigned(3 downto 0);
    signal physical_page : unsigned(4 downto 0);
    signal offset        : std_logic_vector(7 downto 0);

begin

    ----------------------------------------------------------------------------
    --  Address translation (no clock: the CPU sees the result immediately)
    ----------------------------------------------------------------------------
    logical_page  <= unsigned(logical_addr(11 downto 8));
    offset        <= logical_addr(7 downto 0);
    physical_page <= page_table(to_integer(logical_page));
    physical_addr <= std_logic_vector(physical_page) & offset;

    ----------------------------------------------------------------------------
    --  Registers: write
    ----------------------------------------------------------------------------
    process (clock)
    begin
        if rising_edge(clock) then
            if reset = '1' then
                page_table <= identity_map;
                index      <= (others => '0');
            elsif ce = '1' and cs_n = '0' and rw = '0' then
                if rs = '0' then
                    index <= unsigned(data_in(3 downto 0));
                else
                    page_table(to_integer(index)) <= unsigned(data_in(4 downto 0));
                end if;
            end if;
        end if;
    end process;

    ----------------------------------------------------------------------------
    --  Registers: read
    ----------------------------------------------------------------------------
    data_out <= "0000" & std_logic_vector(index) when rs = '0' else
                "000"  & std_logic_vector(page_table(to_integer(index)));

end architecture rtl;
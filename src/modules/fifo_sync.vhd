library ieee;
    use ieee.std_logic_1164.all;

-- ----------------------------------------------------------------------------
-- fifo_sync : small first-in first-out buffer, one clock.
--
--   push    : store data_in at the tail (ignored when the fifo is full)
--   pop     : drop the oldest entry     (ignored when the fifo is empty)
--   data_out: the oldest entry, always visible (valid when empty = '0')
--   empty   : '1' when there is nothing to read
--   full    : '1' when there is no room left
--
-- push and pop last one clock cycle each.  Both may happen in the same cycle.
-- Depth is 2 ** ADDR_BITS : 8 entries with the default generic.
-- ----------------------------------------------------------------------------

entity fifo_sync is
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
end fifo_sync;

architecture rtl of fifo_sync is

    constant DEPTH : integer := 2 ** ADDR_BITS;

    type memory_t is array (0 to DEPTH - 1) of std_logic_vector(WIDTH - 1 downto 0);

    signal memory   : memory_t := (others => (others => '0'));
    signal wr_index : integer range 0 to DEPTH - 1 := 0;   -- where the next push goes
    signal rd_index : integer range 0 to DEPTH - 1 := 0;   -- oldest entry
    signal count    : integer range 0 to DEPTH     := 0;   -- entries stored

begin

    data_out <= memory(rd_index);
    empty    <= '1' when count = 0     else '0';
    full     <= '1' when count = DEPTH else '0';

    process(clk, reset_n)
        variable do_push : boolean;
        variable do_pop  : boolean;
    begin
        if reset_n = '0' then
            wr_index <= 0;
            rd_index <= 0;
            count    <= 0;
        elsif rising_edge(clk) then
            do_push := (push = '1') and (count < DEPTH);
            do_pop  := (pop  = '1') and (count > 0);

            if do_push then
                memory(wr_index) <= data_in;
                if wr_index = DEPTH - 1 then
                    wr_index <= 0;
                else
                    wr_index <= wr_index + 1;
                end if;
            end if;

            if do_pop then
                if rd_index = DEPTH - 1 then
                    rd_index <= 0;
                else
                    rd_index <= rd_index + 1;
                end if;
            end if;

            if do_push and not do_pop then
                count <= count + 1;
            elsif do_pop and not do_push then
                count <= count - 1;
            end if;
        end if;
    end process;

end rtl;

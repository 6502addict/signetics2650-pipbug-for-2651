--------------------------------------------------------------------------------
--  tmds_encoder.vhd : DVI / HDMI TMDS encoder, one channel (8 bits -> 10 bits)
--
--  Algorithm of the DVI 1.0 specification, section 3.2.2 (figure 3-5):
--    1. the 8 bits are XOR-ed or XNOR-ed bit after bit (q_m, 9 bits), so that
--       there are few transitions ;
--    2. the 10 bit word is inverted or not, so that the number of ones and zeros
--       sent stays balanced (the running disparity "cnt").
--  When de = '0' (blanking) the two bits c(1:0) are sent as one of four control
--  codes, and the disparity restarts from zero.  On the blue channel c carries
--  vsync and hsync.
--  The output q is registered : one clock of latency.
--------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

entity tmds_encoder is
    port (
        clock   : in  std_logic;                      -- pixel clock
        reset_n : in  std_logic;
        data    : in  std_logic_vector(7 downto 0);   -- colour
        c       : in  std_logic_vector(1 downto 0);   -- control bits, used when de = '0'
        de      : in  std_logic;                      -- data enable (active video)
        q       : out std_logic_vector(9 downto 0)
    );
end entity tmds_encoder;

architecture rtl of tmds_encoder is

    signal disparity : integer range -32 to 31 := 0;

    function count_ones (v : std_logic_vector) return integer is
        variable n : integer := 0;
    begin
        for i in v'range loop
            if v(i) = '1' then
                n := n + 1;
            end if;
        end loop;
        return n;
    end function count_ones;

begin

    process (clock)
        variable d      : std_logic_vector(7 downto 0);
        variable qm     : std_logic_vector(8 downto 0);
        variable ones_d : integer range 0 to 8;
        variable ones_q : integer range 0 to 8;
        variable zeros_q: integer range 0 to 8;
        variable word   : std_logic_vector(9 downto 0);
        variable next_disparity : integer range -64 to 63;
    begin
        if rising_edge(clock) then
            if reset_n = '0' then
                disparity <= 0;
                q         <= "1101010100";
            elsif de = '0' then
                disparity <= 0;
                case c is
                    when "00"   => q <= "1101010100";
                    when "01"   => q <= "0010101011";
                    when "10"   => q <= "0101010100";
                    when others => q <= "1010101011";
                end case;
            else
                d      := data;
                ones_d := count_ones(d);

                -- step 1 : XOR or XNOR chain
                qm(0) := d(0);
                if ones_d > 4 or (ones_d = 4 and d(0) = '0') then
                    for i in 1 to 7 loop
                        qm(i) := qm(i - 1) xnor d(i);
                    end loop;
                    qm(8) := '0';
                else
                    for i in 1 to 7 loop
                        qm(i) := qm(i - 1) xor d(i);
                    end loop;
                    qm(8) := '1';
                end if;

                ones_q  := count_ones(qm(7 downto 0));
                zeros_q := 8 - ones_q;

                -- step 2 : balance
                if disparity = 0 or ones_q = zeros_q then
                    if qm(8) = '0' then
                        word           := "10" & not qm(7 downto 0);
                        next_disparity := disparity + zeros_q - ones_q;
                    else
                        word           := "01" & qm(7 downto 0);
                        next_disparity := disparity + ones_q - zeros_q;
                    end if;
                elsif (disparity > 0 and ones_q > zeros_q) or (disparity < 0 and zeros_q > ones_q) then
                    word := '1' & qm(8) & not qm(7 downto 0);
                    if qm(8) = '1' then
                        next_disparity := disparity + 2 + zeros_q - ones_q;
                    else
                        next_disparity := disparity + zeros_q - ones_q;
                    end if;
                else
                    word := '0' & qm(8) & qm(7 downto 0);
                    if qm(8) = '0' then
                        next_disparity := disparity - 2 + ones_q - zeros_q;
                    else
                        next_disparity := disparity + ones_q - zeros_q;
                    end if;
                end if;

                q         <= word;
                disparity <= next_disparity;
            end if;
        end if;
    end process;

end architecture rtl;
-- ins8060.vhd : INS8060 (SC/MP II) processor core
--
-- Behaviour follows scmp_sim.c instruction for instruction, including the
-- number of microcycles each instruction takes, so that
--   * NIBL's bit banged 110 baud console works at the real speed, and
--   * the trace of this core can be compared line by line with "scmp_sim -t".
--
-- How the timing works: the core executes an instruction quickly (a few
-- clocks per bus access), then waits until the documented number of
-- microcycles has elapsed.  One microcycle = CLOCKS_PER_UCYCLE clocks.
-- Example: 27 MHz clock and CLOCKS_PER_UCYCLE = 54 gives 500 kHz
-- microcycles, which is a 1 MHz crystal (what NIBL and ELBUG expect).
-- CLOCKS_PER_UCYCLE must be at least 4.
--
-- Memory interface: a simple synchronous bus, not the multiplexed
-- NADS/NRDS/NWDS bus of the real chip.
--   read : the core puts bus_addr and bus_rd = '1', and samples bus_din
--          two clocks later.  A block RAM with registered output is fine.
--   write: bus_addr, bus_dout and bus_wr = '1' are stable for two clocks.
--
-- Pins:  sense_a (interrupt input when IE is set), sense_b, sin,
--        flags(2 downto 0) = F2 F1 F0, sout.
-- All registers are cleared by reset_n = '0' (active low), so the first
-- fetch is at address 0001.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity ins8060 is
  generic (
    CLOCKS_PER_UCYCLE : positive := 54
  );
  port (
    clk       : in  std_logic;
    reset_n   : in  std_logic;

    -- memory bus
    bus_addr  : out std_logic_vector(15 downto 0);
    bus_din   : in  std_logic_vector(7 downto 0);
    bus_dout  : out std_logic_vector(7 downto 0);
    bus_rd    : out std_logic;
    bus_wr    : out std_logic;

    -- pins
    sense_a   : in  std_logic;
    sense_b   : in  std_logic;
    sin       : in  std_logic;
    flags     : out std_logic_vector(2 downto 0);
    sout      : out std_logic;
    halted    : out std_logic;

    -- debug (leave open in the final design)
    dbg_start  : out std_logic;                      -- one clock before each instruction
    dbg_pc     : out std_logic_vector(15 downto 0);  -- address of that instruction
    dbg_ac     : out std_logic_vector(7 downto 0);
    dbg_e      : out std_logic_vector(7 downto 0);
    dbg_sr     : out std_logic_vector(7 downto 0);
    dbg_p1     : out std_logic_vector(15 downto 0);
    dbg_p2     : out std_logic_vector(15 downto 0);
    dbg_p3     : out std_logic_vector(15 downto 0);
    dbg_cycles : out std_logic_vector(31 downto 0)   -- microcycles so far
  );
end entity ins8060;

architecture rtl of ins8060 is

  type state_type is (
    S_START,        -- interrupt check, start the opcode fetch
    S_READ_ADDR,    -- bus read: drive the address
    S_READ_WAIT,    -- bus read: memory is working
    S_READ_LATCH,   -- bus read: sample the data
    S_WRITE_ADDR,   -- bus write: drive address and data
    S_WRITE_END,    -- bus write: release the write strobe
    S_OPCODE,       -- the opcode has arrived
    S_DISP,         -- the displacement byte has arrived
    S_RMW,          -- ILD / DLD: the operand has arrived
    S_ALU,          -- memory reference: the operand has arrived
    S_FINISH,       -- wait for the instruction time to elapse
    S_HALTED
  );

  type pointer_array is array (0 to 3) of unsigned(15 downto 0);

  type alu_result is record
    value    : unsigned(7 downto 0);
    carry    : std_logic;
    overflow : std_logic;
  end record;

  -- SR bit numbers
  constant SR_CY : integer := 7;
  constant SR_OV : integer := 6;
  constant SR_IE : integer := 3;

  -- Add a signed displacement to an address.  Only the low 12 bits take
  -- part in the addition, the 4 bit page number never changes.
  function add12 (address : unsigned(15 downto 0); offset : signed(7 downto 0))
    return unsigned is
    variable low : unsigned(11 downto 0);
  begin
    low := address(11 downto 0) + unsigned(resize(offset, 12));
    return address(15 downto 12) & low;
  end function;

  function binary_add (a : unsigned(7 downto 0); b : unsigned(7 downto 0);
                       carry_in : std_logic) return alu_result is
    variable sum      : unsigned(8 downto 0);
    variable carry_v  : unsigned(8 downto 0);
    variable result   : alu_result;
  begin
    carry_v := (others => '0');
    carry_v(0) := carry_in;
    sum := ('0' & a) + ('0' & b) + carry_v;
    result.value    := sum(7 downto 0);
    result.carry    := sum(8);
    result.overflow := (a(7) xor sum(7)) and (b(7) xor sum(7));
    return result;
  end function;

  -- Two digit BCD add with carry; the carry is the decimal carry,
  -- the overflow flag is not touched (result.overflow is unused).
  function decimal_add (a : unsigned(7 downto 0); b : unsigned(7 downto 0);
                        carry_in : std_logic) return alu_result is
    variable low        : integer;
    variable high       : integer;
    variable half_carry : integer;
    variable result     : alu_result;
  begin
    low := to_integer(a(3 downto 0)) + to_integer(b(3 downto 0));
    if carry_in = '1' then
      low := low + 1;
    end if;
    half_carry := 0;
    if low > 9 then
      low := low - 10;
      half_carry := 1;
    end if;
    high := to_integer(a(7 downto 4)) + to_integer(b(7 downto 4)) + half_carry;
    result.carry := '0';
    if high > 9 then
      high := high - 10;
      result.carry := '1';
    end if;
    result.value    := to_unsigned(high, 4) & to_unsigned(low, 4);
    result.overflow := '0';
    return result;
  end function;

  -- Instruction times in microcycles, group = opcode(7 downto 3)
  function memory_cycles (op_group : unsigned(4 downto 0)) return integer is
  begin
    case op_group is
      when "11101" => return 23;   -- DAD
      when "11110" => return 19;   -- ADD
      when "11111" => return 20;   -- CAD
      when others  => return 18;   -- LD ST AND OR XOR
    end case;
  end function;

  function immediate_cycles (op_group : unsigned(4 downto 0)) return integer is
  begin
    case op_group is
      when "11000" | "11010" | "11011" | "11100" => return 10;  -- LDI ANI ORI XRI
      when "11101" => return 15;                                  -- DAI
      when "11110" => return 11;                                  -- ADI
      when others  => return 12;                                  -- CAI (and ST immediate)
    end case;
  end function;

  -- registers seen from outside the process
  signal state_out  : state_type := S_START;
  signal ac_out     : unsigned(7 downto 0) := (others => '0');
  signal e_out      : unsigned(7 downto 0) := (others => '0');
  signal sr_out     : unsigned(7 downto 0) := (others => '0');
  signal p_out      : pointer_array := (others => (others => '0'));
  signal cycles_out : unsigned(31 downto 0) := (others => '0');

begin

  cpu : process (clk)
    -- processor registers
    variable ac : unsigned(7 downto 0);
    variable e  : unsigned(7 downto 0);
    variable sr : unsigned(7 downto 0);     -- bits 5 and 4 are never stored
    variable p  : pointer_array;

    -- sequencer
    variable state        : state_type;
    variable return_state : state_type;
    variable op           : unsigned(7 downto 0);
    variable disp         : unsigned(7 downto 0);
    variable data         : unsigned(7 downto 0);
    variable ea           : unsigned(15 downto 0);
    variable access_addr  : unsigned(15 downto 0);
    variable access_data  : unsigned(7 downto 0);

    -- instruction timing
    variable divider      : integer range 0 to CLOCKS_PER_UCYCLE - 1;
    variable elapsed      : unsigned(19 downto 0);
    variable needed       : unsigned(19 downto 0);
    variable cycles_total : unsigned(31 downto 0);

    -- pins
    variable addr_v   : unsigned(15 downto 0);
    variable dout_v   : unsigned(7 downto 0);
    variable rd_v     : std_logic;
    variable wr_v     : std_logic;
    variable sout_v   : std_logic;
    variable halted_v : std_logic;

    -- scratch
    variable ptr        : integer range 0 to 3;
    variable step       : signed(7 downto 0);
    variable new_pc     : unsigned(15 downto 0);
    variable swap16     : unsigned(15 downto 0);
    variable swap8      : unsigned(7 downto 0);
    variable op_group      : unsigned(4 downto 0);
    variable auto_index : boolean;
    variable take       : boolean;
    variable alu        : alu_result;
    variable result8    : unsigned(7 downto 0);

    procedure start_read (address : in unsigned(15 downto 0);
                          next_state : in state_type) is
    begin
      access_addr  := address;
      return_state := next_state;
      state        := S_READ_ADDR;
    end procedure;

    procedure start_write (address : in unsigned(15 downto 0);
                           value : in unsigned(7 downto 0);
                           next_state : in state_type) is
    begin
      access_addr  := address;
      access_data  := value;
      return_state := next_state;
      state        := S_WRITE_ADDR;
    end procedure;

    procedure finish (cycles : in integer) is
    begin
      needed := to_unsigned(cycles, 20);
      state  := S_FINISH;
    end procedure;

    -- AC = AC <operation> value, for the memory reference group
    procedure alu_operation (group_bits : in unsigned(4 downto 0);
                             value : in unsigned(7 downto 0)) is
    begin
      case group_bits is
        when "11000" =>                                   -- LD
          ac := value;
        when "11010" =>                                   -- AND
          ac := ac and value;
        when "11011" =>                                   -- OR
          ac := ac or value;
        when "11100" =>                                   -- XOR
          ac := ac xor value;
        when "11101" =>                                   -- DAD
          alu := decimal_add(ac, value, sr(SR_CY));
          ac := alu.value;
          sr(SR_CY) := alu.carry;
        when "11110" =>                                   -- ADD
          alu := binary_add(ac, value, sr(SR_CY));
          ac := alu.value;
          sr(SR_CY) := alu.carry;
          sr(SR_OV) := alu.overflow;
        when "11111" =>                                   -- CAD
          alu := binary_add(ac, not value, sr(SR_CY));
          ac := alu.value;
          sr(SR_CY) := alu.carry;
          sr(SR_OV) := alu.overflow;
        when others =>                                    -- ST: nothing to do
          null;
      end case;
    end procedure;

  begin
    if rising_edge(clk) then
      if reset_n = '0' then
        ac := (others => '0');
        e  := (others => '0');
        sr := (others => '0');
        p  := (others => (others => '0'));
        state        := S_START;
        return_state := S_START;
        op   := (others => '0');
        disp := (others => '0');
        data := (others => '0');
        ea   := (others => '0');
        access_addr := (others => '0');
        access_data := (others => '0');
        divider      := 0;
        elapsed      := (others => '0');
        needed       := (others => '0');
        cycles_total := (others => '0');
        addr_v   := (others => '0');
        dout_v   := (others => '0');
        rd_v     := '0';
        wr_v     := '0';
        sout_v   := '0';
        halted_v := '0';
      else

        -- microcycle counter (cleared when an instruction starts)
        if divider = CLOCKS_PER_UCYCLE - 1 then
          divider := 0;
          elapsed := elapsed + 1;
        else
          divider := divider + 1;
        end if;

        case state is

          ----------------------------------------------------------------
          -- bus cycles
          ----------------------------------------------------------------
          when S_READ_ADDR =>
            addr_v := access_addr;
            rd_v   := '1';
            state  := S_READ_WAIT;

          when S_READ_WAIT =>
            state := S_READ_LATCH;

          when S_READ_LATCH =>
            data  := unsigned(bus_din);
            rd_v  := '0';
            state := return_state;

          when S_WRITE_ADDR =>
            addr_v := access_addr;
            dout_v := access_data;
            wr_v   := '1';
            state  := S_WRITE_END;

          when S_WRITE_END =>
            wr_v  := '0';
            state := return_state;

          ----------------------------------------------------------------
          -- start of an instruction: the PC is incremented BEFORE the fetch
          ----------------------------------------------------------------
          when S_START =>
            divider := 0;
            elapsed := (others => '0');

            -- sense A is the interrupt input when IE is set:
            -- P0 and P3 are exchanged and IE is cleared
            if sr(SR_IE) = '1' and sense_a = '1' then
              sr(SR_IE) := '0';
              swap16 := p(0);
              p(0)   := p(3);
              p(3)   := swap16;
            end if;

            new_pc := add12(p(0), to_signed(1, 8));
            p(0)   := new_pc;
            start_read(new_pc, S_OPCODE);

          ----------------------------------------------------------------
          -- the opcode is in 'data'
          ----------------------------------------------------------------
          when S_OPCODE =>
            op  := data;
            ptr := to_integer(data(1 downto 0));

            if data(7) = '1' then
              -- two byte instruction: fetch the displacement
              new_pc := add12(p(0), to_signed(1, 8));
              p(0)   := new_pc;
              start_read(new_pc, S_DISP);

            else
              -- one byte instruction
              finish(5);                               -- the base time
              case to_integer(data) is
                when 16#00# =>                         -- HALT
                  halted_v := '1';
                  needed   := to_unsigned(8, 20);
                  state    := S_HALTED;
                when 16#01# =>                         -- XAE
                  swap8 := ac;  ac := e;  e := swap8;
                  finish(7);
                when 16#02# =>                         -- CCL
                  sr(SR_CY) := '0';
                when 16#03# =>                         -- SCL
                  sr(SR_CY) := '1';
                when 16#04# =>                         -- DINT
                  sr(SR_IE) := '0';
                  finish(6);
                when 16#05# =>                         -- IEN
                  sr(SR_IE) := '1';
                  finish(6);
                when 16#06# =>                         -- CSA
                  ac := sr(7 downto 6) & sense_b & sense_a & sr(3 downto 0);
                when 16#07# =>                         -- CAS (bits 5 and 4 are inputs)
                  sr := ac(7 downto 6) & '0' & '0' & ac(3 downto 0);
                  finish(6);
                when 16#08# =>                         -- NOP
                  null;
                when 16#19# =>                         -- SIO
                  sout_v := e(0);
                  e := sin & e(7 downto 1);
                when 16#1C# =>                         -- SR
                  ac := '0' & ac(7 downto 1);
                when 16#1D# =>                         -- SRL
                  ac := sr(SR_CY) & ac(7 downto 1);
                when 16#1E# =>                         -- RR
                  ac := ac(0) & ac(7 downto 1);
                when 16#1F# =>                         -- RRL
                  swap8 := ac;
                  ac := sr(SR_CY) & swap8(7 downto 1);
                  sr(SR_CY) := swap8(0);
                when 16#40# =>                         -- LDE
                  ac := e;
                  finish(6);
                when 16#50# =>                         -- ANE
                  ac := ac and e;
                  finish(6);
                when 16#58# =>                         -- ORE
                  ac := ac or e;
                  finish(6);
                when 16#60# =>                         -- XRE
                  ac := ac xor e;
                  finish(6);
                when 16#68# =>                         -- DAE
                  alu := decimal_add(ac, e, sr(SR_CY));
                  ac := alu.value;
                  sr(SR_CY) := alu.carry;
                  finish(11);
                when 16#70# =>                         -- ADE
                  alu := binary_add(ac, e, sr(SR_CY));
                  ac := alu.value;
                  sr(SR_CY) := alu.carry;
                  sr(SR_OV) := alu.overflow;
                  finish(7);
                when 16#78# =>                         -- CAE
                  alu := binary_add(ac, not e, sr(SR_CY));
                  ac := alu.value;
                  sr(SR_CY) := alu.carry;
                  sr(SR_OV) := alu.overflow;
                  finish(8);
                when 16#30# to 16#33# =>               -- XPAL
                  swap8 := p(ptr)(7 downto 0);
                  p(ptr)(7 downto 0) := ac;
                  ac := swap8;
                  finish(8);
                when 16#34# to 16#37# =>               -- XPAH
                  swap8 := p(ptr)(15 downto 8);
                  p(ptr)(15 downto 8) := ac;
                  ac := swap8;
                  finish(8);
                when 16#3C# to 16#3F# =>               -- XPPC
                  swap16 := p(0);
                  p(0)   := p(ptr);
                  p(ptr) := swap16;
                  finish(7);
                when others =>                         -- undefined: a one byte NOP
                  null;
              end case;
            end if;

          ----------------------------------------------------------------
          -- the displacement byte is in 'data'
          ----------------------------------------------------------------
          when S_DISP =>
            disp  := data;
            op_group := op(7 downto 3);

            -- displacement X'80 means "use the E register"
            if data = x"80" then
              step := signed(e);
            else
              step := signed(data);
            end if;

            -- auto-indexing exists only in the memory reference group
            auto_index := (op(7 downto 6) = "11") and (op(2) = '1');

            -- effective address
            if ptr = 0 then
              ea := add12(p(0), step);
            elsif auto_index and step(7) = '1' then    -- pre-decrement
              p(ptr) := add12(p(ptr), step);
              ea := p(ptr);
            elsif auto_index then                      -- post-increment
              ea := p(ptr);
              p(ptr) := add12(p(ptr), step);
            else
              ea := add12(p(ptr), step);
            end if;

            if op = x"8F" then
              -- DLY: 13 + 2*AC + 514*disp microcycles, AC ends at FF
              needed := to_unsigned(13, 20)
                        + shift_left(resize(ac, 20), 1)
                        + shift_left(resize(data, 20), 9)
                        + shift_left(resize(data, 20), 1);
              ac    := x"FF";
              state := S_FINISH;

            elsif op(7 downto 4) = "1001" then
              -- JMP JP JZ JNZ
              case op(3 downto 2) is
                when "00"   => take := true;
                when "01"   => take := ac(7) = '0';
                when "10"   => take := ac = x"00";
                when others => take := ac /= x"00";
              end case;
              if take then
                p(0) := ea;
                finish(11);
              else
                finish(9);
              end if;

            elsif op(7 downto 2) = "101010" or op(7 downto 2) = "101110" then
              -- ILD / DLD
              start_read(ea, S_RMW);

            elsif op(7 downto 6) /= "11" then
              -- undefined: a two byte NOP
              finish(5);

            elsif ptr = 0 and op(2) = '1' then
              -- immediate: LDI ANI ORI XRI DAI ADI CAI
              if op_group /= "11001" then
                alu_operation(op_group, data);
              end if;
              finish(immediate_cycles(op_group));

            elsif op_group = "11001" then
              -- ST
              needed := to_unsigned(memory_cycles(op_group), 20);
              start_write(ea, ac, S_FINISH);

            else
              -- LD AND OR XOR DAD ADD CAD
              needed := to_unsigned(memory_cycles(op_group), 20);
              start_read(ea, S_ALU);
            end if;

          when S_ALU =>
            alu_operation(op(7 downto 3), data);
            state := S_FINISH;

          when S_RMW =>
            if op(4) = '0' then
              result8 := data + 1;                     -- ILD
            else
              result8 := data - 1;                     -- DLD
            end if;
            ac     := result8;
            needed := to_unsigned(22, 20);
            start_write(ea, result8, S_FINISH);

          ----------------------------------------------------------------
          -- wait for the instruction time, then go on
          ----------------------------------------------------------------
          when S_FINISH =>
            if elapsed >= needed then
              cycles_total := cycles_total + resize(needed, 32);
              state := S_START;
            end if;

          when S_HALTED =>
            null;

        end case;
      end if;

      -- outputs
      bus_addr   <= std_logic_vector(addr_v);
      bus_dout   <= std_logic_vector(dout_v);
      bus_rd     <= rd_v;
      bus_wr     <= wr_v;
      sout       <= sout_v;
      halted     <= halted_v;
      flags      <= std_logic_vector(sr(2 downto 0));
      state_out  <= state;
      ac_out     <= ac;
      e_out      <= e;
      sr_out     <= sr;
      p_out      <= p;
      cycles_out <= cycles_total;
    end if;
  end process cpu;

  -- debug outputs
  dbg_start  <= '1' when state_out = S_START else '0';
  dbg_pc     <= std_logic_vector(add12(p_out(0), to_signed(1, 8)));
  dbg_ac     <= std_logic_vector(ac_out);
  dbg_e      <= std_logic_vector(e_out);
  dbg_sr     <= std_logic_vector(sr_out);
  dbg_p1     <= std_logic_vector(p_out(1));
  dbg_p2     <= std_logic_vector(p_out(2));
  dbg_p3     <= std_logic_vector(p_out(3));
  dbg_cycles <= std_logic_vector(cycles_out);

end architecture rtl;
--------------------------------------------------------------------------------
-- cpu2650.vhd : Signetics 2650A processor core
--
-- Reference : Signetics 2650 Microprocessor User Manual, and the C core of the
--             em emulator (common/processors/2650/2650.c), which this core follows
--             instruction by instruction.
--
-- How it works
--   The core is a state machine on the fast clock "clk".  An instruction is executed
--   in a few clock periods (a memory read takes 3), then the core waits until the time
--   that the real 2650 needs has passed : the input "ce" is one pulse per MACHINE CYCLE
--   (3 periods of the 2650 clock, for example 1 MHz clock -> ce at 333.33 kHz), and an
--   instruction lasts 2, 3 or 4 machine cycles (+2 for an indirect address), see the
--   table of the manual.  So a program that counts instructions (the delay loops of
--   PIPBUG, the serial line made with FLAG and SENSE) runs at the right speed.
--
--   If "ce" is tied to '1' the core runs as fast as it can, but then the timing is
--   not the one of the 2650.  To keep the exact timing, ce must come at most every
--   8 clock periods (an instruction needs at least 2 machine cycles, the fast part of
--   the longest one is about 30 clock periods for 6 machine cycles).
--
-- Memory bus : mem_addr is registered.  A read is
--      period 0 : mem_addr and mem_rd set       (the core is in the state that asks)
--      period 1 : the memory latches the address (a block RAM)
--      period 2 : the core samples mem_din
--   so a synchronous memory (block RAM with registered address or output) is right.
--   A write is mem_addr, mem_dout and mem_wr = '1' during exactly one clock period.
--
-- I/O : REDD WRTD (io_kind "00"), REDC WRTC ("01"), REDE WRTE ("10", io_addr = the
--   byte that follows the opcode).  The read is io_rd = '1' during 2 periods, io_din is
--   sampled at the end.  The write is io_wr = '1' during one period with io_dout.
--
-- Pins : sense (input, bit 7 of the PSU, synchronised here), flag (output, bit 6 of the
--   PSU).  Interrupt : int_req is a level.  When the core takes it (II = 0, between two
--   instructions) it pulses int_ack, samples int_vector, and executes a ZBSR with this
--   byte.  The device removes int_req when it sees int_ack (or when the program has
--   served it), as with the real chip the request must be removed by the program.
--
-- Reset (reset_n, active low) clears the interrupt inhibit bit, the halted state, the
--   IAR (page 0 byte 0).  The other registers keep their value, like the real chip
--   (here they are 0 at power up).
--
-- Only the documented instructions exist.  An opcode that the manual does not define
-- is a two cycle NOP (LODZ R0, the opcodes 10 11 90 91 B6 B7 and STR immediate).
--------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity cpu2650 is
  port (
    clk         : in  std_logic;
    reset_n     : in  std_logic;
    ce          : in  std_logic;                       -- one pulse per machine cycle

    mem_addr    : out std_logic_vector(14 downto 0);
    mem_din     : in  std_logic_vector(7 downto 0);
    mem_dout    : out std_logic_vector(7 downto 0);
    mem_rd      : out std_logic;
    mem_wr      : out std_logic;

    io_kind     : out std_logic_vector(1 downto 0);    -- 00 data, 01 control, 10 extended
    io_addr     : out std_logic_vector(7 downto 0);    -- REDE, WRTE
    io_dout     : out std_logic_vector(7 downto 0);
    io_din      : in  std_logic_vector(7 downto 0);
    io_rd       : out std_logic;
    io_wr       : out std_logic;

    sense       : in  std_logic;
    flag        : out std_logic;

    int_req     : in  std_logic;
    int_vector  : in  std_logic_vector(7 downto 0);
    int_ack     : out std_logic;

    halted      : out std_logic;                       -- the HALT instruction was executed

    dbg_start   : out std_logic;                       -- one pulse at the start of each instruction
    dbg_pc      : out std_logic_vector(14 downto 0);   -- ... with its address
    dbg_r0      : out std_logic_vector(7 downto 0);
    dbg_psu     : out std_logic_vector(7 downto 0);
    dbg_psl     : out std_logic_vector(7 downto 0)
  );
end entity cpu2650;

architecture rtl of cpu2650 is

  
  ------------------------------------------------------------------------------
  -- types
  ------------------------------------------------------------------------------
  type state_t is (
    S_FETCH,          -- start of an instruction : interrupt, halt, read the opcode
    S_RD1, S_RD2,     -- the two last periods of a memory read
    S_DECODE,         -- the opcode is in rdata
    S_GOT_BYTE1,      -- the first byte after the opcode
    S_GOT_BYTE2,      -- the second byte of an absolute address
    S_PTR_HI,         -- the pointer of an indirect address
    S_PTR_LO,
    S_EA_READY,       -- the effective address is in ea
    S_DATA,           -- the operand read in memory is in rdata
    S_EXECUTE,
    S_WR1,            -- end of a write
    S_IO1, S_IO2,     -- an I/O read
    S_INT1,           -- interrupt acknowledge
    S_FINISH          -- wait for the machine cycles of the instruction
  );

  -- what follows the opcode
  type class_t is (C_NONE, C_IMM, C_REL, C_ABS, C_BRANCH_ABS);

  type reg_array_t is array (0 to 5) of unsigned(7 downto 0);     -- R1-R3 of the bank 0, then of the bank 1
  type ras_t       is array (0 to 7) of unsigned(14 downto 0);    -- return address stack

  type add_result_t is record
    value : unsigned(7 downto 0);
    c     : std_logic;
    idc   : std_logic;
    ovf   : std_logic;
  end record;

  type rotate_result_t is record
    value     : unsigned(7 downto 0);
    carry_out : std_logic;
  end record;

  ------------------------------------------------------------------------------
  -- functions
  ------------------------------------------------------------------------------

  -- the PSL bits
  constant PSL_C   : natural := 0;
  constant PSL_COM : natural := 1;
  constant PSL_OVF : natural := 2;
  constant PSL_WC  : natural := 3;
  constant PSL_RS  : natural := 4;
  constant PSL_IDC : natural := 5;

  -- a 13 bit increment : the page (bits 14 and 13) does not change
  function inc_in_page(a : unsigned(14 downto 0)) return unsigned is
    variable result : unsigned(14 downto 0);
  begin
    result(14 downto 13) := a(14 downto 13);
    result(12 downto 0)  := a(12 downto 0) + 1;
    return result;
  end function;

  -- condition code of a result : zero 00, positive 01, negative 10
  function cc_of(v : unsigned(7 downto 0)) return std_logic_vector is
  begin
    if v = 0 then
      return "00";
    elsif v(7) = '1' then
      return "10";
    else
      return "01";
    end if;
  end function;

  -- a + b + carry, with C, IDC and OVF
  function add8(a : unsigned(7 downto 0); b : unsigned(7 downto 0); cin : std_logic) return add_result_t is
    variable sum9   : unsigned(8 downto 0);
    variable low5   : unsigned(4 downto 0);
    variable carry  : unsigned(8 downto 0);
    variable result : add_result_t;
  begin
    if cin = '1' then
      carry := to_unsigned(1, 9);
    else
      carry := to_unsigned(0, 9);
    end if;
    sum9 := resize(a, 9) + resize(b, 9) + carry;
    low5 := resize(a(3 downto 0), 5) + resize(b(3 downto 0), 5) + carry(4 downto 0);
    result.value := sum9(7 downto 0);
    result.c     := sum9(8);
    result.idc   := low5(4);
    result.ovf   := (not (a(7) xor b(7))) and (a(7) xor sum9(7));
    return result;
  end function;

  -- rotate : WC = 0, 8 bit rotate.  WC = 1, 9 bit rotate through the carry
  function rotate8(v : unsigned(7 downto 0); left : boolean; wc : std_logic; c : std_logic)
    return rotate_result_t is
    variable result : rotate_result_t;
  begin
    if left then
      result.carry_out := v(7);
      result.value := v(6 downto 0) & '0';
      if wc = '1' then
        result.value(0) := c;
      else
        result.value(0) := v(7);
      end if;
    else
      result.carry_out := v(0);
      result.value := '0' & v(7 downto 1);
      if wc = '1' then
        result.value(7) := c;
      else
        result.value(7) := v(0);
      end if;
    end if;
    return result;
  end function;

  -- decimal adjust : each digit has its own 4 bit adder (no carry from the low digit to the high one)
  -- C = 0 adds 10 to the high digit, IDC = 0 adds 10 to the low digit
  function decimal_adjust(v : unsigned(7 downto 0); c : std_logic; idc : std_logic) return unsigned is
    variable v_high : unsigned(3 downto 0);
    variable v_low  : unsigned(3 downto 0);
  begin
    v_high := v(7 downto 4);
    v_low  := v(3 downto 0);
    if c = '0' then
      v_high := v_high + 10;
    end if;
    if idc = '0' then
      v_low := v_low + 10;
    end if;
    return v_high & v_low;
  end function;

  -- the index in reg_array_t of R1-R3 of the current bank
  function reg_index(n : natural; rs : std_logic) return natural is
  begin
    if rs = '1' then
      return 3 + n - 1;
    else
      return n - 1;
    end if;
  end function;

  function get_reg(n : natural; rs : std_logic; r0v : unsigned(7 downto 0); bankv : reg_array_t)
    return unsigned is
  begin
    if n = 0 then
      return r0v;
    else
      return bankv(reg_index(n, rs));
    end if;
  end function;

  procedure put_reg(variable r0v   : inout unsigned(7 downto 0);
                    variable bankv : inout reg_array_t;
                    constant n     : in    natural;
                    constant rs    : in    std_logic;
                    constant value : in    unsigned(7 downto 0)) is
  begin
    if n = 0 then
      r0v := value;
    else
      bankv(reg_index(n, rs)) := value;
    end if;
  end procedure;

  ------------------------------------------------------------------------------
  -- registers
  ------------------------------------------------------------------------------
  signal iar      : unsigned(14 downto 0)       := (others => '0');
  signal r0       : unsigned(7 downto 0)        := (others => '0');
  signal rbank    : reg_array_t                 := (others => (others => '0'));
  signal psl      : std_logic_vector(7 downto 0) := (others => '0');
  signal psu_f    : std_logic                   := '0';
  signal psu_ii   : std_logic                   := '0';
  signal psu_sp   : unsigned(2 downto 0)        := (others => '0');
  signal ras      : ras_t                       := (others => (others => '0'));
  signal halted_r : std_logic                   := '0';

  -- sequencing
  signal state      : state_t := S_FETCH;
  signal after_read : state_t := S_DECODE;
  signal cls        : class_t := C_NONE;
  signal op         : std_logic_vector(7 downto 0) := (others => '0');
  signal byte1      : std_logic_vector(7 downto 0) := (others => '0');
  signal rdata      : std_logic_vector(7 downto 0) := (others => '0');
  signal ea         : unsigned(14 downto 0) := (others => '0');
  signal ptr_hi     : unsigned(6 downto 0)  := (others => '0');
  signal src        : unsigned(7 downto 0)  := (others => '0');
  signal dest       : natural range 0 to 3  := 0;     -- register of the result (0 when indexed)
  signal io_dest    : natural range 0 to 3  := 0;
  signal zpage      : std_logic := '0';               -- ZBRR ZBSR : relative to page 0 byte 0
  signal idx_on     : std_logic := '0';               -- an index is added to the address
  signal idx_val    : unsigned(7 downto 0)  := (others => '0');
  signal is_int     : std_logic := '0';               -- the ZBSR is an interrupt entry
  signal need       : natural range 0 to 15 := 0;     -- machine cycles of the instruction
  signal elapsed    : natural range 0 to 15 := 0;     -- machine cycles since its start

  signal sense_s1, sense_s : std_logic := '1';

  -- output registers
  signal mem_addr_r : std_logic_vector(14 downto 0) := (others => '0');
  signal mem_dout_r : std_logic_vector(7 downto 0)  := (others => '0');
  signal mem_rd_r   : std_logic := '0';
  signal mem_wr_r   : std_logic := '0';
  signal io_kind_r  : std_logic_vector(1 downto 0)  := "00";
  signal io_addr_r  : std_logic_vector(7 downto 0)  := (others => '0');
  signal io_dout_r  : std_logic_vector(7 downto 0)  := (others => '0');
  signal io_rd_r    : std_logic := '0';
  signal io_wr_r    : std_logic := '0';
  signal int_ack_r  : std_logic := '0';
  signal dbg_start_r: std_logic := '0';
  signal dbg_pc_r   : std_logic_vector(14 downto 0) := (others => '0');

begin

  mem_addr   <= mem_addr_r;
  mem_dout   <= mem_dout_r;
  mem_rd     <= mem_rd_r;
  mem_wr     <= mem_wr_r;
  io_kind    <= io_kind_r;
  io_addr    <= io_addr_r;
  io_dout    <= io_dout_r;
  io_rd      <= io_rd_r;
  io_wr      <= io_wr_r;
  flag       <= psu_f;
  int_ack    <= int_ack_r;
  halted     <= halted_r;
  dbg_start  <= dbg_start_r;
  dbg_pc     <= dbg_pc_r;
  dbg_r0     <= std_logic_vector(r0);
  dbg_psu    <= sense_s & psu_f & psu_ii & "00" & std_logic_vector(psu_sp);
  dbg_psl    <= psl;

  ------------------------------------------------------------------------------
  -- the processor
  ------------------------------------------------------------------------------
  cpu : process (clk)
    -- copies of the registers, changed by the instruction and written back at the end
    variable v_r0    : unsigned(7 downto 0);
    variable v_bank  : reg_array_t;
    variable v_psl   : std_logic_vector(7 downto 0);
    variable v_f     : std_logic;
    variable v_ii    : std_logic;
    variable v_sp    : unsigned(2 downto 0);
    variable v_iar   : unsigned(14 downto 0);
    variable v_restart_elapsed : boolean;

    -- scratch
    variable v_op     : std_logic_vector(7 downto 0);
    variable v_cls    : class_t;
    variable v_b1     : std_logic_vector(7 downto 0);
    variable v_group  : std_logic_vector(2 downto 0);
    variable v_mode   : std_logic_vector(1 downto 0);
    variable v_r      : natural range 0 to 3;
    variable v_rs     : std_logic;
    variable v_off13  : unsigned(12 downto 0);
    variable v_ea     : unsigned(14 downto 0);
    variable v_ctl    : std_logic_vector(1 downto 0);
    variable v_idx    : unsigned(7 downto 0);
    variable v_src    : unsigned(7 downto 0);
    variable v_dst    : unsigned(7 downto 0);
    variable v_dst_n  : natural range 0 to 3;
    variable v_res    : unsigned(7 downto 0);
    variable v_add    : add_result_t;
    variable v_rot    : rotate_result_t;
    variable v_taken  : boolean;
    variable v_cond   : boolean;
    variable v_sub    : boolean;
    variable v_psu    : std_logic_vector(7 downto 0);
    variable v_mask   : std_logic_vector(7 downto 0);
    variable v_ptr    : unsigned(14 downto 0);
  begin
    if rising_edge(clk) then

      -- the sense line comes from outside : two flip-flops
      sense_s1 <= sense;
      sense_s  <= sense_s1;

      if reset_n = '0' then
        iar         <= (others => '0');
        psu_ii      <= '0';
        halted_r    <= '0';
        state       <= S_FETCH;
        mem_rd_r    <= '0';
        mem_wr_r    <= '0';
        io_rd_r     <= '0';
        io_wr_r     <= '0';
        int_ack_r   <= '0';
        dbg_start_r <= '0';
        elapsed     <= 0;
        need        <= 0;
        is_int      <= '0';
      else
        v_r0   := r0;
        v_bank := rbank;
        v_psl  := psl;
        v_f    := psu_f;
        v_ii   := psu_ii;
        v_sp   := psu_sp;
        v_iar  := iar;
        v_rs   := psl(PSL_RS);
        v_restart_elapsed := false;
        dbg_start_r <= '0';

        case state is

          ----------------------------------------------------------------------
          when S_FETCH =>
            v_restart_elapsed := true;
            if int_req = '1' and v_ii = '0' then
              int_ack_r <= '1';
              state     <= S_INT1;
            elsif halted_r = '1' then
              null;                                     -- wait for an interrupt or a reset
            else
              dbg_start_r <= '1';
              dbg_pc_r    <= std_logic_vector(v_iar);
              mem_addr_r  <= std_logic_vector(v_iar);
              mem_rd_r    <= '1';
              v_iar       := inc_in_page(v_iar);
              after_read  <= S_DECODE;
              state       <= S_RD1;
            end if;

          ----------------------------------------------------------------------
          when S_RD1 =>
            state <= S_RD2;

          when S_RD2 =>
            rdata    <= mem_din;
            mem_rd_r <= '0';
            state    <= after_read;

          ----------------------------------------------------------------------
          -- interrupt : the vector is taken as the byte of a ZBSR
          when S_INT1 =>
            int_ack_r <= '0';
            rdata     <= int_vector;
            op        <= x"BB";
            cls       <= C_REL;
            zpage     <= '1';
            idx_on    <= '0';
            is_int    <= '1';
            need      <= 3;
            halted_r  <= '0';
            state     <= S_GOT_BYTE1;

          ----------------------------------------------------------------------
          when S_DECODE =>
            v_op   := rdata;
            op     <= rdata;
            v_r    := to_integer(unsigned(rdata(1 downto 0)));
            idx_on <= '0';
            zpage  <= '0';
            dest   <= to_integer(unsigned(rdata(1 downto 0)));
            v_cls  := C_NONE;
            state  <= S_EXECUTE;
            need   <= 2;

            if v_op(4) = '0' then
              -- the ALU instructions : LOD EOR AND IOR ADD SUB STR COM  x  Z I R A
              v_group := v_op(7 downto 5);
              v_mode  := v_op(3 downto 2);
              case v_mode is
                when "00" =>
                  if v_r = 0 then
                    if v_group = "010" then             -- ANDZ R0 is HALT
                      halted_r <= '1';
                      state    <= S_FINISH;
                    elsif v_group = "110" or v_group = "000" then
                      state    <= S_FINISH;             -- STRZ R0 is NOP, LODZ R0 is not defined
                    end if;
                  end if;
                when "01" =>
                  v_cls := C_IMM;                       -- immediate (STR immediate does not exist : no effect)
                when "10" =>
                  v_cls := C_REL;
                  need  <= 3;
                when others =>
                  v_cls := C_ABS;
                  need  <= 4;
              end case;
            else
              case v_op(3 downto 2) is
                when "00" =>                            -- SPSU SPSL REDC RRR REDD LPSU LPSL WRTC RRL WRTD
                  null;
                when "01" =>
                  need <= 3;
                  case v_op(7 downto 5) is
                    when "000" | "001" =>               -- RETC RETE
                      null;
                    when "010" | "011" | "110" | "111" =>   -- REDE PSW WRTE TMI : one byte follows
                      v_cls := C_IMM;
                    when "100" =>                       -- DAR
                      null;
                    when others =>                      -- B4 B5 TPSU TPSL, B6 B7 do not exist
                      if v_r < 2 then
                        v_cls := C_IMM;
                      else
                        need  <= 2;
                      end if;
                  end case;
                when "10" =>                            -- relative branches
                  v_cls := C_REL;
                  need  <= 3;
                  if v_op = x"9B" or v_op = x"BB" then
                    zpage <= '1';                       -- ZBRR ZBSR
                  end if;
                when others =>                          -- absolute branches
                  v_cls := C_BRANCH_ABS;
                  need  <= 3;
              end case;
            end if;

            cls <= v_cls;
            if v_cls /= C_NONE then                     -- the operand byte(s) to read
              mem_addr_r <= std_logic_vector(v_iar);
              mem_rd_r   <= '1';
              v_iar      := inc_in_page(v_iar);
              after_read <= S_GOT_BYTE1;
              state      <= S_RD1;
            end if;

          ----------------------------------------------------------------------
          when S_GOT_BYTE1 =>
            v_b1  := rdata;
            byte1 <= rdata;
            case cls is
              when C_REL =>
                -- 7 bit signed displacement from the byte after the instruction, inside the page
                v_off13 := unsigned(resize(signed(v_b1(6 downto 0)), 13));
                if zpage = '1' then
                  v_ea := "00" & v_off13;
                else
                  v_ea := v_iar(14 downto 13) & (v_iar(12 downto 0) + v_off13);
                end if;
                ea <= v_ea;
                if v_b1(7) = '1' then                   -- indirect : read the pointer
                  need       <= need + 2;
                  mem_addr_r <= std_logic_vector(v_ea);
                  mem_rd_r   <= '1';
                  after_read <= S_PTR_HI;
                  state      <= S_RD1;
                else
                  state <= S_EA_READY;
                end if;
              when C_ABS | C_BRANCH_ABS =>
                mem_addr_r <= std_logic_vector(v_iar);
                mem_rd_r   <= '1';
                v_iar      := inc_in_page(v_iar);
                after_read <= S_GOT_BYTE2;
                state      <= S_RD1;
              when others =>                            -- immediate
                state <= S_EXECUTE;
            end case;

          ----------------------------------------------------------------------
          when S_GOT_BYTE2 =>
            v_r := to_integer(unsigned(op(1 downto 0)));
            if cls = C_ABS then
              -- 13 bit address in the page of the instruction, index control in the bits 6-5
              v_off13 := unsigned(byte1(4 downto 0) & rdata);
              v_ea    := v_iar(14 downto 13) & v_off13;
              v_ctl   := byte1(6 downto 5);
              if v_ctl /= "00" then
                v_idx := get_reg(v_r, v_rs, v_r0, v_bank);
                if v_ctl = "01" then
                  v_idx := v_idx + 1;
                elsif v_ctl = "10" then
                  v_idx := v_idx - 1;
                end if;
                put_reg(v_r0, v_bank, v_r, v_rs, v_idx);
                idx_on  <= '1';
                idx_val <= v_idx;
                dest    <= 0;                           -- an indexed instruction works on R0
              else
                v_idx := (others => '0');
              end if;
              if byte1(7) = '1' then                    -- indirect : the index is added to the pointer
                ea         <= v_ea;
                need       <= need + 2;
                mem_addr_r <= std_logic_vector(v_ea);
                mem_rd_r   <= '1';
                after_read <= S_PTR_HI;
                state      <= S_RD1;
              else
                if v_ctl /= "00" then                   -- direct : the index stays in the page
                  v_ea := v_iar(14 downto 13) & (v_off13 + resize(v_idx, 13));
                end if;
                ea    <= v_ea;
                state <= S_EA_READY;
              end if;
            else
              -- absolute branch : 15 bit address
              v_ea := unsigned(byte1(6 downto 0) & rdata);
              if op = x"9F" or op = x"BF" then          -- BXA BSXA : R3 is added
                idx_on  <= '1';
                idx_val <= get_reg(3, v_rs, v_r0, v_bank);
                v_idx   := get_reg(3, v_rs, v_r0, v_bank);
              else
                v_idx := (others => '0');
              end if;
              if byte1(7) = '1' then
                ea         <= v_ea;
                need       <= need + 2;
                mem_addr_r <= std_logic_vector(v_ea);
                mem_rd_r   <= '1';
                after_read <= S_PTR_HI;
                state      <= S_RD1;
              else
                ea    <= v_ea + resize(v_idx, 15);
                state <= S_EXECUTE;
              end if;
            end if;

          ----------------------------------------------------------------------
          when S_PTR_HI =>
            ptr_hi     <= unsigned(rdata(6 downto 0));  -- the high bit of the pointer is not used
            mem_addr_r <= std_logic_vector(inc_in_page(ea));
            mem_rd_r   <= '1';
            after_read <= S_PTR_LO;
            state      <= S_RD1;

          when S_PTR_LO =>
            v_ptr := ptr_hi & unsigned(rdata);
            if idx_on = '1' then
              v_ptr := v_ptr + resize(idx_val, 15);
            end if;
            ea <= v_ptr;
            if cls = C_BRANCH_ABS then
              state <= S_EXECUTE;
            else
              state <= S_EA_READY;
            end if;

          ----------------------------------------------------------------------
          -- the address is known : an ALU instruction reads its operand (except STR)
          when S_EA_READY =>
            if op(4) = '0' and op(7 downto 5) /= "110" then
              mem_addr_r <= std_logic_vector(ea);
              mem_rd_r   <= '1';
              after_read <= S_DATA;
              state      <= S_RD1;
            else
              state <= S_EXECUTE;
            end if;

          when S_DATA =>
            src   <= unsigned(rdata);
            state <= S_EXECUTE;

          ----------------------------------------------------------------------
          when S_EXECUTE =>
            state <= S_FINISH;
            v_op  := op;
            v_r   := to_integer(unsigned(op(1 downto 0)));

            if v_op(4) = '0' then
              ------------------------------------------------------------------
              -- ALU group
              ------------------------------------------------------------------
              v_group := v_op(7 downto 5);
              v_mode  := v_op(3 downto 2);
              case v_mode is
                when "00" =>
                  v_src   := get_reg(v_r, v_rs, v_r0, v_bank);
                  v_dst_n := 0;
                when "01" =>
                  v_src   := unsigned(byte1);
                  v_dst_n := dest;
                when others =>
                  v_src   := src;
                  v_dst_n := dest;
              end case;
              v_dst := get_reg(v_dst_n, v_rs, v_r0, v_bank);

              case v_group is
                when "000" =>                           -- LOD
                  if not (v_mode = "00" and v_r = 0) then
                    put_reg(v_r0, v_bank, v_dst_n, v_rs, v_src);
                    v_psl(7 downto 6) := cc_of(v_src);
                  end if;
                when "001" =>                           -- EOR
                  v_res := v_dst xor v_src;
                  put_reg(v_r0, v_bank, v_dst_n, v_rs, v_res);
                  v_psl(7 downto 6) := cc_of(v_res);
                when "010" =>                           -- AND
                  v_res := v_dst and v_src;
                  put_reg(v_r0, v_bank, v_dst_n, v_rs, v_res);
                  v_psl(7 downto 6) := cc_of(v_res);
                when "011" =>                           -- IOR
                  v_res := v_dst or v_src;
                  put_reg(v_r0, v_bank, v_dst_n, v_rs, v_res);
                  v_psl(7 downto 6) := cc_of(v_res);
                when "100" =>                           -- ADD : the carry in is C only with WC
                  v_add := add8(v_dst, v_src, v_psl(PSL_WC) and v_psl(PSL_C));
                  put_reg(v_r0, v_bank, v_dst_n, v_rs, v_add.value);
                  v_psl(PSL_C)   := v_add.c;
                  v_psl(PSL_IDC) := v_add.idc;
                  v_psl(PSL_OVF) := v_add.ovf;
                  v_psl(7 downto 6) := cc_of(v_add.value);
                when "101" =>                           -- SUB : a + not b + carry, C = 1 : no borrow
                  if v_psl(PSL_WC) = '1' then
                    v_add := add8(v_dst, not v_src, v_psl(PSL_C));
                  else
                    v_add := add8(v_dst, not v_src, '1');
                  end if;
                  put_reg(v_r0, v_bank, v_dst_n, v_rs, v_add.value);
                  v_psl(PSL_C)   := v_add.c;
                  v_psl(PSL_IDC) := v_add.idc;
                  v_psl(PSL_OVF) := v_add.ovf;
                  v_psl(7 downto 6) := cc_of(v_add.value);
                when "110" =>                           -- STR
                  if v_mode = "00" then                 -- STRZ r : R0 into r
                    put_reg(v_r0, v_bank, v_r, v_rs, v_r0);
                    v_psl(7 downto 6) := cc_of(v_r0);
                  elsif v_mode /= "01" then             -- STRR STRA : write in memory
                    mem_addr_r <= std_logic_vector(ea);
                    mem_dout_r <= std_logic_vector(v_dst);
                    mem_wr_r   <= '1';
                    state      <= S_WR1;
                  end if;
                when others =>                          -- COM : the condition code only
                  if v_psl(PSL_COM) = '1' then          -- logical (unsigned)
                    if v_dst > v_src then
                      v_psl(7 downto 6) := "01";
                    elsif v_dst < v_src then
                      v_psl(7 downto 6) := "10";
                    else
                      v_psl(7 downto 6) := "00";
                    end if;
                  else                                  -- arithmetic (signed)
                    if signed(v_dst) > signed(v_src) then
                      v_psl(7 downto 6) := "01";
                    elsif signed(v_dst) < signed(v_src) then
                      v_psl(7 downto 6) := "10";
                    else
                      v_psl(7 downto 6) := "00";
                    end if;
                  end if;
              end case;

            else
              case v_op(3 downto 2) is

                ----------------------------------------------------------------
                when "00" =>
                  case v_op(7 downto 5) is
                    when "000" =>
                      if v_r = 2 then                   -- SPSU
                        v_psu := sense_s & v_f & v_ii & "00" & std_logic_vector(v_sp);
                        v_r0  := unsigned(v_psu);
                        v_psl(7 downto 6) := cc_of(v_r0);
                      elsif v_r = 3 then                -- SPSL
                        v_r0  := unsigned(v_psl);
                        v_psl(7 downto 6) := cc_of(v_r0);
                      end if;
                    when "100" =>
                      if v_r = 2 then                   -- LPSU
                        v_f  := v_r0(6);
                        v_ii := v_r0(5);
                        v_sp := v_r0(2 downto 0);
                      elsif v_r = 3 then                -- LPSL
                        v_psl := std_logic_vector(v_r0);
                      end if;
                    when "010" | "110" =>               -- RRR RRL
                      v_dst := get_reg(v_r, v_rs, v_r0, v_bank);
                      v_rot := rotate8(v_dst, v_op(7 downto 5) = "110", v_psl(PSL_WC), v_psl(PSL_C));
                      put_reg(v_r0, v_bank, v_r, v_rs, v_rot.value);
                      v_psl(PSL_OVF) := v_dst(7) xor v_rot.value(7);
                      if v_psl(PSL_WC) = '1' then
                        v_psl(PSL_C)   := v_rot.carry_out;
                        v_psl(PSL_IDC) := v_rot.value(5);
                      end if;
                      v_psl(7 downto 6) := cc_of(v_rot.value);
                    when "001" | "011" =>               -- REDC REDD
                      io_dest   <= v_r;
                      io_rd_r   <= '1';
                      if v_op(7 downto 5) = "001" then
                        io_kind_r <= "01";
                      else
                        io_kind_r <= "00";
                      end if;
                      state     <= S_IO1;
                    when others =>                      -- WRTC WRTD
                      io_dout_r <= std_logic_vector(get_reg(v_r, v_rs, v_r0, v_bank));
                      io_wr_r   <= '1';
                      if v_op(7 downto 5) = "101" then
                        io_kind_r <= "01";
                      else
                        io_kind_r <= "00";
                      end if;
                      state     <= S_WR1;
                  end case;

                ----------------------------------------------------------------
                when "01" =>
                  case v_op(7 downto 5) is
                    when "000" | "001" =>               -- RETC RETE
                      if v_r = 3 or v_r = to_integer(unsigned(v_psl(7 downto 6))) then
                        v_iar := ras(to_integer(v_sp));
                        v_sp  := v_sp - 1;
                        if v_op(7 downto 5) = "001" then
                          v_ii := '0';                  -- RETE enables the interrupts
                        end if;
                      end if;
                    when "010" =>                       -- REDE
                      io_dest   <= v_r;
                      io_addr_r <= byte1;
                      io_kind_r <= "10";
                      io_rd_r   <= '1';
                      state     <= S_IO1;
                    when "110" =>                       -- WRTE
                      io_dout_r <= std_logic_vector(get_reg(v_r, v_rs, v_r0, v_bank));
                      io_addr_r <= byte1;
                      io_kind_r <= "10";
                      io_wr_r   <= '1';
                      state     <= S_WR1;
                    when "011" =>                       -- CPSU CPSL PPSU PPSL
                      v_mask := byte1;
                      case v_r is
                        when 0 =>                       -- CPSU
                          v_f  := v_f and not v_mask(6);
                          v_ii := v_ii and not v_mask(5);
                          v_sp := v_sp and not unsigned(v_mask(2 downto 0));
                        when 1 =>                       -- CPSL
                          v_psl := v_psl and not v_mask;
                        when 2 =>                       -- PPSU
                          v_f  := v_f or v_mask(6);
                          v_ii := v_ii or v_mask(5);
                          v_sp := v_sp or unsigned(v_mask(2 downto 0));
                        when others =>                  -- PPSL
                          v_psl := v_psl or v_mask;
                      end case;
                    when "100" =>                       -- DAR
                      v_res := decimal_adjust(get_reg(v_r, v_rs, v_r0, v_bank), v_psl(PSL_C), v_psl(PSL_IDC));
                      put_reg(v_r0, v_bank, v_r, v_rs, v_res);
                      v_psl(7 downto 6) := cc_of(v_res);
                    when "101" =>                       -- TPSU TPSL : all the selected bits at 1 ?
                      v_mask := byte1;
                      if v_r = 0 then
                        v_psu := sense_s & v_f & v_ii & "00" & std_logic_vector(v_sp);
                        if (v_psu and v_mask) = v_mask then
                          v_psl(7 downto 6) := "00";
                        else
                          v_psl(7 downto 6) := "10";
                        end if;
                      elsif v_r = 1 then
                        if (v_psl and v_mask) = v_mask then
                          v_psl(7 downto 6) := "00";
                        else
                          v_psl(7 downto 6) := "10";
                        end if;
                      end if;
                    when others =>                      -- TMI
                      v_mask := byte1;
                      v_dst  := get_reg(v_r, v_rs, v_r0, v_bank);
                      if (std_logic_vector(v_dst) and v_mask) = v_mask then
                        v_psl(7 downto 6) := "00";
                      else
                        v_psl(7 downto 6) := "10";
                      end if;
                  end case;

                ----------------------------------------------------------------
                when others =>
                  -- the branches : BCT BST BRN BSN BCF BSF BIR BDR, relative or absolute
                  v_group := v_op(7 downto 5);
                  v_cond  := (v_r = 3) or (v_r = to_integer(unsigned(v_psl(7 downto 6))));
                  v_sub   := (v_group = "001") or (v_group = "011") or (v_group = "101");
                  v_dst   := get_reg(v_r, v_rs, v_r0, v_bank);
                  case v_group is
                    when "000" | "001" =>               -- on condition true
                      v_taken := v_cond;
                    when "100" | "101" =>               -- on condition false ; r = 3 : ZBRR ZBSR BXA BSXA
                      v_taken := (v_r = 3) or not v_cond;
                    when "010" | "011" =>               -- register not zero
                      v_taken := v_dst /= 0;
                    when "110" =>                       -- increment the register, then test
                      v_res := v_dst + 1;
                      put_reg(v_r0, v_bank, v_r, v_rs, v_res);
                      v_taken := v_res /= 0;
                    when others =>                      -- decrement
                      v_res := v_dst - 1;
                      put_reg(v_r0, v_bank, v_r, v_rs, v_res);
                      v_taken := v_res /= 0;
                  end case;
                  if v_taken then
                    if v_sub then
                      v_sp := v_sp + 1;
                      ras(to_integer(v_sp)) <= v_iar;       -- the address of the next instruction
                    end if;
                    v_iar := ea;
                  end if;
                  if is_int = '1' then
                    v_ii   := '1';
                    is_int <= '0';
                  end if;
              end case;
            end if;

          ----------------------------------------------------------------------
          when S_WR1 =>
            mem_wr_r <= '0';
            io_wr_r  <= '0';
            state    <= S_FINISH;

          when S_IO1 =>
            state <= S_IO2;

          when S_IO2 =>
            io_rd_r <= '0';
            v_res   := unsigned(io_din);
            put_reg(v_r0, v_bank, io_dest, v_rs, v_res);
            v_psl(7 downto 6) := cc_of(v_res);
            state   <= S_FINISH;

          ----------------------------------------------------------------------
          when S_FINISH =>
            if elapsed >= need then
              state <= S_FETCH;
            end if;

        end case;

        -- the elapsed machine cycles
        if v_restart_elapsed then
          elapsed <= 0;
        elsif ce = '1' and elapsed < 15 then
          elapsed <= elapsed + 1;
        end if;

        -- the registers
        r0     <= v_r0;
        rbank  <= v_bank;
        psl    <= v_psl;
        psu_f  <= v_f;
        psu_ii <= v_ii;
        psu_sp <= v_sp;
        iar    <= v_iar;
      end if;
    end if;
  end process cpu;

end architecture rtl;
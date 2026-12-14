-- cpu8.vhd : CPU 8 bits, 4 Ko, voir cpu8_spec.md (v0.1)
--
-- Un cycle de bus = un front d'horloge avec ce = '1'. addr / rw / data_out
-- sont stables pendant tout le cycle (ils ne dependent que de l'etat), data_in
-- est echantillonne au front ou ce = '1'. Memoire de bloc synchrone :
-- mettre ce a '1' un front sur deux.
--
-- Duree (cycles de bus) : LDA/STA/ADD/NOR 3 (5 en indirect), JMP 2 (4),
-- JSR 4 (6), OPR et code 5 : 2.
--
-- Les sorties dbg_* ne servent qu'au banc de test (laisser "open").

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity cpu8 is
  port (
    clk      : in  std_logic;
    rst      : in  std_logic;                       -- reset, actif haut
    ce       : in  std_logic := '1';                -- validation de cycle
    addr     : out std_logic_vector(11 downto 0);
    data_in  : in  std_logic_vector(7 downto 0);
    data_out : out std_logic_vector(7 downto 0);
    rw       : out std_logic;                       -- '1' lecture, '0' ecriture
    vma      : out std_logic;                       -- toujours '1'
    dbg_pc   : out std_logic_vector(11 downto 0);
    dbg_a    : out std_logic_vector(7 downto 0);
    dbg_c    : out std_logic;
    dbg_f0   : out std_logic;                       -- '1' : debut d'instruction
    dbg_halt : out std_logic                        -- '1' : CPU arrete (HLT)
  );
end entity cpu8;

architecture rtl of cpu8 is

  type state_t is (S_F0, S_F1, S_P1, S_P2, S_RD, S_WR, S_JS1, S_JS2, S_HALT);
  signal state : state_t := S_F0;

  signal pc    : unsigned(11 downto 0) := (others => '0');
  signal acc   : unsigned(7 downto 0)  := (others => '0');
  signal cy    : std_logic := '0';
  signal ir_h  : std_logic_vector(7 downto 0) := (others => '0');
  signal ea    : unsigned(11 downto 0) := (others => '0');
  signal ptr_h : unsigned(3 downto 0)  := (others => '0');

begin

  vma <= '1';

  dbg_pc   <= std_logic_vector(pc);
  dbg_a    <= std_logic_vector(acc);
  dbg_c    <= cy;
  dbg_f0   <= '1' when state = S_F0   else '0';
  dbg_halt <= '1' when state = S_HALT else '0';

  -- Sorties de bus : fonction de l'etat seulement.
  process (state, pc, ea, acc)
  begin
    addr     <= std_logic_vector(pc);
    data_out <= (others => '0');
    rw       <= '1';
    case state is
      when S_F0 | S_F1 | S_HALT =>
        addr <= std_logic_vector(pc);
      when S_P1 | S_RD =>
        addr <= std_logic_vector(ea);
      when S_P2 =>
        addr <= std_logic_vector(ea + 1);
      when S_WR =>
        addr     <= std_logic_vector(ea);
        rw       <= '0';
        data_out <= std_logic_vector(acc);
      when S_JS1 =>
        addr     <= std_logic_vector(ea);
        rw       <= '0';
        data_out <= "0000" & std_logic_vector(pc(11 downto 8));
      when S_JS2 =>
        addr     <= std_logic_vector(ea + 1);
        rw       <= '0';
        data_out <= std_logic_vector(pc(7 downto 0));
    end case;
  end process;

  process (clk)
    variable ea_v : unsigned(11 downto 0);
    variable go   : boolean;
    variable op   : std_logic_vector(2 downto 0);
    variable va   : unsigned(7 downto 0);
    variable vc   : std_logic;
    variable nc   : std_logic;
    variable t9   : unsigned(8 downto 0);
    variable cond : boolean;
    variable skip : boolean;
  begin
    if rising_edge(clk) then
      if rst = '1' then
        state <= S_F0;
        pc    <= (others => '0');
        acc   <= (others => '0');
        cy    <= '0';
        ir_h  <= (others => '0');
        ea    <= (others => '0');
        ptr_h <= (others => '0');
      elsif ce = '1' then
        case state is

          -- octet 0 : code operation, I, adresse haute
          when S_F0 =>
            ir_h  <= data_in;
            pc    <= pc + 1;
            state <= S_F1;

          -- octet 1 (S_F1) ou fin de lecture du pointeur (S_P2) :
          -- l'adresse effective est connue, on execute ou on passe au cycle suivant
          when S_F1 | S_P2 =>
            op := ir_h(7 downto 5);
            go := true;
            if state = S_F1 then
              pc   <= pc + 1;                         -- PC' = adresse suivante
              ea_v := unsigned(ir_h(3 downto 0)) & unsigned(data_in);
              if ir_h(4) = '1' and op /= "101" and op /= "111" then
                ea    <= ea_v;                        -- adresse du pointeur
                state <= S_P1;
                go    := false;
              end if;
            else
              ea_v := ptr_h & unsigned(data_in);
            end if;

            if go then
              state <= S_F0;
              case op is
                when "000" | "010" | "011" =>         -- LDA, ADD, NOR
                  ea    <= ea_v;
                  state <= S_RD;
                when "001" =>                         -- STA
                  ea    <= ea_v;
                  state <= S_WR;
                when "100" =>                         -- JMP
                  pc <= ea_v;
                when "110" =>                         -- JSR
                  ea    <= ea_v;
                  state <= S_JS1;
                when "111" =>                         -- OPR
                  if ir_h(4) = '0' then
                    -- groupe 1 : CLA CLC CMA CMC INC RAR RAL, dans cet ordre
                    va := acc;
                    vc := cy;
                    if ir_h(3) = '1' then va := (others => '0'); end if;
                    if ir_h(2) = '1' then vc := '0'; end if;
                    if ir_h(1) = '1' then va := not va; end if;
                    if ir_h(0) = '1' then vc := not vc; end if;
                    if data_in(7) = '1' then
                      t9 := ('0' & va) + 1;
                      va := t9(7 downto 0);
                      vc := t9(8);
                    end if;
                    if data_in(6) = '1' and data_in(5) = '0' then      -- RAR
                      nc := va(0);
                      va := vc & va(7 downto 1);
                      vc := nc;
                    elsif data_in(5) = '1' and data_in(6) = '0' then   -- RAL
                      nc := va(7);
                      va := va(6 downto 0) & vc;
                      vc := nc;
                    end if;
                    acc <= va;
                    cy  <= vc;
                  else
                    -- groupe 2 : SKZ SKN SKC REV HLT
                    cond := (ir_h(3) = '1' and acc = 0) or
                            (ir_h(2) = '1' and acc(7) = '1') or
                            (ir_h(1) = '1' and cy = '1');
                    if ir_h(0) = '1' then
                      skip := not cond;
                    else
                      skip := cond;
                    end if;
                    if skip then
                      pc <= pc + 3;                   -- saute 2 octets de plus
                    end if;
                    if data_in(7) = '1' then
                      state <= S_HALT;
                    end if;
                  end if;
                when others =>                        -- code 5 : NOP
                  null;
              end case;
            end if;

          -- lecture de l'octet haut du pointeur (4 bits utiles)
          when S_P1 =>
            ptr_h <= unsigned(data_in(3 downto 0));
            state <= S_P2;

          -- lecture de l'operande
          when S_RD =>
            op := ir_h(7 downto 5);
            case op is
              when "000" =>                           -- LDA
                acc <= unsigned(data_in);
              when "010" =>                           -- ADD : A + M + C
                t9 := ('0' & acc) + ('0' & unsigned(data_in));
                if cy = '1' then
                  t9 := t9 + 1;
                end if;
                acc <= t9(7 downto 0);
                cy  <= t9(8);
              when others =>                          -- NOR
                acc <= not (acc or unsigned(data_in));
            end case;
            state <= S_F0;

          when S_WR =>
            state <= S_F0;

          -- JSR : M[EA] <- 0000:PC'[11:8], M[EA+1] <- PC'[7:0], PC <- EA+2
          when S_JS1 =>
            state <= S_JS2;
          when S_JS2 =>
            pc    <= ea + 2;
            state <= S_F0;

          when S_HALT =>
            null;
        end case;
      end if;
    end if;
  end process;

end architecture rtl;

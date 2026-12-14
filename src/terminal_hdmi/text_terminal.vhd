--------------------------------------------------------------------------------
--  text_terminal.vhd : video_terminal for a 80 x 30 screen, with a 40 column mode
--
--  Same behaviour as video_terminal (control characters, ECMA-48 subset, see that
--  file), with these differences :
--    * the screen is ROWS lines of STRIDE cells (80 x 30 = 2400 cells) ;
--    * the input wide selects the width of a line : '1' = 80 columns, '0' = 40.
--      The cells of a line are always STRIDE apart in the RAM, so changing the
--      mode never moves a character ; in 40 column mode only the first 40 cells
--      of each line are used (the display shows them with doubled dots) ;
--    * the character code is the full 7 bit ASCII (the font has lower case) ;
--    * the screen is a ring of ROWS lines, start_base is the first cell of the
--      top line, as before.
--  busy is high while cells are cleared (2400 clocks after the reset, STRIDE
--  clocks for each scroll).  A character that comes while busy is lost.
--------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

entity text_terminal is
    generic (
        ROWS        : positive := 30;
        STRIDE      : positive := 80;                     -- cells between two lines
        ADDR_BITS   : positive := 12                      -- 2^ADDR_BITS >= ROWS * STRIDE
    );
    port (
        clock       : in  std_logic;
        reset_n     : in  std_logic;

        wr          : in  std_logic;                      -- write a character, one clock
        wdata       : in  std_logic_vector(6 downto 0);   -- ASCII
        wide        : in  std_logic;                      -- '1' = 80 columns, '0' = 40
        clear_n     : in  std_logic;                      -- clear the screen and home the cursor
        busy        : out std_logic;

        ram_we      : out std_logic;                      -- to the character RAM
        ram_addr    : out std_logic_vector(ADDR_BITS - 1 downto 0);
        ram_data    : out std_logic_vector(6 downto 0);

        cursor_addr : out std_logic_vector(ADDR_BITS - 1 downto 0);   -- the cell of the cursor
        start_base  : out std_logic_vector(ADDR_BITS - 1 downto 0)   -- the first cell of the top line
    );
end entity text_terminal;

architecture rtl of text_terminal is

    constant SCREEN    : integer := STRIDE * ROWS;          -- 2400 cells

    constant SPACE     : std_logic_vector(6 downto 0) := "0100000";  -- 20H
    constant CR        : std_logic_vector(6 downto 0) := "0001101";  -- 0DH
    constant BACKSPACE : std_logic_vector(6 downto 0) := "0001000";  -- 08H    
    constant DEL       : std_logic_vector(6 downto 0) := "1111111";  -- 7FH
    constant FORM_FEED : std_logic_vector(6 downto 0) := "0001100";  -- 0CH
    constant ESC       : std_logic_vector(6 downto 0) := "0011011";  -- 1BH
    constant BRACKET   : std_logic_vector(6 downto 0) := "1011011";  -- 5BH  [

    constant PARAM_MAX : integer := 255;                  -- numbers saturate here

    type state_type is (CLEARING, READY);
    signal state      : state_type;

    -- the escape sequence reader
    type parse_type is (NORMAL, GOT_ESC, IN_CSI);
    signal parse      : parse_type;
    signal param1     : integer range 0 to PARAM_MAX;     -- first number, 0 = missing
    signal param2     : integer range 0 to PARAM_MAX;     -- second number, 0 = missing
    signal field      : integer range 0 to 2;             -- number being read (2 = too many, ignored)
    signal ignore     : boolean;                          -- sequence we do not understand

    signal clear_next : integer range 0 to SCREEN - 1;    -- the next cell to clear
    signal clear_left : integer range 0 to SCREEN;        -- how many are left
    signal cursor     : integer range 0 to SCREEN - 1;    -- the cell of the cursor
    signal column     : integer range 0 to STRIDE - 1;
    signal cols       : integer range 40 to 80;           -- width of a line : 40 or 80
    signal line       : integer range 0 to ROWS - 1;      -- line of the cursor, from the top
    signal base       : integer range 0 to SCREEN - 1;    -- first cell of the line of the cursor
    signal top        : integer range 0 to SCREEN - 1;    -- first cell of the top line

    signal printable  : boolean;

    function next_cell (cell : integer) return integer is
    begin
        if cell = SCREEN - 1 then
            return 0;
        else
            return cell + 1;
        end if;
    end function next_cell;

    function next_row (first : integer) return integer is
    begin
        if first >= SCREEN - STRIDE then
            return 0;
        else
            return first + STRIDE;
        end if;
    end function next_row;

begin

    -- 20H to 7EH is a character, lower case included
    printable <= wdata(6 downto 5) /= "00" and wdata /= DEL;

    cols <= 80 when wide = '1' else 40;

    busy <= '1' when state = CLEARING else '0';

    -- the character RAM : clearing has priority, else the character at the cursor
    ram_we   <= '1' when state = CLEARING else
                '1' when wr = '1' and printable else
                '0';
    ram_addr <= std_logic_vector(to_unsigned(clear_next, ADDR_BITS)) when state = CLEARING else
                std_logic_vector(to_unsigned(cursor, ADDR_BITS));
    ram_data <= SPACE when state = CLEARING else wdata;

    cursor_addr <= std_logic_vector(to_unsigned(cursor, ADDR_BITS));
    start_base  <= std_logic_vector(to_unsigned(top, ADDR_BITS));

    process (clock, reset_n)
        variable new_line  : boolean;
        variable next_base : integer range 0 to SCREEN - 1;
        variable code      : integer range 0 to 127;
        variable n1, n2    : integer range 1 to PARAM_MAX;    -- numbers, 1 when missing
        variable move      : boolean;                         -- the escape sequence moves the cursor
        variable new_row   : integer range 0 to ROWS - 1;
        variable new_col   : integer range 0 to STRIDE - 1;
        variable new_base  : integer range 0 to 2 * SCREEN;
        variable offset    : integer range 0 to SCREEN - 1;   -- cells from the top of the screen to the cursor
        variable erase     : boolean;
        variable erase_at  : integer range 0 to SCREEN - 1;
        variable erase_len : integer range 1 to SCREEN;
    begin
        if reset_n = '0' then
            state      <= CLEARING;                       -- the screen is cleared first
            clear_next <= 0;
            clear_left <= SCREEN;
            cursor     <= 0;
            column     <= 0;
            line       <= 0;
            base       <= 0;
            top        <= 0;
            parse      <= NORMAL;
            param1     <= 0;
            param2     <= 0;
            field      <= 0;
            ignore     <= false;

        elsif rising_edge(clock) then
            new_line := false;

            if clear_n = '0' or (wr = '1' and wdata = FORM_FEED and state = READY) then
                -- the whole screen again, the cursor goes home
                state      <= CLEARING;
                clear_next <= 0;
                clear_left <= SCREEN;
                cursor     <= 0;
                column     <= 0;
                line       <= 0;
                base       <= 0;
                top        <= 0;
                parse      <= NORMAL;

            elsif state = CLEARING then
                clear_next <= next_cell(clear_next);
                clear_left <= clear_left - 1;
                if clear_left = 1 then
                    state <= READY;
                end if;

            elsif wr = '1' then
                code := to_integer(unsigned(wdata));

                if wdata = ESC then
                    -- (re)start a sequence
                    parse <= GOT_ESC;

                elsif parse = NORMAL or wdata(6 downto 5) = "00" then
                    -- a character, or a control character that stops a sequence
                    parse <= NORMAL;
                    if wdata = CR then
                        new_line := true;
                    elsif wdata = BACKSPACE then
                        if column > 0 then                -- never before the start of the line
                            cursor <= cursor - 1;
                            column <= column - 1;
                        end if;
                    elsif printable then
                        cursor <= next_cell(cursor);      -- the character itself goes to the RAM above
                        if column >= cols - 1 then                       -- >= : the mode may have changed
                            new_line := true;
                        else
                            column <= column + 1;
                        end if;
                    end if;

                elsif parse = GOT_ESC then
                    -- only ESC [ is understood
                    if wdata = BRACKET then
                        parse  <= IN_CSI;
                        param1 <= 0;
                        param2 <= 0;
                        field  <= 0;
                        ignore <= false;
                    else
                        parse <= NORMAL;
                    end if;

                else
                    -- inside ESC [ ...
                    if code >= 16#30# and code <= 16#39# then           -- a digit
                        if field = 0 then
                            if param1 * 10 + (code - 16#30#) > PARAM_MAX then
                                param1 <= PARAM_MAX;
                            else
                                param1 <= param1 * 10 + (code - 16#30#);
                            end if;
                        elsif field = 1 then
                            if param2 * 10 + (code - 16#30#) > PARAM_MAX then
                                param2 <= PARAM_MAX;
                            else
                                param2 <= param2 * 10 + (code - 16#30#);
                            end if;
                        end if;
                    elsif code = 16#3B# then                            -- ;
                        if field < 2 then
                            field <= field + 1;
                        end if;
                    elsif code >= 16#20# and code <= 16#3F# then        -- : < = > ? and intermediates
                        ignore <= true;
                    elsif code >= 16#40# and code <= 16#7E# then        -- the final character
                        parse <= NORMAL;

                        if param1 = 0 then n1 := 1; else n1 := param1; end if;
                        if param2 = 0 then n2 := 1; else n2 := param2; end if;
                        offset    := STRIDE * line + column;
                        move      := false;
                        erase     := false;
                        new_row   := line;
                        new_col   := column;
                        erase_at  := cursor;
                        erase_len := 1;

                        if not ignore and field < 2 then
                            case code is
                                when 16#41# =>                          -- A : up
                                    move := true;
                                    if line >= n1 then new_row := line - n1; else new_row := 0; end if;
                                when 16#42# =>                          -- B : down
                                    move := true;
                                    if line + n1 <= ROWS - 1 then new_row := line + n1; else new_row := ROWS - 1; end if;
                                when 16#43# =>                          -- C : right
                                    move := true;
                                    if column + n1 <= cols - 1 then new_col := column + n1; else new_col := cols - 1; end if;
                                when 16#44# =>                          -- D : left
                                    move := true;
                                    if column >= n1 then new_col := column - n1; else new_col := 0; end if;
                                when 16#48# | 16#66# =>                 -- H or f : row ; column
                                    move := true;
                                    if n1 <= ROWS    then new_row := n1 - 1; else new_row := ROWS - 1;    end if;
                                    if n2 <= cols then new_col := n2 - 1; else new_col := cols - 1; end if;
                                when 16#4A# =>                          -- J : erase in the screen
                                    if param1 = 0 then
                                        erase := true;  erase_at := cursor;  erase_len := SCREEN - offset;
                                    elsif param1 = 1 then
                                        erase := true;  erase_at := top;     erase_len := offset + 1;
                                    elsif param1 = 2 then
                                        erase := true;  erase_at := top;     erase_len := SCREEN;
                                    end if;
                                when 16#4B# =>                          -- K : erase in the line
                                    if param1 = 0 then
                                        erase := true;  erase_at := cursor;  erase_len := STRIDE - column;     -- up to the end of the stride
                                    elsif param1 = 1 then
                                        erase := true;  erase_at := base;    erase_len := column + 1;
                                    elsif param1 = 2 then
                                        erase := true;  erase_at := base;    erase_len := STRIDE;
                                    end if;
                                when others =>
                                    null;                               -- unknown : ignored
                            end case;
                        end if;

                        if move then
                            -- cell of the first column of the new row, in the ring
                            new_base := top + STRIDE * new_row;
                            if new_base >= SCREEN then
                                new_base := new_base - SCREEN;
                            end if;
                            line   <= new_row;
                            column <= new_col;
                            base   <= new_base;
                            cursor <= new_base + new_col;
                        end if;

                        if erase then
                            clear_next <= erase_at;
                            clear_left <= erase_len;
                            state      <= CLEARING;
                        end if;
                    end if;
                end if;
            end if;

            if new_line then
                next_base := next_row(base);
                base   <= next_base;
                cursor <= next_base;
                column <= 0;
                if line < ROWS - 1 then
                    line <= line + 1;
                else
                    -- the last line : the top line goes to the bottom, cleared
                    top        <= next_row(top);
                    clear_next <= next_base;
                    clear_left <= STRIDE;
                    state      <= CLEARING;
                end if;
            end if;
        end if;
    end process;

end architecture rtl;

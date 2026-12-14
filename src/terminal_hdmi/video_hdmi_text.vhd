--------------------------------------------------------------------------------
--  video_hdmi_text.vhd : 640 x 480 @ 60 Hz text screen, 80 x 30 cells of 8 x 16
--
--  Pixel clock 25.2 MHz (800 x 525 x 60 Hz), hsync and vsync active low (DVI).
--  The screen is 80 x 30 cells = exactly 640 x 480 dots.
--  wide = '0' : 40 columns, each dot is two pixels wide (the same cells, the
--  cells of a line are STRIDE apart in the text RAM in both modes).
--  wide is read at the start of a frame.
--
--  The text RAM is a ring of ROWS lines of STRIDE cells (see text_terminal) : the
--  top line of the screen starts at start_base, and the next line is STRIDE
--  cells further, back to 0 after the last one.
--
--  The cursor is the cell cursor_addr, shown in inverse video, blinking.
--
--  Pipeline : the character of the next cell is fetched while the 8 dots of the
--  current one are shown.  "step" is one pixel (80 columns) or two pixels (40) ;
--  dot counts the steps of a cell and fcol is the cell being fetched :
--      step 0      the RAM address is cell(fcol) = line_base + fcol
--      step 1      the character comes out of the RAM
--      step 2      the 8 dots of the line of the character come out of the font ROM
--      step 7      (end) the 8 dots go into the shifter, fcol + 1
--  so the cell is shown 8 steps after its fetch started : the picture starts
--  lead = 8 pixels (80 columns) or 16 pixels (40 columns) after the start of
--  the line.
--  All the outputs are registered together (one clock of delay).
--------------------------------------------------------------------------------
library ieee;
    use ieee.std_logic_1164.all;
    use ieee.numeric_std.all;

entity video_hdmi_text is
    generic (
        ROWS      : positive := 30;
        STRIDE    : positive := 80;
        ADDR_BITS : positive := 12;
        FOREGROUND: std_logic_vector(23 downto 0) := x"50FF90";   -- light green, R G B
        BACKGROUND: std_logic_vector(23 downto 0) := x"001008"
    );
    port (
        pixel_clk   : in  std_logic;
        reset_n     : in  std_logic;

        wide        : in  std_logic;                              -- '1' = 80 columns, '0' = 40

        ram_addr    : out std_logic_vector(ADDR_BITS - 1 downto 0);
        ram_data    : in  std_logic_vector(6 downto 0);           -- one clock after ram_addr
        start_base  : in  std_logic_vector(ADDR_BITS - 1 downto 0);
        cursor_addr : in  std_logic_vector(ADDR_BITS - 1 downto 0);

        red         : out std_logic_vector(7 downto 0);
        green       : out std_logic_vector(7 downto 0);
        blue        : out std_logic_vector(7 downto 0);
        de          : out std_logic;
        hsync       : out std_logic;
        vsync       : out std_logic
    );
end entity video_hdmi_text;

architecture rtl of video_hdmi_text is

    constant SCREEN    : integer := STRIDE * ROWS;

    constant H_ACTIVE  : integer := 640;
    constant H_FRONT   : integer := 16;
    constant H_SYNC    : integer := 96;
    constant H_TOTAL   : integer := 800;
    constant V_ACTIVE  : integer := 480;
    constant V_FRONT   : integer := 10;
    constant V_SYNC    : integer := 2;
    constant V_TOTAL   : integer := 525;

    signal hcount      : integer range 0 to H_TOTAL - 1 := 0;
    signal vcount      : integer range 0 to V_TOTAL - 1 := 0;
    signal wide_frame  : std_logic := '1';                 -- wide, taken at the start of a frame
    signal step        : std_logic;                        -- '1' on the clock that ends a step

    signal dot         : integer range 0 to 7 := 0;
    signal fcol        : integer range 0 to STRIDE - 1 := 0;
    signal fline       : unsigned(3 downto 0) := (others => '0');   -- line in the cell
    signal line_base   : integer range 0 to SCREEN - 1 := 0;
    signal cell        : integer range 0 to SCREEN - 1;

    signal font_addr   : std_logic_vector(10 downto 0);
    signal font_q      : std_logic_vector(7 downto 0);

    signal shifter     : std_logic_vector(7 downto 0) := (others => '0');
    signal inverse     : std_logic := '0';
    signal cursor_here : std_logic;
    signal frame_count : unsigned(5 downto 0) := (others => '0');

begin

    -- the cell being fetched : never wraps, line_base <= (ROWS - 1) * STRIDE and fcol < STRIDE
    cell     <= line_base + fcol;
    ram_addr <= std_logic_vector(to_unsigned(cell, ADDR_BITS));

    font_addr   <= ram_data & std_logic_vector(fline);
    cursor_here <= '1' when cell = to_integer(unsigned(cursor_addr)) else '0';

    -- in 40 column mode a step is two clocks : it ends on the odd ones (799 is odd)
    step <= '1' when wide_frame = '1' or (hcount mod 2) = 1 else '0';

    font : entity work.font_rom_8x16
        port map (clock => pixel_clk, address => font_addr, q => font_q);

    process (pixel_clk, reset_n)
        variable lead      : integer range 0 to 16;
        variable inside_h  : boolean;
        variable inside_v  : boolean;
        variable dot_on    : std_logic;
    begin
        if reset_n = '0' then
            hcount      <= 0;
            vcount      <= 0;
            wide_frame  <= '1';
            dot         <= 0;
            fcol        <= 0;
            fline       <= (others => '0');
            line_base   <= 0;
            shifter     <= (others => '0');
            inverse     <= '0';
            frame_count <= (others => '0');
            red         <= (others => '0');
            green       <= (others => '0');
            blue        <= (others => '0');
            de          <= '0';
            hsync       <= '1';
            vsync       <= '1';

        elsif rising_edge(pixel_clk) then

            ------------------------------------------------------------------
            --  line and frame counters
            ------------------------------------------------------------------
            if hcount = H_TOTAL - 1 then
                hcount <= 0;
                if vcount = V_TOTAL - 1 then
                    vcount      <= 0;
                    line_base   <= to_integer(unsigned(start_base));
                    fline       <= (others => '0');
                    wide_frame  <= wide;
                    frame_count <= frame_count + 1;
                else
                    vcount <= vcount + 1;
                    if fline = 15 then
                        fline <= (others => '0');
                        if line_base >= SCREEN - STRIDE then
                            line_base <= 0;
                        else
                            line_base <= line_base + STRIDE;
                        end if;
                    else
                        fline <= fline + 1;
                    end if;
                end if;
            else
                hcount <= hcount + 1;
            end if;

            ------------------------------------------------------------------
            --  the character pipeline, one move per step
            ------------------------------------------------------------------
            if hcount = H_TOTAL - 1 then
                dot  <= 0;                                 -- a new line starts at step 0 of cell 0
                fcol <= 0;
            elsif step = '1' then
                if dot = 7 then
                    dot       <= 0;
                    shifter   <= font_q;
                    inverse   <= cursor_here and frame_count(4);   -- blinks about twice a second
                    if fcol < STRIDE - 1 then
                        fcol <= fcol + 1;
                    end if;
                else
                    dot     <= dot + 1;
                    shifter <= shifter(6 downto 0) & '0';
                end if;
            end if;

            ------------------------------------------------------------------
            --  the outputs
            ------------------------------------------------------------------
            if wide_frame = '1' then
                lead := 8;
            else
                lead := 16;
            end if;

            inside_h := hcount >= lead and hcount < lead + H_ACTIVE;
            inside_v := vcount < V_ACTIVE;

            dot_on := shifter(7) xor inverse;

            if inside_h and inside_v then
                de <= '1';
                if dot_on = '1' then
                    red <= FOREGROUND(23 downto 16);  green <= FOREGROUND(15 downto 8);  blue <= FOREGROUND(7 downto 0);
                else
                    red <= BACKGROUND(23 downto 16);  green <= BACKGROUND(15 downto 8);  blue <= BACKGROUND(7 downto 0);
                end if;
            else
                de    <= '0';
                red   <= (others => '0');
                green <= (others => '0');
                blue  <= (others => '0');
            end if;

            if hcount >= lead + H_ACTIVE + H_FRONT and hcount < lead + H_ACTIVE + H_FRONT + H_SYNC then
                hsync <= '0';
            else
                hsync <= '1';
            end if;

            if vcount >= V_ACTIVE + V_FRONT and vcount < V_ACTIVE + V_FRONT + V_SYNC then
                vsync <= '0';
            else
                vsync <= '1';
            end if;
        end if;
    end process;

end architecture rtl;
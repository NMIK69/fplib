library ieee ;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.std_logic_misc.all;

-- c = a * b

entity fpmul is
port (
	i_clk : in std_logic;

	i_valid : in std_logic;
	i_a : in std_logic_vector(31 downto 0);
	i_b : in std_logic_vector(31 downto 0);

	o_c : out std_logic_vector(31 downto 0);
	o_valid : out std_logic
);
end entity;


architecture rtl of fpmul is

	constant BIAS : integer := (2**7)-1;
	constant FP_NAN  : std_logic_vector(31 downto 0) := "11111111110000000000000000000000";
	constant FP_INF  : std_logic_vector(30 downto 0) := "1111111100000000000000000000000";
	constant FP_ZERO : std_logic_vector(30 downto 0) := "0000000000000000000000000000000";

	-- unpacked values
	-- {
	signal w_ea, w_eb : std_logic_vector(7 downto 0);
	signal w_ma, w_mb : std_logic_vector(22 downto 0);
	signal w_sa, w_sb : std_logic;

	signal w_dna, w_dnb : std_logic;
	signal r_man, r_mbn : unsigned(23 downto 0);
	signal r_ean, r_ebn : unsigned(8 downto 0);

	signal r_nana, r_nanb, r_infa, r_infb, r_zeroa, r_zerob : std_logic_vector(5 downto 0) := (others => '0');
	signal w_nana, w_nanb, w_infa, w_infb, w_zeroa, w_zerob : std_logic;
	-- }

	-- c's mantiassa product, exponent calculation, sign calculation
	-- {
	signal r_mc : unsigned(47 downto 0);
	signal r_ec : unsigned(9 downto 0);
	signal r_sc : std_logic;
	-- }

	-- c's mantissa and exponent adjustments + rounding  
	-- {
	-- adj0: mantissa overflow after mul
	signal r_ec_adj0: unsigned(9 downto 0);
	signal r_mc_adj0: unsigned(47 downto 0);

	-- adj1: if mantissa needs to be left shifted
	signal r_ec_adj1: unsigned(9 downto 0);
	signal r_mc_adj1: unsigned(47 downto 0);
	signal w_lshift : unsigned(9 downto 0);

	-- adj2: if result is a denormal
	signal r_ec_adj2: unsigned(9 downto 0);
	signal r_mc_adj2: unsigned(47 downto 0);
	signal w_dnc_rshift : signed(9 downto 0);

	-- adj3: rounding
	signal r_mc_adj3: unsigned(22 downto 0);
	signal r_ec_adj3: unsigned(9 downto 0);
	signal w_sticky, w_guard, w_round : std_logic;
	signal w_roundup : std_logic;
	signal w_mcof : std_logic;
	-- }

	signal r_valid_shreg : std_logic_vector(6 downto 0) := (others => '0');

begin
	-- 0.0 unpacked values
	-- {
	w_ea <= i_a(30 downto 23);
	w_eb <= i_b(30 downto 23);
	w_ma <= i_a(22 downto 0);
	w_mb <= i_b(22 downto 0);
	w_sa <= i_a(31);
	w_sb <= i_b(31);
	-- }

	-- 0.1. special cases
	-- {
	w_nana <= '1' when ((and w_ea = '1') and (or w_ma = '1')) else '0';
	w_nanb <= '1' when ((and w_eb = '1') and (or w_mb = '1')) else '0';

	w_infa <= '1' when ((and w_ea = '1') and (or w_ma = '0')) else '0';
	w_infb <= '1' when ((and w_eb = '1') and (or w_mb = '0')) else '0';

	w_zeroa <= '1' when ((or w_ea = '0') and (or w_ma = '0')) else '0';
	w_zerob <= '1' when ((or w_eb = '0') and (or w_mb = '0')) else '0';

	process(i_clk) begin
	if(rising_edge(i_clk)) then
		r_nana <= r_nana(4 downto 0) & w_nana;
		r_nanb <= r_nanb(4 downto 0) & w_nanb;

		r_infa <= r_infa(4 downto 0) & w_infa;
		r_infb <= r_infb(4 downto 0) & w_infb;

		r_zeroa <= r_zeroa(4 downto 0) & w_zeroa;
		r_zerob <= r_zerob(4 downto 0) & w_zerob;
	end if;
	end process;
	-- }

	-- 1. check for denormalized numbers and format accordingly, also calculate sign.
	-- {
	w_dna <= '1' when (or w_ea = '0') else '0';
	w_dnb <= '1' when (or w_eb = '0') else '0';

	process(i_clk) begin
	if(rising_edge(i_clk)) then
		-- if denormalized, exponent is one.
		if(w_dna = '1') then
			r_ean <= to_unsigned(1, r_ean'length); 
		else
			r_ean <= unsigned("0" & w_ea);
		end if;
		if(w_dnb = '1') then
			r_ebn <= to_unsigned(1, r_ean'length); 
		else
			r_ebn <= unsigned("0" & w_eb);
		end if;

		-- if normalized add implicit one, else add a zero bit.
		r_man <= unsigned((not w_dna) & w_ma);
		r_mbn <= unsigned((not w_dnb) & w_mb);

		r_sc <= w_sa xor w_sb;
	end if;
	end process;
	-- }

	-- 2. add exponents and multiply mantissas
	-- {
	process(i_clk) begin
	if(rising_edge(i_clk)) then
		r_ec <= resize(r_ean, 10) + resize(r_ebn, 10) - to_unsigned(BIAS, 10);
		r_mc <= r_man * r_mbn; 
	end if;
	end process;
	-- }

	-- 3. mantissa overlfow adjustment
	-- {
	process(i_clk) begin
	if(rising_edge(i_clk)) then
		if(r_mc(47) = '1') then
			r_ec_adj0 <= r_ec + 1;
			r_mc_adj0 <= r_mc(47 downto 0);
		else
			r_ec_adj0 <= r_ec;
			r_mc_adj0 <= r_mc(46 downto 0) & "0";
		end if;
	end if;
	end process;
	-- }

	-- 3. shift leading 1 bit into position if not already, and adjust exponent.
	process(i_clk) begin
	if(rising_edge(i_clk)) then
		r_ec_adj1 <= r_ec_adj0 - w_lshift;
		r_mc_adj1 <= shift_left(r_mc_adj0, to_integer(w_lshift));
	end if;
	end process;

	
	-- 4. denormal result? shift right?
	-- {
	-- right shift if result is denormal
	w_dnc_rshift <= to_signed(1, r_ec_adj1'length) - signed(r_ec_adj1);
	process(i_clk) begin
	if(rising_edge(i_clk)) then
		-- is denormal ?
		if(signed(r_ec_adj1) <= to_signed(0, r_ec_adj1'length)) then
			-- is result zero?
			if(unsigned(w_dnc_rshift) < to_unsigned(48, w_dnc_rshift'length)) then
				r_mc_adj2 <= shift_right(r_mc_adj1, to_integer(w_dnc_rshift)); 
			else
				r_mc_adj2 <= (others => '0');
			end if;

			r_ec_adj2 <= (others => '0');
		else
			r_ec_adj2 <= r_ec_adj1;
			r_mc_adj2 <= r_mc_adj1;
		end if;
	end if;
	end process;
	-- }

	-- 5. rounding
	-- {
	w_guard <= r_mc_adj2(23);
	w_round <= r_mc_adj2(22);
	w_sticky <= '1' when (or r_mc_adj2(21 downto 0) = '1') else '0';
	-- does c's mantissa overflow on round-up?
	w_mcof <= '1' when (and r_mc_adj2(46 downto 24) = '1') else '0';
	w_roundup <= '1' when (w_guard='1' and (w_round='1' or w_sticky='1' or r_mc_adj2(24)='1')) else '0';

	process(i_clk) begin
	if(rising_edge(i_clk)) then
		if(w_roundup = '1') then
			r_mc_adj3 <= r_mc_adj2(46 downto 24) + to_unsigned(1, 22);	
			if(w_mcof = '1') then
				r_ec_adj3 <= r_ec_adj2 + to_unsigned(1, r_ec_adj2'length);
			else
				r_ec_adj3 <= r_ec_adj2;
			end if;
		else
			r_mc_adj3 <= r_mc_adj2(46 downto 24);
			r_ec_adj3 <= r_ec_adj2;
        	end if;
	end if;
	end process;
	-- }

	-- 6. build result.
	-- {
	process(i_clk) begin
	if(rising_edge(i_clk)) then
		if(w_nana = '1' or w_nanb = '1') then
			o_c <= FP_NAN;
		elsif(w_infa = '1') then
			if(w_zerob = '1') then
				o_c <= FP_NAN;
			else
				o_c <= r_sc & FP_INF;
			end if;
		elsif(w_infb = '1') then
			if(w_zeroa = '1') then
				o_c <= FP_NAN;
			else
				o_c <= r_sc & FP_INF;
			end if;
		elsif(w_zeroa = '1' or w_zerob = '1') then
			o_c <= r_sc & FP_ZERO;
		elsif(r_ec_adj3 >= to_unsigned(255, r_ec_adj3'length)) then
			o_c <= r_sc & FP_INF;
		else
			o_c(31) <= r_sc;
			o_c(30 downto 23) <= std_logic_vector(r_ec_adj3(7 downto 0));
			o_c(22 downto 0) <= std_logic_vector(r_mc_adj3);
		end if;
	end if;
	end process;
	-- }

	-- valid in to out shreg
	-- {
	o_valid <= r_valid_shreg(6);
	process(i_clk) begin
	if(rising_edge(i_clk)) then
		r_valid_shreg <= r_valid_shreg(5 downto 0) & i_valid;
	end if;
	end process;
	-- }

	-- LZC
	-- {
	w_lshift <= 
	"0000000000" when r_mc_adj0(47) = '1' else
	"0000000001" when r_mc_adj0(47 downto 46) = "01" else
	"0000000010" when r_mc_adj0(47 downto 45) = "001" else
	"0000000011" when r_mc_adj0(47 downto 44) = "0001" else
	"0000000100" when r_mc_adj0(47 downto 43) = "00001" else
	"0000000101" when r_mc_adj0(47 downto 42) = "000001" else
	"0000000110" when r_mc_adj0(47 downto 41) = "0000001" else
	"0000000111" when r_mc_adj0(47 downto 40) = "00000001" else
	"0000001000" when r_mc_adj0(47 downto 39) = "000000001" else
	"0000001001" when r_mc_adj0(47 downto 38) = "0000000001" else
	"0000001010" when r_mc_adj0(47 downto 37) = "00000000001" else
	"0000001011" when r_mc_adj0(47 downto 36) = "000000000001" else
	"0000001100" when r_mc_adj0(47 downto 35) = "0000000000001" else
	"0000001101" when r_mc_adj0(47 downto 34) = "00000000000001" else
	"0000001110" when r_mc_adj0(47 downto 33) = "000000000000001" else
	"0000001111" when r_mc_adj0(47 downto 32) = "0000000000000001" else
	"0000010000" when r_mc_adj0(47 downto 31) = "00000000000000001" else
	"0000010001" when r_mc_adj0(47 downto 30) = "000000000000000001" else
	"0000010010" when r_mc_adj0(47 downto 29) = "0000000000000000001" else
	"0000010011" when r_mc_adj0(47 downto 28) = "00000000000000000001" else
	"0000010100" when r_mc_adj0(47 downto 27) = "000000000000000000001" else
	"0000010101" when r_mc_adj0(47 downto 26) = "0000000000000000000001" else
	"0000010110" when r_mc_adj0(47 downto 25) = "00000000000000000000001" else
	"0000010111" when r_mc_adj0(47 downto 24) = "000000000000000000000001" else
	"0000011000" when r_mc_adj0(47 downto 23) = "0000000000000000000000001" else
	"0000011001" when r_mc_adj0(47 downto 22) = "00000000000000000000000001" else
	"0000011010" when r_mc_adj0(47 downto 21) = "000000000000000000000000001" else
	"0000011011" when r_mc_adj0(47 downto 20) = "0000000000000000000000000001" else
	"0000011100" when r_mc_adj0(47 downto 19) = "00000000000000000000000000001" else
	"0000011101" when r_mc_adj0(47 downto 18) = "000000000000000000000000000001" else
	"0000011110" when r_mc_adj0(47 downto 17) = "0000000000000000000000000000001" else
	"0000011111" when r_mc_adj0(47 downto 16) = "00000000000000000000000000000001" else
	"0000100000" when r_mc_adj0(47 downto 15) = "000000000000000000000000000000001" else
	"0000100001" when r_mc_adj0(47 downto 14) = "0000000000000000000000000000000001" else
	"0000100010" when r_mc_adj0(47 downto 13) = "00000000000000000000000000000000001" else
	"0000100011" when r_mc_adj0(47 downto 12) = "000000000000000000000000000000000001" else
	"0000100100" when r_mc_adj0(47 downto 11) = "0000000000000000000000000000000000001" else
	"0000100101" when r_mc_adj0(47 downto 10) = "00000000000000000000000000000000000001" else
	"0000100110" when r_mc_adj0(47 downto 9) =  "000000000000000000000000000000000000001" else
	"0000100111" when r_mc_adj0(47 downto 8) =  "0000000000000000000000000000000000000001" else
	"0000101000" when r_mc_adj0(47 downto 7) =  "00000000000000000000000000000000000000001" else
	"0000101001" when r_mc_adj0(47 downto 6) =  "000000000000000000000000000000000000000001" else
	"0000101010" when r_mc_adj0(47 downto 5) =  "0000000000000000000000000000000000000000001" else
	"0000101011" when r_mc_adj0(47 downto 4) =  "00000000000000000000000000000000000000000001" else
	"0000101100" when r_mc_adj0(47 downto 3) =  "000000000000000000000000000000000000000000001" else
	"0000101101" when r_mc_adj0(47 downto 2) =  "0000000000000000000000000000000000000000000001" else
	"0000101110" when r_mc_adj0(47 downto 1) =  "00000000000000000000000000000000000000000000001" else
	"0000101110";
	-- }

end architecture;

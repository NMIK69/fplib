`timescale 1 ns / 1 ps
`default_nettype none

int DEBUG=0;
int SCB_INFO=1;

interface c_intf
	#(parameter DW=32
	)(input bit clk);

		logic i_valid;
		logic o_valid;
		logic [(DW-1):0]i_a;
		logic [(DW-1):0]i_b;
		logic [(DW-1):0]o_c;
endinterface
	
class c_stim;
	rand int unsigned Ma;
	rand int unsigned Mb;
	rand int L;
	rand int U;
	shortreal a;
	shortreal b;
	shortreal c;

	int unsigned ha, hb, hc;

	function void float_rand();
		a = real'(L) + (real'(U)-real'(L))*(real'(Ma)/32'hffffffff);
		b = real'(L) + (real'(U)-real'(L))*(real'(Mb)/32'hffffffff);
		c = a * b;
	endfunction

	function void print(input string msg);
		if(DEBUG)
			$display({msg, "T=%0d | [%f--%h] [%f--%h] [%f--%h]"}, $time, a, ha, b, hb, c, hc);
	endfunction

endclass

class c_gen;
	c_stim stim;
	mailbox gen_to_drv;
	event gen_done;

	int fd;

	function new(mailbox g2d);
		this.gen_to_drv = g2d;
	endfunction

	task run(input int cnt);
		fd = $fopen ("mul_stim.txt", "r");
		if(fd == 0) $display("[*] Error opening stim file.");
		else begin
			repeat(cnt) begin
				c_stim cp = new stim;
				$fscanf(fd, "%h %h %h\n", cp.ha, cp.hb, cp.hc);
				cp.a = $bitstoshortreal(cp.ha);
				cp.b = $bitstoshortreal(cp.hb);
				cp.c = $bitstoshortreal(cp.hc);
				gen_to_drv.put(cp);
				cp.print("[GEN] ");
			end
		end
		$fclose(fd);
		->gen_done;
		if(DEBUG)
			$display("[GEN] Gen Done");
	endtask
endclass

class c_drv;
	virtual c_intf vintf;
	mailbox gen_to_drv;
	int drv_cnt;
	c_stim stim;
	int init_done;

	function new(virtual c_intf intf, mailbox gen_to_drv);
		this.vintf = intf;
		this.gen_to_drv = gen_to_drv;
	endfunction

	task init();
		vintf.i_valid <= 1'b0;
		vintf.i_a <= 0;
		vintf.i_b <= 0;

		repeat(3) @(posedge vintf.clk);

		init_done = 1;
	endtask

	task run();
		drv_cnt = 0;
		forever begin
			gen_to_drv.get(stim);
			stim.print("[DRV] stim received: ");

			/* wait for hs_delay clock cycles and then assert valid */
			@(posedge vintf.clk)
			vintf.i_a <= stim.ha;
			vintf.i_b <= stim.hb;
			vintf.i_valid <= 1'b1;

			@(posedge vintf.clk)
			vintf.i_valid <= 1'b0;

			repeat(20) @(posedge vintf.clk);

			drv_cnt = drv_cnt + 1;
		end
	endtask
endclass

class c_res;
	bit [31:0]a;
	bit [31:0]b;
	bit [31:0]c;
	bit [31:0]true_c;

	function void print(input string msg);
		if(DEBUG)
			$display({msg, "T=%0d | %h, %h, %h"}, $time, a, b, c);
	endfunction

endclass
		

class c_mon;
	virtual c_intf vintf;
	int cnt;
	c_res res;
	mailbox mon_to_scb;
	int fd;
	c_res q[$];
	int unsigned a, b;

	function new(virtual c_intf vintf, mailbox m2s);
		this.vintf = vintf;
		this.mon_to_scb = m2s;
	endfunction

	task run();
		cnt = 0; 
		fd = $fopen ("../../../../../mul_stim.txt", "r");
		if(fd == 0) $display("[*] Error opening stim file");
		forever begin
			@(posedge vintf.clk);
			if(vintf.i_valid == 1'b1) begin
			   	res = new();
				res.a = vintf.i_a;
				res.b = vintf.i_b;
				q.push_back(res);
			end

			if(vintf.o_valid == 1'b1) begin
				c_res tmp = q.pop_front();
				tmp.c = vintf.o_c;
				$fscanf(fd, "%h %h %h\n", a, b, tmp.true_c);
				//tmp.print("At o_valid=1: ");
				mon_to_scb.put(tmp);
			end
		end
		$fclose(fd);
	endtask
endclass

function bit is_nan(input bit [31:0]n);
	if(n[30:23] == 8'hff && n[22:0] != 0) begin
		return 1'b1;
	end else begin
		return 1'b0;
	end
endfunction

class c_scb;
	mailbox mon_to_scb;
	c_res res;
	int total_cnt;
	int pass_cnt;

	function new(mailbox m2s);
		this.mon_to_scb = m2s;
	endfunction

	task run();
		total_cnt = 0;
		pass_cnt = 0;
		forever begin
			mon_to_scb.get(res);

			if(is_nan(res.true_c)) begin
				if(!is_nan(res.c)) begin
					if(SCB_INFO) $display("[SCB] %0d | ERROR: Res:%h vs. True:%h", $time, res.c, res.true_c);
				end else begin
					pass_cnt = pass_cnt + 1;
				end
			end else if(res.c != res.true_c) begin
				if(SCB_INFO) $display("[SCB] %0d | ERROR: Res:%h vs. True:%h", $time, res.c, res.true_c);
			end else begin
				pass_cnt = pass_cnt + 1;
			end

			total_cnt = total_cnt + 1;
		end
	endtask
endclass

class c_env;
	virtual c_intf vintf;

	mailbox g2d;
	mailbox m2s;
	mailbox s2c;

	c_gen gen;
	c_drv drv;

	c_mon mon;
	c_scb scb;

	event gen_done;
	int num_stim;

	function new(virtual c_intf vintf);
		this.vintf = vintf;

		g2d = new();
		m2s = new();
		s2c = new();

		gen = new(g2d);
		drv = new(vintf, g2d);

		mon = new(vintf, m2s);
		scb = new(m2s);
	endfunction

	task init();
		$display("[ENV] Init/Reset");
		fork
			drv.init();
		join_none
		wait(drv.init_done == 1);
	endtask


	task run();
		$display("[ENV] Starting");
		fork
			gen.run(num_stim);
			drv.run();
			mon.run();
			scb.run();
		join_none
		wait(gen.gen_done.triggered);
		wait(scb.total_cnt == num_stim);
		$display("[TEST] PASSED %0d/%0d", scb.pass_cnt, scb.total_cnt);
		$display("[ENV] Finished");
		$finish;
	endtask
endclass

module tb_fpmul;
	reg clk;
	initial clk = 0;

	always #3 clk = ~clk;
	
	c_intf #(.DW(32)) itf (clk);

	fpmul dut (
	    .i_clk(itf.clk),
	    .i_valid(itf.i_valid),
	    .i_a(itf.i_a),
	    .i_b(itf.i_b),
	    .o_c(itf.o_c),
	    .o_valid(itf.o_valid)
	 );

	//class stim_constr extends c_stim;
	//	constraint lower {L == 0;}
	//	constraint upper {U == 1;}

	//	function new();
	//		super.new();
	//	endfunction
	//endclass

	stim_constr tc = new();
	c_env env;
	initial begin
		//$dumpfile("trace.vcd");
		//$dumpvars(0);
		env = new(itf);
		env.init();
		env.num_stim = 10000;
		env.gen.stim = tc;
		env.run();
	end
endmodule

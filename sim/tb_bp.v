`timescale 1ns/1ps
`default_nettype none

module tb_bp;
    reg clk = 0;
    always #4 clk = ~clk; // 125 MHz
    reg [3:0] sw  = 4'd0;
    reg [2:0] btn = 3'd0;
    wire [3:0] led;

    bp_top dut (
        .sysclk(clk), .sw(sw), .btn(btn), .led(led)
    );

    function [7:0] crc8_step;
        input [7:0] crc, val;
        reg [7:0] c;
        integer i;
        begin
            c = crc ^ val;
            for (i = 0; i < 8; i = i + 1)
                c = c[7] ? ((c << 1) ^ 8'h07) : (c << 1);
            crc8_step = c;
        end
    endfunction

    function [63:0] make_req;
        input        we;
        input [6:0]  addr;
        input [7:0]  seq;
        input [31:0] wdata;
        reg [7:0] b0, c;
        begin
            b0 = {we, addr};
            c = crc8_step(8'h00, b0);
            c = crc8_step(c, seq);
            c = crc8_step(c, wdata[31:24]);
            c = crc8_step(c, wdata[23:16]);
            c = crc8_step(c, wdata[15:8]);
            c = crc8_step(c, wdata[7:0]);
            make_req = {b0, seq, c, 8'hA5, wdata};
        end
    endfunction

    task jtag_scan64;
        input  [63:0] tx_word;
        output [63:0] rx_word;
        integer k;
        begin
            tb_jtag_drv.bscan_sel = 1;
            tb_jtag_drv.bscan_runtest = 0;
            tb_jtag_drv.bscan_capture = 1;
            tb_jtag_drv.bscan_shift   = 0;
            tb_jtag_drv.bscan_update  = 0;
            #83; tb_jtag_drv.bscan_tck = 1; #83; tb_jtag_drv.bscan_tck = 0;
            tb_jtag_drv.bscan_capture = 0;
            tb_jtag_drv.bscan_shift   = 1;
            rx_word = 64'd0;
            for (k = 0; k < 64; k = k + 1) begin
                rx_word[k] = tb_jtag_drv.bscan_tdo;
                tb_jtag_drv.bscan_tdi = tx_word[k];
                #83; tb_jtag_drv.bscan_tck = 1; #83; tb_jtag_drv.bscan_tck = 0;
            end
            tb_jtag_drv.bscan_shift = 0;
            #83; tb_jtag_drv.bscan_tck = 1; #83; tb_jtag_drv.bscan_tck = 0;
            tb_jtag_drv.bscan_update = 1;
            #83; tb_jtag_drv.bscan_tck = 1; #83; tb_jtag_drv.bscan_tck = 0;
            tb_jtag_drv.bscan_update = 0;
            tb_jtag_drv.bscan_runtest = 1;
            #200;
        end
    endtask

    reg [7:0] seq_n = 8'd1;
    task jtag_rw;
        input        we;
        input [6:0]  addr;
        input [31:0] wdata;
        output [31:0] rdata;
        reg [63:0] dummy, rx;
        begin
            jtag_scan64(make_req(we, addr, seq_n, wdata), dummy);
            seq_n = seq_n + 8'd1;
            jtag_scan64(make_req(1'b0, 7'h00, seq_n, 32'd0), rx);
            seq_n = seq_n + 8'd1;
            if (rx[63:56] !== 8'h5A) $fatal(1, "Bad JTAG resp header: %h", rx);
            rdata = rx[31:0];
        end
    endtask

    // Reference check using external vector hex file generated from src/predictors.py
    integer fd, rc, exp_total, exp_meas, exp_st, exp_1b, exp_2b, exp_gs;
    integer cfg_sz, n_ev, n_warm, n_words, wi, cases_run;
    reg [31:0] exp_crc;
    reg [31:0] pack_word;
    reg [31:0] val, m_cnt, s_cnt, b1_cnt, b2_cnt, gs_cnt, c_val, cyc_val;

    initial begin
        cases_run = 0;
        // Wait for power-up BIST (256-cycle table clear + 512 events + fetch/drain)
        repeat (1100) @(posedge clk);

        jtag_rw(1'b0, 7'h00, 32'd0, val);
        if (val !== 32'h5A425031) $fatal(1, "Expected FW_ID 5A425031, got %h", val);
        jtag_rw(1'b0, 7'h0B, 32'd0, val);
        if ((val & 32'h14) !== 32'h14) $fatal(1, "Boot BIST failed, reg 0x0B=%h", val);

        // Run all test cases exported in build/bp_vectors.txt
        fd = $fopen("build/bp_vectors.txt", "r");
        if (fd == 0) $fatal(1, "Missing build/bp_vectors.txt");

        while (!$feof(fd)) begin
            rc = $fscanf(fd, "CASE %d %d %d %d %d %d %d %d %d %x\n",
                         cfg_sz, n_ev, n_warm, exp_total, exp_meas, exp_st, exp_1b, exp_2b, exp_gs, exp_crc);
            if (rc == 10) begin
                n_words = (n_ev + 1) / 2;
                jtag_rw(1'b1, 7'h08, 32'd0, val); // wr_ptr = 0
                for (wi = 0; wi < n_words; wi = wi + 1) begin
                    rc = $fscanf(fd, "%x\n", pack_word);
                    if (rc != 1) $fatal(1, "Truncated vector file word %0d", wi);
                    jtag_rw(1'b1, 7'h09, pack_word, val);
                end
                jtag_rw(1'b1, 7'h0A, ((cfg_sz & 3) << 30) | ((n_warm & 14'h3FFF) << 16) | (n_ev & 16'hFFFF), val);
                jtag_rw(1'b1, 7'h0B, 32'd1, val); // start_bram
                repeat (n_ev + 290) @(posedge clk);

                jtag_rw(1'b0, 7'h0D, 32'd0, m_cnt);
                jtag_rw(1'b0, 7'h0E, 32'd0, s_cnt);
                jtag_rw(1'b0, 7'h0F, 32'd0, b1_cnt);
                jtag_rw(1'b0, 7'h10, 32'd0, b2_cnt);
                jtag_rw(1'b0, 7'h11, 32'd0, gs_cnt);
                jtag_rw(1'b0, 7'h12, 32'd0, c_val);
                jtag_rw(1'b0, 7'h13, 32'd0, cyc_val);
                if (m_cnt !== exp_meas || s_cnt !== exp_st || b1_cnt !== exp_1b ||
                    b2_cnt !== exp_2b || gs_cnt !== exp_gs || c_val !== exp_crc) begin
                    $fatal(1, "Mismatch cfg=%0d ev=%0d warm=%0d: got m=%0d misses=(%0d,%0d,%0d,%0d) crc=%h vs exp m=%0d misses=(%0d,%0d,%0d,%0d) crc=%h",
                           cfg_sz, n_ev, n_warm, m_cnt, s_cnt, b1_cnt, b2_cnt, gs_cnt, c_val,
                           exp_meas, exp_st, exp_1b, exp_2b, exp_gs, exp_crc);
                end
                cases_run = cases_run + 1;
                $display("PASS cfg_entries=%0d events=%0d warm=%0d misses=(%0d,%0d,%0d,%0d) crc=%h cycles=%0d",
                         (1 << (2 + 2*cfg_sz)), n_ev, n_warm, s_cnt, b1_cnt, b2_cnt, gs_cnt, c_val, cyc_val);
            end else begin
                // consume unexpected line
                rc = $fgetc(fd);
            end
        end
        $fclose(fd);
        if (cases_run != 12) $fatal(1, "Expected 12 cases, ran %0d", cases_run);
        $display("ALL BRANCH PREDICTOR HARDWARE RTL CHECKS PASSED (%0d cases)", cases_run);
        $finish;
    end
endmodule
`default_nettype wire

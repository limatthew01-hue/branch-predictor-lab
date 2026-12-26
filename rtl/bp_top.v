`timescale 1ns/1ps
`default_nettype none

// Top-level Zybo Z7-20 branch predictor hardware accelerator & JTAG bench.
// Streams up to 4096 branch events stored as packed pairs in on-chip BRAM
// through all 4 predictors in parallel at 1 branch/clock (125 MHz = 125M pred/s).
module bp_top (
    input  wire       sysclk,
    input  wire [3:0] sw,
    input  wire [2:0] btn,
    output wire [3:0] led
);
    reg [3:0] por_pipe = 4'b1111;
    (* ASYNC_REG = "TRUE" *) reg [3:0] sw_meta  = 4'd0, sw_sync  = 4'd0;
    (* ASYNC_REG = "TRUE" *) reg [2:0] btn_meta = 3'd0, btn_sync = 3'd0;
    reg [25:0] ticks = 26'd0;

    always @(posedge sysclk) begin
        por_pipe <= {por_pipe[2:0], 1'b0};
        sw_meta  <= sw;
        sw_sync  <= sw_meta;
        btn_meta <= btn;
        btn_sync <= btn_meta;
        ticks    <= ticks + 26'd1;
    end
    wire por_rst = |por_pipe;
    wire user_rst = por_rst | btn_sync[0];

    // 2048 x 32-bit trace BRAM = up to 4096 branch events (2 events/word):
    //   even event: [14:1] = pc[15:2], [15] = taken
    //   odd  event: [30:17] = pc[15:2], [31] = taken
    reg [31:0] trace_mem [0:2047];
    reg [10:0] wr_ptr     = 11'd0;
    reg        wr_en_mem  = 1'b0;
    reg [10:0] wr_addr_mem = 11'd0;
    reg [31:0] wr_data_mem = 32'd0;
    reg [10:0] rd_addr_mem = 11'd0;
    reg [31:0] rd_data_mem = 32'd0;

    always @(posedge sysclk) begin
        if (wr_en_mem)
            trace_mem[wr_addr_mem] <= wr_data_mem;
        rd_data_mem <= trace_mem[rd_addr_mem];
    end

    // Run sequencer FSM
    localparam [2:0] R_IDLE  = 3'd0,
                     R_CLR   = 3'd1,
                     R_FETCH = 3'd2,
                     R_FEED  = 3'd3,
                     R_DRAIN = 3'd4,
                     R_DONE  = 3'd5;

    reg [2:0]  r_state       = R_IDLE;
    reg        use_bist_src  = 1'b0;
    reg [1:0]  cfg_size_reg  = 2'd2;       // default 64 entries
    reg [15:0] run_events    = 16'd512;
    reg [13:0] warmup_events = 14'd0;
    reg [15:0] evt_idx       = 16'd0;
    reg        done_flag     = 1'b0;
    reg        boot_bist_ran = 1'b0;
    reg        boot_bist_ok  = 1'b0;
    reg [31:0] hw_run_cycles = 32'd0;

    reg        core_clear    = 1'b0;
    reg        core_valid    = 1'b0;
    reg        core_measure  = 1'b0;
    reg [13:0] core_pc_word  = 14'd0;
    reg        core_taken    = 1'b0;

    wire        core_ready;
    wire [31:0] total_cnt, measured_cnt, miss_st, miss_1b, miss_2b, miss_gs, pred_crc;
    wire [7:0]  ghr;

    bp_core u_core (
        .clk(sysclk),
        .rst(user_rst),
        .clear_req(core_clear),
        .cfg_size(cfg_size_reg),
        .in_valid(core_valid),
        .in_measure(core_measure),
        .in_pc_word(core_pc_word),
        .in_taken(core_taken),
        .ready_for_data(core_ready),
        .total_cnt(total_cnt),
        .measured_cnt(measured_cnt),
        .miss_st(miss_st),
        .miss_1b(miss_1b),
        .miss_2b(miss_2b),
        .miss_gs(miss_gs),
        .pred_crc(pred_crc),
        .ghr(ghr)
    );

    // Built-in boot self-test trace (alternating outcomes on 0x1000: GShare hits after warmup, 1-bit misses all!)
    wire [13:0] bist_pc_word = 14'h0400; // 0x1000 >> 2
    wire        bist_taken   = evt_idx[0];

    // JTAG register interface
    wire        bus_wr_en, bus_rd_en;
    wire [6:0]  bus_addr;
    wire [31:0] bus_wdata;
    reg  [31:0] bus_rdata = 32'd0;

    reg        start_bram_req = 1'b0;
    reg        start_bist_req = 1'b0;
    reg        abort_req      = 1'b0;
    reg [31:0] run_cfg_reg    = 32'h8000_0200; // size=2(64), warmup=0, len=512

    always @(posedge sysclk) begin
        wr_en_mem      <= 1'b0;
        start_bram_req <= 1'b0;
        start_bist_req <= 1'b0;
        abort_req      <= 1'b0;

        if (por_rst) begin
            wr_ptr       <= 11'd0;
            run_cfg_reg  <= 32'h8000_0200;
            bus_rdata    <= 32'd0;
        end else begin
            if (bus_wr_en) begin
                case (bus_addr)
                    7'h08: wr_ptr <= bus_wdata[10:0];
                    7'h09: begin
                        wr_en_mem   <= 1'b1;
                        wr_addr_mem <= wr_ptr;
                        wr_data_mem <= bus_wdata;
                        wr_ptr      <= wr_ptr + 11'd1;
                    end
                    7'h0A: run_cfg_reg <= bus_wdata;
                    7'h0B: begin
                        start_bram_req <= bus_wdata[0];
                        start_bist_req <= bus_wdata[1];
                        abort_req      <= bus_wdata[2];
                    end
                    default: ;
                endcase
            end

            if (bus_rd_en || bus_wr_en) begin
                case (bus_addr)
                    7'h08:   bus_rdata <= {21'd0, wr_ptr};
                    7'h09:   bus_rdata <= rd_data_mem;
                    7'h0A:   bus_rdata <= run_cfg_reg;
                    7'h0B:   bus_rdata <= {27'd0, boot_bist_ok, (r_state != R_IDLE && r_state != R_DONE), done_flag, use_bist_src, sw_sync[0]};
                    7'h0C:   bus_rdata <= total_cnt;
                    7'h0D:   bus_rdata <= measured_cnt;
                    7'h0E:   bus_rdata <= miss_st;
                    7'h0F:   bus_rdata <= miss_1b;
                    7'h10:   bus_rdata <= miss_2b;
                    7'h11:   bus_rdata <= miss_gs;
                    7'h12:   bus_rdata <= pred_crc;
                    7'h13:   bus_rdata <= hw_run_cycles;
                    7'h14:   bus_rdata <= {24'd0, ghr};
                    default: bus_rdata <= 32'd0;
                endcase
            end
        end
    end

    always @(posedge sysclk) begin
        core_clear <= 1'b0;
        core_valid <= 1'b0;

        if (user_rst) begin
            r_state       <= R_IDLE;
            use_bist_src  <= 1'b0;
            cfg_size_reg  <= 2'd2;
            run_events    <= 16'd512;
            warmup_events <= 14'd0;
            evt_idx       <= 16'd0;
            rd_addr_mem   <= 11'd0;
            done_flag     <= 1'b0;
            boot_bist_ran <= 1'b0;
            boot_bist_ok  <= 1'b0;
            hw_run_cycles <= 32'd0;
        end else if (abort_req) begin
            r_state <= R_IDLE;
        end else begin
            if (r_state == R_FEED || r_state == R_DRAIN)
                hw_run_cycles <= hw_run_cycles + 32'd1;

            case (r_state)
                R_IDLE: begin
                    if (!boot_bist_ran || start_bist_req) begin
                        boot_bist_ran <= 1'b1;
                        use_bist_src  <= 1'b1;
                        cfg_size_reg  <= 2'd2;     // 64 entries
                        run_events    <= 16'd512;
                        warmup_events <= 14'd16;
                        core_clear    <= 1'b1;
                        done_flag     <= 1'b0;
                        evt_idx       <= 16'd0;
                        hw_run_cycles <= 32'd0;
                        r_state       <= R_CLR;
                    end else if (start_bram_req) begin
                        use_bist_src  <= 1'b0;
                        cfg_size_reg  <= run_cfg_reg[31:30];
                        warmup_events <= run_cfg_reg[29:16];
                        run_events    <= run_cfg_reg[15:0];
                        core_clear    <= 1'b1;
                        done_flag     <= 1'b0;
                        evt_idx       <= 16'd0;
                        rd_addr_mem   <= 11'd0;
                        hw_run_cycles <= 32'd0;
                        r_state       <= R_CLR;
                    end
                end

                R_CLR: begin
                    if (!core_clear && core_ready) begin
                        if (run_events == 16'd0) begin
                            r_state <= R_DRAIN;
                        end else begin
                            rd_addr_mem <= 11'd0;
                            r_state     <= R_FETCH;
                        end
                    end
                end

                R_FETCH: begin
                    // Wait 1 cycle for trace_mem[0] to land in rd_data_mem; keep rd_addr_mem at 0
                    // so rd_data_mem stays on trace_mem[0] through both event 0 and event 1.
                    r_state <= R_FEED;
                end

                R_FEED: begin
                    core_valid   <= 1'b1;
                    core_measure <= (evt_idx >= {2'd0, warmup_events});
                    if (use_bist_src) begin
                        core_pc_word <= bist_pc_word;
                        core_taken   <= bist_taken;
                    end else if (!evt_idx[0]) begin
                        core_pc_word <= rd_data_mem[14:1];
                        core_taken   <= rd_data_mem[15];
                        rd_addr_mem  <= evt_idx[11:1] + 11'd1;
                    end else begin
                        core_pc_word <= rd_data_mem[30:17];
                        core_taken   <= rd_data_mem[31];
                    end

                    if (evt_idx + 16'd1 >= run_events) begin
                        r_state <= R_DRAIN;
                    end else begin
                        evt_idx <= evt_idx + 16'd1;
                    end
                end

                R_DRAIN: begin
                    // core_valid finishes registering on this edge; check BIST counters in R_DONE
                    r_state <= R_DONE;
                end

                R_DONE: begin
                    done_flag <= 1'b1;
                    if (use_bist_src)
                        boot_bist_ok <= (miss_gs < 32'd8) && (miss_1b > 32'd400) && (measured_cnt == 32'd496);
                    r_state <= R_IDLE;
                end

                default: r_state <= R_IDLE;
            endcase
        end
    end

    assign led = {boot_bist_ok, (miss_gs <= miss_2b) && done_flag, done_flag, ticks[25]};

    wire [31:0] board_status_word = {
        12'd0, r_state, boot_bist_ok, done_flag, use_bist_src,
        cfg_size_reg, 4'd0, sw_sync, led
    };

    jtag_reg_bridge #(
        .FW_ID(32'h5A425031),      // "ZBP1"
        .FW_VERSION(32'h00010000)
    ) u_jtag (
        .clk(sysclk),
        .rst(por_rst),
        .board_status(board_status_word),
        .bus_wr_en(bus_wr_en),
        .bus_rd_en(bus_rd_en),
        .bus_addr(bus_addr),
        .bus_wdata(bus_wdata),
        .bus_rdata(bus_rdata)
    );
endmodule
`default_nettype wire

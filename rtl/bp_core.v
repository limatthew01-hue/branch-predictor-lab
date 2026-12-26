`timescale 1ns/1ps
`default_nettype none

// Cycle-accurate parallel branch predictor core implementing exact bit-for-bit
// equivalence with src/predictors.py using distributed LUTRAM tables (`RAM256X1S`
// on 7-series) with deterministic 256-cycle table initialization on clear_req.
module bp_core (
    input  wire        clk,
    input  wire        rst,
    input  wire        clear_req,
    input  wire [1:0]  cfg_size,
    input  wire        in_valid,
    input  wire        in_measure,
    input  wire [13:0] in_pc_word,
    input  wire        in_taken,
    output wire        ready_for_data,
    output reg  [31:0] total_cnt    = 32'd0,
    output reg  [31:0] measured_cnt = 32'd0,
    output reg  [31:0] miss_st      = 32'd0,
    output reg  [31:0] miss_1b      = 32'd0,
    output reg  [31:0] miss_2b      = 32'd0,
    output reg  [31:0] miss_gs      = 32'd0,
    output reg  [31:0] pred_crc     = 32'hFFFFFFFF,
    output reg  [7:0]  ghr          = 8'd0
);
    (* ram_style = "distributed" *) reg       bht_1b [0:255];
    (* ram_style = "distributed" *) reg [1:0] bht_2b [0:255];
    (* ram_style = "distributed" *) reg [1:0] bht_gs [0:255];

    integer init_i;
    initial begin
        for (init_i = 0; init_i < 256; init_i = init_i + 1) begin
            bht_1b[init_i] = 1'b0;
            bht_2b[init_i] = 2'b01;
            bht_gs[init_i] = 2'b01;
        end
    end

    reg       clr_active = 1'b1;
    reg [7:0] clr_idx    = 8'd0;
    reg [7:0] idx_mask_r = 8'h3F;
    assign ready_for_data = !clr_active;

    reg [7:0] cfg_mask_dec;
    always @* begin
        case (cfg_size)
            2'd0: cfg_mask_dec = 8'h03;
            2'd1: cfg_mask_dec = 8'h0F;
            2'd2: cfg_mask_dec = 8'h3F;
            default: cfg_mask_dec = 8'hFF;
        endcase
    end

    wire [7:0] word_idx = in_pc_word[7:0] & idx_mask_r;
    wire [7:0] gs_idx   = (word_idx ^ ghr) & idx_mask_r;

    wire [7:0] wr_idx_1b2b = clr_active ? clr_idx : word_idx;
    wire [7:0] wr_idx_gs   = clr_active ? clr_idx : gs_idx;

    wire       pred_st = 1'b0;
    wire       pred_1b = bht_1b[word_idx];
    wire [1:0] cur_2b  = bht_2b[word_idx];
    wire       pred_2b = cur_2b[1];
    wire [1:0] cur_gs  = bht_gs[gs_idx];
    wire       pred_gs = cur_gs[1];

    wire [1:0] nxt_2b = in_taken ? ((cur_2b == 2'd3) ? 2'd3 : (cur_2b + 2'd1))
                                 : ((cur_2b == 2'd0) ? 2'd0 : (cur_2b - 2'd1));
    wire [1:0] nxt_gs = in_taken ? ((cur_gs == 2'd3) ? 2'd3 : (cur_gs + 2'd1))
                                 : ((cur_gs == 2'd0) ? 2'd0 : (cur_gs - 2'd1));

    wire [31:0] next_crc = {pred_crc[30:0], 1'b0}
        ^ (pred_crc[31] ? 32'h04C11DB7 : 32'd0)
        ^ {28'd0, pred_gs, pred_2b, pred_1b, pred_st};

    always @(posedge clk) begin
        if (rst || clear_req) begin
            clr_active   <= 1'b1;
            clr_idx      <= 8'd0;
            idx_mask_r   <= cfg_mask_dec;
            ghr          <= 8'd0;
            total_cnt    <= 32'd0;
            measured_cnt <= 32'd0;
            miss_st      <= 32'd0;
            miss_1b      <= 32'd0;
            miss_2b      <= 32'd0;
            miss_gs      <= 32'd0;
            pred_crc     <= 32'hFFFFFFFF;
        end else if (clr_active) begin
            bht_1b[wr_idx_1b2b] <= 1'b0;
            bht_2b[wr_idx_1b2b] <= 2'b01;
            bht_gs[wr_idx_gs]   <= 2'b01;
            if (clr_idx == 8'd255)
                clr_active <= 1'b0;
            else
                clr_idx <= clr_idx + 8'd1;
        end else if (in_valid) begin
            bht_1b[wr_idx_1b2b] <= in_taken;
            bht_2b[wr_idx_1b2b] <= nxt_2b;
            bht_gs[wr_idx_gs]   <= nxt_gs;
            ghr <= ({ghr[6:0], in_taken}) & idx_mask_r;

            total_cnt <= total_cnt + 32'd1;
            if (in_measure) begin
                measured_cnt <= measured_cnt + 32'd1;
                if (pred_st != in_taken) miss_st <= miss_st + 32'd1;
                if (pred_1b != in_taken) miss_1b <= miss_1b + 32'd1;
                if (pred_2b != in_taken) miss_2b <= miss_2b + 32'd1;
                if (pred_gs != in_taken) miss_gs <= miss_gs + 32'd1;
                pred_crc <= next_crc;
            end
        end
    end
endmodule
`default_nettype wire

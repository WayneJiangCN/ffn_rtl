// ============================================================================
// Wrapper: merge32_top -> same_flag generation -> spmv_top
//
// Purpose:
// - Use merge32_top to merge/sort (weight, addr) from two sources A/B and forward the corresponding features.
// - Generate same_flag by comparing adjacent sorted addresses.
// - Feed the resulting stream into spmv_top.
//
// Notes/assumptions:
// - merge32_top uses KEY_W = ADDR_WIDTH for sorting key in wt_out[*][ADDR_WIDTH-1:0].
// - Per-element valid is approximated by total_valid = a_cout + b_cout and assuming padding sorts to the end.
// ============================================================================
`include "../def/defines.svh"
module spmv_top_merge32 #(
    parameter int DW              = `WORD_SIZE,
    parameter int NW              = 8,
    parameter int FEATURE_ALU_NUM = 4,
    parameter int NUM_OUTPUTS     = 8,
    parameter int ADDR_WIDTH      = $clog2(NUM_OUTPUTS)
) (
    input logic clk,
    input logic rst_n,

    // Two input sequences to merge (each element packs {origin, weight, addr})
    input logic [             NW-1:0][DW+ADDR_WIDTH:0] wt_a,
    input logic [             NW-1:0][DW+ADDR_WIDTH:0] wt_b,
    input logic [FEATURE_ALU_NUM-1:0][         DW-1:0] fw_a,
    input logic [FEATURE_ALU_NUM-1:0][         DW-1:0] fw_b,
    input logic [     $clog2(NW)-1:0]                  a_cout,
    input logic [     $clog2(NW)-1:0]                  b_cout,
    input logic                                        in_valid,

    // Output from spmv_top
    output logic [NUM_OUTPUTS-1:0]                              out_valid,
    output logic [NUM_OUTPUTS-1:0][FEATURE_ALU_NUM-1:0][DW-1:0] out_data
);

    localparam int MUL_OUT_WIDTH = 2 * DW;

    // merge32 outputs (registered and aligned with out_valid from merge32)
    logic [             NW-1:0][DW+ADDR_WIDTH:0]         wt_out;
    logic [FEATURE_ALU_NUM-1:0][         NW-1:0][DW-1:0] fw_out;
    logic                                                merge_valid;

    merge32_top #(
        .DATA_WIDTH(DW),
        .FW_SIZE   (FEATURE_ALU_NUM),
        .N         (NW),
        .KEY_W     (ADDR_WIDTH)
    ) u_merge32_top (
        .clk      (clk),
        .rst_n    (rst_n),
        .wt_a     (wt_a),
        .wt_b     (wt_b),
        .fw_a     (fw_a),
        .fw_b     (fw_b),
        .a_cout   (a_cout),
        .b_cout   (b_cout),
        .in_valid (in_valid),
        .wt_out   (wt_out),
        .fw_out   (fw_out),
        .out_valid(merge_valid)
    );

    // Derived per-lane stream into spmv_top
    logic [NW-1:0][FEATURE_ALU_NUM-1:0][DW-1:0] data_weight_m;
    logic [NW-1:0][FEATURE_ALU_NUM-1:0][DW-1:0] data_feature_m;
    logic [NW-1:0][     ADDR_WIDTH-1:0]         input_addr_m;
    logic [NW-1:0]                              input_addr_vld_m;
    logic [NW-1:0]                              same_flag_m;

    merge32_to_spmv_stream #(
        .DW             (DW),
        .NW             (NW),
        .FEATURE_ALU_NUM(FEATURE_ALU_NUM),
        .ADDR_WIDTH     (ADDR_WIDTH)
    ) u_stream (
        .clk             (clk),
        .rst_n           (rst_n),
        .in_valid        (in_valid),
        .merge_valid     (merge_valid),
        .wt_out          (wt_out),
        .fw_out          (fw_out),
        .a_cout          (a_cout),
        .b_cout          (b_cout),
        .data_weight_m   (data_weight_m),
        .data_feature_m  (data_feature_m),
        .input_addr_m    (input_addr_m),
        .input_addr_vld_m(input_addr_vld_m),
        .same_flag_m     (same_flag_m)
    );

    // spmv_top instance
    logic data_in_rdy_unused;
    logic data_out_vld_unused;

    spmv_top #(
        .DW             (DW),
        .NW             (NW),
        .FEATURE_ALU_NUM(FEATURE_ALU_NUM),
        .NUM_OUTPUTS    (NUM_OUTPUTS),
        .ADDR_WIDTH     (ADDR_WIDTH)
    ) u_spmv_top (
        .clk           (clk),
        .rst_n         (rst_n),
        .data_in_vld   (merge_valid),
        .data_in_rdy   (data_in_rdy_unused),
        .data_out_vld  (data_out_vld_unused),
        .data_out_rdy  (1'b1),
        .data_weight   (data_weight_m),
        .data_feature  (data_feature_m),
        .input_addr    (input_addr_m),
        .input_addr_vld(input_addr_vld_m),
        .same_flag     (same_flag_m),
        .out_valid     (out_valid),
        .out_data      (out_data)
    );

endmodule

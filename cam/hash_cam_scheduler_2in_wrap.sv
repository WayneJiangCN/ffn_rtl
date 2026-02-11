module hash_cam_scheduler_2in_wrap (
    input logic clk,
    input logic rst_n,

    input logic        i0_valid,
    input logic [ 3:0] i0_count,
    input logic [15:0] i0_data,

    input logic        i1_valid,
    input logic [ 3:0] i1_count,
    input logic [15:0] i1_data,

    output logic        o_match_valid,
    output logic [ 3:0] o_row_A_count,
    output logic [15:0] o_row_A_data,
    output logic [ 3:0] o_row_B_count,
    output logic [15:0] o_row_B_data,
    output logic        o_evict_flag,
    output logic        o_ready
);

    hash_cam_scheduler_2in #(
        .TARGET_SUM (10),
        .DATA_WIDTH (16),
        .COUNT_WIDTH(4),
        .CAM_DEPTH  (16)
    ) dut (
        .clk          (clk),
        .rst_n        (rst_n),
        .i0_valid     (i0_valid),
        .i0_count     (i0_count),
        .i0_data      (i0_data),
        .i1_valid     (i1_valid),
        .i1_count     (i1_count),
        .i1_data      (i1_data),
        .o_match_valid(o_match_valid),
        .o_row_A_count(o_row_A_count),
        .o_row_A_data (o_row_A_data),
        .o_row_B_count(o_row_B_count),
        .o_row_B_data (o_row_B_data),
        .o_evict_flag (o_evict_flag),
        .o_ready      (o_ready)
    );
endmodule

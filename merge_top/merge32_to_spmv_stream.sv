// ============================================================================
// merge32_to_spmv_stream
//
// Convert merge32_top outputs into the stream interface expected by spmv_top:
// - Broadcast weights to FEATURE_ALU_NUM lanes
// - Forward per-lane features from fw_out
// - Generate input_addr_vld (using registered total_valid = a_cout + b_cout)
// - Generate same_flag by comparing adjacent valid addresses
//
// Note: This module assumes wt_out packs {origin, weight(DW), addr(ADDR_WIDTH)} with addr in LSBs.
// ============================================================================
module merge32_to_spmv_stream #(
    parameter int DW              = 16,
    parameter int NW              = 8,
    parameter int FEATURE_ALU_NUM = 1,
    parameter int ADDR_WIDTH      = 4
) (
    input logic clk,
    input logic rst_n,

    input logic                                      in_valid,     // same as merge32_top.in_valid
    input logic                                      merge_valid,  // merge32_top.out_valid (1-cycle after in_valid)
    input logic [NW-1:0][DW+ADDR_WIDTH:0]            wt_out,
    input logic [FEATURE_ALU_NUM-1:0][NW-1:0][DW-1:0] fw_out,
    input logic [$clog2(NW)-1:0]                     a_cout,
    input logic [$clog2(NW)-1:0]                     b_cout,

    output logic [NW-1:0][FEATURE_ALU_NUM-1:0][DW-1:0] data_weight_m,
    output logic [NW-1:0][FEATURE_ALU_NUM-1:0][DW-1:0] data_feature_m,
    output logic [NW-1:0][ADDR_WIDTH-1:0]              input_addr_m,
    output logic [NW-1:0]                              input_addr_vld_m,
    output logic [NW-1:0]                              same_flag_m
);

    logic [$clog2(NW+1)-1:0] total_valid;

    // total_valid must align with wt_out/fw_out (which are aligned with merge_valid).
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            total_valid <= '0;
        end
        else if (in_valid) begin
            total_valid <= a_cout + b_cout;
        end
    end

    always_comb begin
        for (int i = 0; i < NW; i++) begin
            input_addr_m[i]     = wt_out[i][ADDR_WIDTH-1:0];
            input_addr_vld_m[i] = merge_valid && (i < total_valid);
            same_flag_m[i]      = 1'b0;

            for (int a = 0; a < FEATURE_ALU_NUM; a++) begin
                data_weight_m[i][a]  = wt_out[i][DW+ADDR_WIDTH-1:ADDR_WIDTH];
                data_feature_m[i][a] = fw_out[a][i];
            end
        end

        for (int i = 1; i < NW; i++) begin
            if (input_addr_vld_m[i] && input_addr_vld_m[i-1] &&
                (input_addr_m[i] == input_addr_m[i-1])) begin
                same_flag_m[i] = 1'b1;
            end
        end
    end

endmodule

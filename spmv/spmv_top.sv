
// ============================================================================
// Top-level SPMV with parallel ALU lanes
// ============================================================================
module spmv_top #(
    parameter int DW              = 16,
    parameter int NW              = 8,
    parameter int FEATURE_ALU_NUM = 1,
    parameter int NUM_OUTPUTS     = 8,
    parameter int ADDR_WIDTH      = $clog2(NUM_OUTPUTS)
) (
    input logic clk,
    input logic rst_n,

    // Input handshake
    input  logic data_in_vld,
    output logic data_in_rdy,

    // Output handshake
    output logic data_out_vld,
    input  logic data_out_rdy,

    // Input data - with FEATURE_ALU_NUM dimension
    input logic [NW-1:0][FEATURE_ALU_NUM-1:0][DW-1:0] data_weight,
    input logic [NW-1:0][FEATURE_ALU_NUM-1:0][DW-1:0] data_feature,

    // Address and control
    input logic [NW-1:0][ADDR_WIDTH-1:0] input_addr,
    input logic [NW-1:0]                 input_addr_vld,
    input logic [NW-1:0]                 same_flag,

    // Output data
    output logic [NUM_OUTPUTS-1:0]                              out_valid,
    output logic [NUM_OUTPUTS-1:0][FEATURE_ALU_NUM-1:0][DW-1:0] out_data
);

    localparam int MUL_OUT_WIDTH = DW;

    // ========================================================================
    // Signals from SPMV cores
    // ========================================================================
    logic [FEATURE_ALU_NUM-1:0][         NW-1:0]                    spmv_out_vld;
    logic [FEATURE_ALU_NUM-1:0][         NW-1:0][MUL_OUT_WIDTH-1:0] spmv_out_data;

    // ========================================================================
    // Input address registration
    // ========================================================================
    logic [             NW-1:0][ ADDR_WIDTH-1:0]                    input_addr_r;
    logic [             NW-1:0]                                     input_addr_vld_r;



    // ========================================================================
    // Partial-sum buffers (one per ALU lane). Expose p_regs as the top-level output.
    // ========================================================================
    logic [FEATURE_ALU_NUM-1:0][NUM_OUTPUTS-1:0][MUL_OUT_WIDTH-1:0] psum_phys_regs;
    // Tags/mapping are shared: all ALU lanes see the same permutation decision each cycle.
    logic [    NUM_OUTPUTS-1:0][ ADDR_WIDTH-1:0]                    psum_phys_tags;
    logic [    NUM_OUTPUTS-1:0][ ADDR_WIDTH-1:0]                    psum_mapped_indices;
    // Crossbar outputs and writeback staging
    logic [FEATURE_ALU_NUM-1:0][NUM_OUTPUTS-1:0][MUL_OUT_WIDTH-1:0] routed_vals_lane;
    logic [FEATURE_ALU_NUM-1:0][NUM_OUTPUTS-1:0][MUL_OUT_WIDTH-1:0] bar_regs_lane;
    logic [    NUM_OUTPUTS-1:0][ ADDR_WIDTH-1:0]                    bar_tags;
    logic [    NUM_OUTPUTS-1:0][ ADDR_WIDTH-1:0]                    new_tags_shared;

    localparam int LANE_PSUM_W = (MUL_OUT_WIDTH);
    localparam int PACKED_PSUM_W = (LANE_PSUM_W * FEATURE_ALU_NUM);
    logic [NUM_OUTPUTS-1:0][PACKED_PSUM_W-1:0] psum_phys_regs_packed;
    logic [NUM_OUTPUTS-1:0][PACKED_PSUM_W-1:0] routed_vals_packed;
    logic [         NW-1:0]                    spmv_out_vld_any;

    // Pack per-lane psum regs into a single, wider "bank word" so one crossbar instance
    // can permute all lanes in lockstep using the shared mapped_indices.
    always_comb begin
        for (int k = 0; k < NUM_OUTPUTS; k++) begin
            psum_phys_regs_packed[k] = '0;
            for (int a = 0; a < FEATURE_ALU_NUM; a++) begin
                psum_phys_regs_packed[k][(a*LANE_PSUM_W)+:LANE_PSUM_W] = psum_phys_regs[a][k];
            end
        end
    end

    always_comb begin
        for (int i = 0; i < NW; i++) begin
            spmv_out_vld_any[i] = 1'b0;
            for (int a = 0; a < FEATURE_ALU_NUM; a++) begin
                spmv_out_vld_any[i] |= spmv_out_vld[a][i];
            end
        end
    end

    // ========================================================================
    // Parallel SPMV cores (one per ALU lane)
    // ========================================================================
    // Compute mapping once (requested): p_tags + next_route -> mapped_indices (shared by all ALUs).
    // Assumption: all ALU lanes observe the same out_vld mask (same input_addr/same_flag pipeline).
    dynamic_mapper_optimized #(
        .N_MAX(NUM_OUTPUTS),
        .M_MAX(NW),
        .WIDTH(ADDR_WIDTH)
    ) u_psum_mapper (
        .data_in_vld(data_in_vld),
        .m          (psum_phys_tags),
        .a          (input_addr),
        .a_vld      (data_in_vld ? (~same_flag) & input_addr_vld : {NW{1'b0}}),
        .n_indices  (psum_mapped_indices)
    );

    // Shared crossbar: permutes all FEATURE_ALU_NUM lanes in parallel by widening DATA_WIDTH.
    sparse_crossbar #(
        .DATA_WIDTH(PACKED_PSUM_W),
        .BANK_NUM  (NUM_OUTPUTS),
        .ACC_NUM   (NW),
        .TAG_W     (ADDR_WIDTH)
    ) u_psum_xbar_shared (
        .data_in_vld   (data_in_vld),
        .p_regs        (psum_phys_regs_packed),
        .p_tags        (psum_phys_tags),
        .mapped_indices(psum_mapped_indices),
        .vld_curr      (spmv_out_vld_any),
        .new_tags      (new_tags_shared),
        .routed_vals   (routed_vals_packed)
    );

    // Unpack crossbar outputs back into per-lane vectors.
    always_comb begin
        for (int k = 0; k < NUM_OUTPUTS; k++) begin
            for (int a = 0; a < FEATURE_ALU_NUM; a++) begin
                routed_vals_lane[a][k] = routed_vals_packed[k][(a*LANE_PSUM_W)+:LANE_PSUM_W];
            end
        end
    end

    genvar alu;
    generate
        // Extract weight and feature for this ALU lane
        logic [FEATURE_ALU_NUM-1:0][NW-1:0][           DW-1:0] weight_lane;
        logic [FEATURE_ALU_NUM-1:0][NW-1:0][           DW-1:0] feature_lane;
        logic [FEATURE_ALU_NUM-1:0][NW-1:0][MUL_OUT_WIDTH-1:0] psum_lane;
        for (alu = 0; alu < FEATURE_ALU_NUM; alu++) begin : gen_spmv_cores



            always_comb begin
                for (int i = 0; i < NW; i++) begin
                    weight_lane[alu][i]  = data_weight[i][alu];
                    feature_lane[alu][i] = data_feature[i][alu];
                end
            end

            // Provide psum operands to spmv_core (first NW entries correspond to the lanes).
            always_comb begin
                for (int i = 0; i < NW; i++) begin
                    psum_lane[alu][i] = psum_phys_regs[alu][i];
                end
            end

            spmv_core #(
                .DW(DW),
                .NW(NW)
            ) u_spmv_core (
                .clk         (clk),
                .rst_n       (rst_n),
                .data_in_vld (input_addr_vld),
                .data_weight (weight_lane[alu]),
                .data_feature(feature_lane[alu]),
                .same_flag   (same_flag),
                .psum_in     (psum_lane[alu]),
                .out_vld     (spmv_out_vld[alu]),
                .out_data    (spmv_out_data[alu])
            );
        end
    endgenerate

    // Shared tag update: driven by the single shared crossbar instance.
    assign bar_tags = new_tags_shared;

    // Per-lane data writeback: spmv_core already computed (psum + mul/merge), so just write it back.
    always_comb begin
        for (int a = 0; a < FEATURE_ALU_NUM; a++) begin
            for (int k = 0; k < NUM_OUTPUTS; k++) begin
                if ((k < NW) && spmv_out_vld[a][k]) begin
                    bar_regs_lane[a][k] = spmv_out_data[a][k];
                end
                else begin
                    bar_regs_lane[a][k] = routed_vals_lane[a][k];
                end
            end
        end
    end
    localparam logic [15:0] H0 = 16'h0000;  // 0.0
    localparam logic [15:0] H1 = 16'h3c00;  // 1.0
    localparam logic [15:0] H2 = 16'h4000;  // 2.0
    localparam logic [15:0] H3 = 16'h4200;  // 3.0
    localparam logic [15:0] H4 = 16'h4400;  // 4.0
    localparam logic [15:0] H5 = 16'h4500;  // 5.0
    localparam logic [15:0] H6 = 16'h4600;  // 6.0
    localparam logic [15:0] H7 = 16'h4700;  // 7.0
    localparam logic [15:0] H8 = 16'h4800;  // 8.0
    localparam logic [15:0] H9 = 16'h4880;  // 9.0
    localparam logic [15:0] H10 = 16'h4900;  // 10.0
    // Sequential update: data regs are per ALU lane; tag reg is shared.
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (int k = 0; k < NUM_OUTPUTS; k++) begin
                psum_phys_tags[k] <= k[ADDR_WIDTH-1:0];
            end
            for (int a = 0; a < FEATURE_ALU_NUM; a++) begin
                psum_phys_regs[a][0]  <= 16'h0000;
                psum_phys_regs[a][1]  <= 16'h0000;
                psum_phys_regs[a][2]  <= 16'h0000;
                psum_phys_regs[a][3]  <= 16'h0000;
                psum_phys_regs[a][4]  <= 16'h0000;
                psum_phys_regs[a][5]  <= 16'h0000;
                psum_phys_regs[a][6]  <= 16'h0000;
                psum_phys_regs[a][7]  <= 16'h0000;
                psum_phys_regs[a][8]  <= 16'h0000;
                psum_phys_regs[a][9]  <= 16'h0000;
                psum_phys_regs[a][10] <= 16'h0000;
                psum_phys_regs[a][11] <= 16'h0000;
                psum_phys_regs[a][12] <= 16'h0000;
                psum_phys_regs[a][13] <= 16'h0000;
                psum_phys_regs[a][14] <= 16'h0000;
                psum_phys_regs[a][15] <= 16'h0000;
            end
        end
        else begin
            for (int k = 0; k < NUM_OUTPUTS; k++) begin
                psum_phys_tags[k] <= bar_tags[k];
                for (int a = 0; a < FEATURE_ALU_NUM; a++) begin
                    psum_phys_regs[a][k] <= bar_regs_lane[a][k];
                end
            end
        end
    end

    // ========================================================================
    // Output: directly expose the per-lane psum register file as out_data
    // ========================================================================
    always_comb begin
        out_valid = {NUM_OUTPUTS{1'b1}};
        out_data  = '0;
        for (int i = 0; i < NUM_OUTPUTS; i++) begin
            for (int a = 0; a < FEATURE_ALU_NUM; a++) begin
                out_data[i][a] = psum_phys_regs[a][i];
            end
        end
    end

    // ========================================================================
    // Handshake signals
    // ========================================================================
    assign data_in_rdy  = 1'b1;  // Always ready in this design
    assign data_out_vld = 1'b1;  // State is always available

endmodule

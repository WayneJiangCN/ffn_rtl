module spmv_core #(
    parameter int DW = 16,
    parameter int NW = 8
) (
    input logic clk,
    input logic rst_n,

    // Input data (no internal registration)
    input logic [NW-1:0]         data_in_vld,
    input logic [NW-1:0][DW-1:0] data_weight,
    input logic [NW-1:0][DW-1:0] data_feature,
    input logic [NW-1:0]         same_flag,

    // Partial sum from buffer (aligned with data_in_vld -> mul_vld pipeline)
    input logic [NW-1:0][DW-1:0] psum_in,

    // Output to buffer / downstream
    output logic [NW-1:0]         out_vld,
    output logic [NW-1:0][DW-1:0] out_data
);

    localparam int MUL_OUT_WIDTH = DW;

    // Multiplier outputs
    logic [NW-1:0][MUL_OUT_WIDTH-1:0] data_mul;
    logic [NW-1:0]                    mul_vld;
    logic [NW-1:0][MUL_OUT_WIDTH-1:0] data_mul_r;
    logic [NW-1:0]                    mul_vld_r;
    logic [NW-1:0]                    same_flag_r;

    // ========================================================================
    // Multiplier array + same_flag pipeline alignment
    // ========================================================================
    genvar i;
    generate
        for (i = 0; i < NW; i++) begin : gen_mul

            ipsxe_floating_point_mul_custom_0apm_within11frac_v1_1 u_ipsxe_floating_point_mul_custom_0apm_within11frac_v1_1(
                .i_clk               (clk),
                .i_aclken            (1'd1),
                .i_rst_n             (rst_n),
                .i_axis_or_ab_tvalid (data_in_vld[i]),
                .i_axis_a_tdata      (data_feature[i]),
                .i_axis_b_tdata      (data_weight[i]),
                .o_axis_result_tdata (data_mul[i]),
                .o_axis_result_tvalid(mul_vld[i])
            );

            // mul_array #(
            //     .DW(DW)
            // ) u_mul (
            //     .clk         (clk),
            //     .rst_n       (rst_n),
            //     .data_in_vld (data_in_vld),
            //     .a           (data_feature[i]),
            //     .b           (data_weight[i]),
            //     .data_out_vld(mul_vld[i]),
            //     .out         (data_mul[i])
            // );
        end

    endgenerate
    genvar pi;
    generate
        for (pi = 0; pi < NW; pi++) begin : gen_reg_addr
            register_data #(
                .N(MUL_OUT_WIDTH)
            ) u_data_mul (
                .clk     (clk),
                .rst_n   (rst_n),
                .soft_rst(),
                .clk_en  (1'b1),
                .data_in (data_mul[pi]),
                .data_out(data_mul_r[pi])
            );

        end
    endgenerate

    register_data #(
        .N(NW)
    ) u_reg_addr_vld (
        .clk     (clk),
        .rst_n   (rst_n),
        .soft_rst(),
        .clk_en  (1'b1),
        .data_in (mul_vld),
        .data_out(mul_vld_r)
    );
    register_data #(
        .N(NW)
    ) u_same_flag (
        .clk     (clk),
        .rst_n   (rst_n),
        .soft_rst(1'b0),
        .clk_en  (1'd1),
        .data_in (same_flag),
        .data_out(same_flag_r)
    );

    // ========================================================================
    // Spatial Merge + Temporal Accumulation (single-cycle combinational borrow)
    //
    // Contract/assumption: same_flag indicates pairwise duplicates only (no 3+ consecutive duplicates).
    // same_flag[i] == 1 means lane i shares address with lane (i-1).
    //
    // - Merge lane i (same_flag_r[i]==1) computes: merge = M[i-1] + M[i]
    //   and its result is consumed by lane (i-1). Therefore lane i output is suppressed.
    // - Main lane (i-1) computes: out = psum_in[i-1] + merge
    // - Normal lane j computes: out = psum_in[j] + M[j]
    //
    // Notes:
    // - Uses one adder_array per lane (NW adders total).
    // - Forwarding is feed-forward only (no same-cycle readback of a lane's own sum),
    //   which avoids Verilator UNOPTFLAT/circular-logic warnings.
    // ========================================================================
    logic [NW-1:0][MUL_OUT_WIDTH-1:0] add_a_lane;
    logic [NW-1:0][MUL_OUT_WIDTH-1:0] add_b_lane;
    logic [NW-1:0][MUL_OUT_WIDTH-1:0] add_sum_lane;
    logic [NW-1:0]                    add_vld_lane;
    logic [NW-1:0]                    add_vld_o_lane;
    always_comb begin
        add_a_lane   = '0;
        add_b_lane   = '0;
        add_vld_lane = '0;
        out_vld      = '0;


        for (int lane = 0; lane < NW; lane++) begin
            // --------------------------------------------------------
            // 场景 A: Slave Lane (辅助加法器)
            // 我和前一个 lane (lane-1) 是同一行。
            // 我的任务：利用我的加法器，先把两个乘积加起来 (Mul[i] + Mul[i-1])
            // --------------------------------------------------------
            if (same_flag_r[lane]) begin
                // 输入全部来自寄存器，切断了对其他加法器的依赖
                add_a_lane[lane]   = data_mul_r[lane];  // 自己的乘积
                add_b_lane[lane]   = data_mul_r[lane-1];  // 借用邻居的乘积
                add_vld_lane[lane] = mul_vld_r[lane] & mul_vld_r[lane-1];

                // Slave Lane 不直接输出结果给外部 Buffer，它的结果被 Master Lane 吃掉了
                out_vld[lane]      = 1'b0;
                // out_data[lane]  = '0; 
            end

            // --------------------------------------------------------
            // 场景 B: Master Lane (主加法器)
            // 我后面紧跟的一个 lane (lane+1) 和我是同一行。
            // 我的任务：计算 Psum + (Slave Lane 计算出的乘积和)
            // --------------------------------------------------------
            else if (lane < NW - 1 && same_flag_r[lane+1]) begin
                add_a_lane[lane]   = psum_in[lane];  // 历史部分和
                // 【关键级联点】 直接拿 lane+1 加法器的输出结果
                add_b_lane[lane]   = add_sum_lane[lane+1];
                add_vld_lane[lane] = mul_vld_r[lane] & mul_vld_r[lane+1];

                // 我负责输出最终结果
                out_vld[lane]      = add_vld_lane[lane];
            end

            // --------------------------------------------------------
            // 场景 C: Normal Lane (独立工作)
            // --------------------------------------------------------
            else begin
                add_a_lane[lane]   = psum_in[lane];
                add_b_lane[lane]   = data_mul_r[lane];
                add_vld_lane[lane] = mul_vld_r[lane];
                out_vld[lane]      = add_vld_lane[lane];
            end
        end
    end

    // 加法器阵列实例化 (保持不变)
    generate
        for (i = 0; i < NW; i++) begin : gen_lane_add
            ipsxe_floating_point_addsub_16bit_v1_1 u_ipsxe_floating_point_addsub_16bit_v1_1 (
                .i_aclk(clk),
                // 如果是纯组合逻辑，rst 可能不需要，或者仅复位控制逻辑
                .i_rst_n(rst_n),
                .i_axis_aboperation_tvalid(add_vld_lane[i]),
                .i_axis_a_tdata(add_a_lane[i]),
                .i_axis_b_tdata(add_b_lane[i]),
                .o_axis_result_tdata      (add_sum_lane[i]), // 注意：这个 wire 被回环使用到了上面
                .o_axis_result_tvalid(add_vld_o_lane[i])
            );
        end
    endgenerate

    // 输出赋值
    always @(*) begin
        for (integer i = 0; i < NW; i = i + 1) begin
            out_data[i] = add_sum_lane[i];
        end
    end


endmodule

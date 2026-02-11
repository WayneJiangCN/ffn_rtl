module merge32_top #(
    parameter DATA_WIDTH = 8,
    parameter FW_SIZE = 8,
    parameter N = 8,
    parameter KEY_W = $clog2(N)
) (
    input logic                                         clk,
    input logic                                         rst_n,
    input logic [        N-1:0][DATA_WIDTH+KEY_W:0] wt_a,     // {origin, payload(DATA_WIDTH), key(KEY_W)}
    input logic [        N-1:0][DATA_WIDTH+KEY_W:0] wt_b,     // {origin, payload(DATA_WIDTH), key(KEY_W)}
    input logic [  FW_SIZE-1:0][        DATA_WIDTH-1:0] fw_a,
    input logic [  FW_SIZE-1:0][        DATA_WIDTH-1:0] fw_b,
    input logic [$clog2(N)-1:0]                         a_cout,
    input logic [$clog2(N)-1:0]                         b_cout,
    input logic                                         in_valid,

    output logic [      N-1:0][DATA_WIDTH+KEY_W:0]                 wt_out,
    output logic [FW_SIZE-1:0][                 N-1:0][DATA_WIDTH-1:0] fw_out,
    output logic                                                       out_valid
);

    // fw_a/fw_b must be aligned with the registered wt_out/out_valid (bitonic_merge32 has 1-cycle latency).
    logic [FW_SIZE-1:0][DATA_WIDTH-1:0] fw_a_r;
    logic [FW_SIZE-1:0][DATA_WIDTH-1:0] fw_b_r;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            fw_a_r <= '0;
            fw_b_r <= '0;
        end
        else if (in_valid) begin
            fw_a_r <= fw_a;
            fw_b_r <= fw_b;
        end
    end

    always_comb begin
        for (int i = 0; i < N; i++) begin
            // 根据排序结果的最高位 (origin tag) 判断来源，对所有 FW_SIZE 路转发宽度统一选择
            if (wt_out[i][DATA_WIDTH+KEY_W]) begin
                for (int j = 0; j < FW_SIZE; j++) begin
                    fw_out[j][i] = fw_a_r[j];
                end
            end
            else begin
                for (int j = 0; j < FW_SIZE; j++) begin
                    fw_out[j][i] = fw_b_r[j];
                end
            end
        end
    end
    // 1. 组合生成 X
    logic [N-1:0][DATA_WIDTH+KEY_W:0] X;

    // 2. 数据打包和 fw 选择模块
    data_pack_fw_select #(
        .DATA_WIDTH(DATA_WIDTH),
        .N(N),
        .KEY_W(KEY_W)
    ) u_data_pack (
        .wt_a  (wt_a),
        .wt_b  (wt_b),
        .a_cout(a_cout),
        .b_cout(b_cout),
        .X_out (X)
    );

    // 3. 送入 Bitonic Merge32 网络
    bitonic_merge32 #(
        .W(DATA_WIDTH + KEY_W + 1),
        .N(N),
        .KEY_W(KEY_W)
    ) u_merge32 (
        .clk      (clk),
        .rst_n    (rst_n),
        .in_valid (in_valid),
        .din      (X),
        .out_valid(out_valid),
        .dout     (wt_out)
    );
endmodule
// =============================================================================
// Module: data_pack_fw_select
// Description: 数据打包和转发选择逻辑
//   1. 将两个有序序列 (wt_a, wt_b) 和 padding 数据组织成 X
//   2. 根据排序结果选择转发宽度 (fw_a 或 fw_b)
// =============================================================================
module data_pack_fw_select #(
    parameter DATA_WIDTH = 8,
    parameter N = 8,
    parameter KEY_W = $clog2(N)
) (
    input logic [        N-1:0][DATA_WIDTH+KEY_W:0] wt_a,    // 输入序列 A
    input logic [        N-1:0][DATA_WIDTH+KEY_W:0] wt_b,    // 输入序列 B
    input logic [$clog2(N)-1:0]                         a_cout,  // A 的有效元素数
    input logic [$clog2(N)-1:0]                         b_cout,  // B 的有效元素数

    output logic [N-1:0][DATA_WIDTH+KEY_W:0] X_out  // 打包后的数据 (送入排序网络)

);

    // =========================================================================
    // 1. 数据打包逻辑：组织 X 数据（优化：合并mux）
    // =========================================================================
    always_comb begin
        for (int i = 0; i < N; i++) begin
            if (i < a_cout) begin
                // 前 a_cout 个位置：来自 wt_a
                X_out[i] = wt_a[i];
            end
            else if (i >= (N - b_cout)) begin
                // 后 b_cout 个位置：来自 wt_b (反向映射)
                // i 在 [N-b_cout, N-1] 范围，对应 wt_b[b_cout-1, 0]
                X_out[i] = wt_b[N-1-i];
            end
            else begin
                // 中间位置：padding（所有位都是 1）
                X_out[i] = {{(DATA_WIDTH + 1) {1'b0}}, {KEY_W {1'b1}}};
            end
        end
    end

    // =========================================================================
    // 2. 转发宽度选择逻辑
    // =========================================================================


endmodule

// 
// =============================================================================
// Module: sparse_crossbar
// Description: 处理逻辑 Tag 到物理位置的映射、数据路由、以及防覆盖的数据搬运
// =============================================================================
module sparse_crossbar #(
    parameter int DATA_WIDTH = 32,
    parameter int BANK_NUM   = 16,
    parameter int ACC_NUM    = 8,
    parameter int TAG_W      = (BANK_NUM <= 1) ? 1 : $clog2(BANK_NUM)
) (
    // --- 输入状态 ---
    input logic                                data_in_vld,
    input logic [BANK_NUM-1:0][DATA_WIDTH-1:0] p_regs,       // 当前物理寄存器数据
    input logic [BANK_NUM-1:0][     TAG_W-1:0] p_tags,       // 当前物理寄存器 Tags

    // --- 预计算映射 ---
    input logic [BANK_NUM-1:0][TAG_W-1:0] mapped_indices,

    // --- 辅助状态 (用于冲突检测) ---
    // vld_curr 用于判断哪些加法器正在忙着写回结果，不能作为搬运数据的目的地
    input logic [ACC_NUM-1:0] vld_curr,

    // --- 输出 ---
    output logic [BANK_NUM-1:0][     TAG_W-1:0] new_tags,    // 下一拍的 Tag 状态
    output logic [BANK_NUM-1:0][DATA_WIDTH-1:0] routed_vals  // 路由/搬运后的数据状态
);

    // =========================================================================
    // Crossbar 数据/标签路由逻辑：
    // 1. 根据 mapped_indices 完成数据和标签的重排
    // 2. 输出：acc_operand（给加法器的数据）、new_tags（更新后的 Tag）
    // =========================================================================
    always_comb begin
        for (int k = 0; k < BANK_NUM; k++) begin
            new_tags[k]    = '0;
            routed_vals[k] = '0;
        end
        // 路由：加法器 i 根据 next_route_vld[i] 决定是否通过 Crossbar 读数据
        if (data_in_vld)
            for (int i = 0; i < BANK_NUM; i++) begin
                // 查找 next_route[i] 对应的物理位置
                for (int j = 0; j < BANK_NUM; j++) begin
                    if (mapped_indices[i] == j) begin
                        routed_vals[i] = p_regs[j];  // 读出该物理位置的数据
                        new_tags[i]    = p_tags[j]; // 更新该位置的 Tag
                    end
                end
            end
        else begin
            for (int i = 0; i < BANK_NUM; i++) begin
                routed_vals[i] = p_regs[i];
                new_tags[i]    = p_tags[i];
            end
        end
    end


endmodule

module dynamic_mapper_optimized #(
    parameter N_MAX = 16,  // m 的固定长度
    parameter M_MAX = 8,   // a 的固定长度
    parameter WIDTH = 4    // 数值位宽 log2(N_MAX)
) (
    input logic                        data_in_vld,
    input logic [N_MAX-1:0][WIDTH-1:0] m,
    input logic [M_MAX-1:0][WIDTH-1:0] a,
    input logic [M_MAX-1:0]            a_vld,        // 1=有效, 0=空洞

    output logic [N_MAX-1:0][WIDTH-1:0] n_indices
);

    // ============================================================
    // 1. 生成占用掩码 (Mask Generation)
    // ============================================================
    logic [N_MAX-1:0]            m_occupied_mask;
    logic [N_MAX-1:0][WIDTH-1:0] a_pos_in_m;

    integer i, j;

    always @(*) begin
        m_occupied_mask = {N_MAX{1'b0}};
        for (i = 0; i < M_MAX; i = i + 1) begin
            a_pos_in_m[i] = {WIDTH{1'b0}};  // 默认清零
            if (a_vld[i]) begin
                for (j = 0; j < N_MAX; j = j + 1) begin
                    // 这里去掉了 m_len 判断，直接遍历全长
                    if (m[j] == a[i]) begin
                        a_pos_in_m[i] = j[WIDTH-1:0];
                        m_occupied_mask[j] = 1'b1;
                    end
                end
            end
        end
    end

    // ============================================================
    // 2. 计算 Rank (排队序号) - 替代 total = total + 1
    // ============================================================
    // 思路：rem_rank[i] = Sum(mask[0]...mask[i-1])
    // 这是纯并行的加法逻辑

    logic   [N_MAX-1:0][WIDTH:0] rem_rank;
    logic   [N_MAX-1:0][WIDTH:0] hole_rank;
    logic   [  WIDTH:0]          total_holes;

    integer                      k;

    // 2.1 计算剩余元素的 Rank (m 中未被占用的元素)
    always @(*) begin
        for (i = 0; i < N_MAX; i = i + 1) begin
            rem_rank[i] = {(WIDTH + 1) {1'b0}};  // 必须清零
            // 统计 0 到 i-1 之间有多少个空闲位
            // 综合器会将这个内层循环展开为并行加法器树

            for (k = 0; k < i; k = k + 1) begin
                if (!m_occupied_mask[k]) begin
                    rem_rank[i] = rem_rank[i] + 1'b1;
                end
            end
        end
    end

    // 2.2 计算空洞的 Rank (a 中 vld=0 的元素)
    always @(*) begin
        // 计算每个位置的 rank
        for (i = 0; i < M_MAX; i = i + 1) begin
            hole_rank[i] = {(WIDTH + 1) {1'b0}};

            if (data_in_vld)
                for (k = 0; k < i; k = k + 1) begin
                    if (!a_vld[k]) begin
                        hole_rank[i] = hole_rank[i] + 1'b1;
                    end
                end
        end

        // 单独计算总空洞数 (用于后续偏移)
        total_holes = {(WIDTH + 1) {1'b0}};
        for (k = 0; k < M_MAX; k = k + 1) begin
            if (!a_vld[k]) total_holes = total_holes + 1'b1;
        end
    end

    // ============================================================
    // 3. 剩余池压缩 (Stream Compaction)
    // ============================================================
    // 将 m 中分散的剩余元素，根据 rem_rank 收集到 rem_pool 中
    logic [N_MAX-1:0][WIDTH-1:0] rem_pool;

    always @(*) begin
        for (i = 0; i < N_MAX; i = i + 1) begin
            rem_pool[i] = {WIDTH{1'b0}};
            // 这是一个 N选1 的 MUX
            // 寻找哪一个 j (source) 的 rank 等于当前的 i (target)
            if (data_in_vld)
                for (j = 0; j < N_MAX; j = j + 1) begin
                    if (!m_occupied_mask[j] && (rem_rank[j] == i[WIDTH:0])) begin
                        rem_pool[i] = j[WIDTH-1:0];
                    end
                end
        end
    end

    // ============================================================
    // 4. 最终组装
    // ============================================================
    always @(*) begin
        // 初始化
        for (i = 0; i < N_MAX; i = i + 1) n_indices[i] = {WIDTH{1'b0}};

        // Part A: 填补 a 的范围 (0 ~ M_MAX-1)
        if (data_in_vld)
            for (i = 0; i < M_MAX; i = i + 1) begin
                if (a_vld[i]) n_indices[i] = a_pos_in_m[i];  // 有效：查表结果
                else n_indices[i] = rem_pool[hole_rank[i]];  // 空洞：取池子中的第 k 个
            end
        // Part B: 填补后续范围 (M_MAX ~ N_MAX-1)
        if (data_in_vld)
            for (i = M_MAX; i < N_MAX; i = i + 1) begin
                // 偏移量 = 总空洞数 + (当前位置 - M_MAX)
                n_indices[i] = rem_pool[total_holes+(i-M_MAX)];
            end
    end

endmodule

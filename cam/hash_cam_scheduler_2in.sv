// =============================================================================
// Hash-based Dynamic Load Balancing Scheduler (Hash CAM) - Dual Input
//
// Behavior (per cycle):
// - Two rows can arrive in the same cycle (lane0/lane1).
// - Each lane checks for a complementary partner (TARGET_SUM - count) by comparing
//   against idx registers (CAM-style compare) in BOTH banks.
// - At most ONE transaction is produced for output per cycle (Match/Evict/Pass),
//   fixed priority: lane0 > lane1, and Match > Evict > Pass.
// - If both lanes can match in the same cycle, only the selected lane outputs a
//   match; the other lane MUST be inserted (even if it could have matched).
//
// Storage:
// - Two banks (bank0/bank1), each has:
//   - slot_valid[addr]
//   - slot_idx[addr] (stores the row's idx/count)
//   - 2PRF SRAM storing row payload at SLOT address 'addr'
// - lane0 inserts into bank0; lane1 inserts into bank1.
// - SRAM addresses are SLOT addresses; NOT derived from idx/count.
// =============================================================================
module hash_cam_scheduler_2in #(
    parameter int TARGET_SUM  = 8,
    parameter int DATA_WIDTH  = 256,
    parameter int COUNT_WIDTH = 5,
    parameter int CAM_DEPTH   = 64
) (
    input logic clk,
    input logic rst_n,

    input logic                   i0_valid,
    input logic [COUNT_WIDTH-1:0] i0_count,
    input logic [ DATA_WIDTH-1:0] i0_data,

    input logic                   i1_valid,
    input logic [COUNT_WIDTH-1:0] i1_count,
    input logic [ DATA_WIDTH-1:0] i1_data,

    output logic                   o_match_valid,
    output logic [COUNT_WIDTH-1:0] o_row_A_count,
    output logic [ DATA_WIDTH-1:0] o_row_A_data,
    output logic [COUNT_WIDTH-1:0] o_row_B_count,
    output logic [ DATA_WIDTH-1:0] o_row_B_data,
    output logic                   o_evict_flag,
    output logic                   o_ready
);

    localparam int ADDR_W = (CAM_DEPTH <= 1) ? 1 : $clog2(CAM_DEPTH);
    localparam int IDX_RANGE = 1 << COUNT_WIDTH;
    localparam int IDX_CNT_W = (CAM_DEPTH < 2) ? 1 : $clog2(CAM_DEPTH + 1);
    localparam logic [COUNT_WIDTH-1:0] TARGET_SUM_L = TARGET_SUM[COUNT_WIDTH-1:0];
    localparam logic [COUNT_WIDTH:0] TARGET_SUM_EXT = TARGET_SUM[COUNT_WIDTH:0];
    localparam logic [ADDR_W-1:0] LAST_ADDR = ADDR_W'(CAM_DEPTH - 1);

    // -------------------------------------------------------------------------
    // Bank state (idx registers + valid bits) and SRAMs
    // -------------------------------------------------------------------------
    logic [CAM_DEPTH-1:0] cam0_valid, cam1_valid;
    logic [CAM_DEPTH-1:0] cam0_valid_n, cam1_valid_n;
    logic [CAM_DEPTH-1:0][COUNT_WIDTH-1:0] cam0_idx, cam1_idx;
    logic [CAM_DEPTH-1:0][COUNT_WIDTH-1:0] cam0_idx_n, cam1_idx_n;

    logic [ADDR_W-1:0] cam0_wr_ptr, cam1_wr_ptr;
    logic [ADDR_W-1:0] cam0_wr_ptr_n, cam1_wr_ptr_n;

    // Per-bank histogram of stored idx values (for near-full drain selection)
    logic [IDX_RANGE-1:0][IDX_CNT_W-1:0] cam0_idx_cnt, cam1_idx_cnt;
    logic [IDX_RANGE-1:0][IDX_CNT_W-1:0] cam0_idx_cnt_n, cam1_idx_cnt_n;

    // Large-row split state (stored remainder / deferred oversized row)
    logic split0_valid, split1_valid;
    logic [COUNT_WIDTH-1:0] split0_count, split1_count;
    logic [DATA_WIDTH-1:0] split0_data, split1_data;
    logic split0_first, split1_first;
    logic split0_valid_n, split1_valid_n;
    logic [COUNT_WIDTH-1:0] split0_count_n, split1_count_n;
    logic [DATA_WIDTH-1:0] split0_data_n, split1_data_n;
    logic split0_first_n, split1_first_n;

    // 2PRF SRAM signals (per bank, mirrored for 2-read)
    logic [ADDR_W-1:0] sram0_addr_w, sram0_addr_r0, sram0_addr_r1;
    logic [DATA_WIDTH-1:0] sram0_din_w, sram0_mask_w, sram0_dout_r0, sram0_dout_r1;
    logic sram0_ce_w, sram0_en_w, sram0_ce_r0, sram0_en_r0, sram0_ce_r1, sram0_en_r1;

    logic [ADDR_W-1:0] sram1_addr_w, sram1_addr_r0, sram1_addr_r1;
    logic [DATA_WIDTH-1:0] sram1_din_w, sram1_mask_w, sram1_dout_r0, sram1_dout_r1;
    logic sram1_ce_w, sram1_en_w, sram1_ce_r0, sram1_en_r0, sram1_ce_r1, sram1_en_r1;

    logic cam0_has_free, cam1_has_free;
    logic [ADDR_W-1:0] cam0_free_addr, cam1_free_addr;

    logic [CAM_DEPTH-1:0] cam0_valid_eff, cam1_valid_eff;

    logic cam0_free_le1, cam1_free_le1;
    logic [1:0] cam0_empty_seen, cam1_empty_seen;

    //sram_64x256_bit_wrapper 
    sram_64x256_bit_wrapper #(
        .ADDR_WIDTH(ADDR_W),
        .DATA_WIDTH(DATA_WIDTH),
        .ADDR_SPACE(CAM_DEPTH)
    ) u_cam0_sram_r0 (
        .clk_w (clk),
        .addr_w(sram0_addr_w),
        .din_w (sram0_din_w),
        .mask_w(sram0_mask_w),
        .ce_w  (sram0_ce_w),
        .en_w  (sram0_en_w),
        .clk_r (clk),
        .addr_r(sram0_addr_r0),
        .ce_r  (sram0_ce_r0),
        .en_r  (sram0_en_r0),
        .dout_r(sram0_dout_r0)
    );



    sram_64x256_bit_wrapper #(
        .ADDR_WIDTH(ADDR_W),
        .DATA_WIDTH(DATA_WIDTH),
        .ADDR_SPACE(CAM_DEPTH)
    ) u_cam1_sram_r0 (
        .clk_w (clk),
        .addr_w(sram1_addr_w),
        .din_w (sram1_din_w),
        .mask_w(sram1_mask_w),
        .ce_w  (sram1_ce_w),
        .en_w  (sram1_en_w),
        .clk_r (clk),
        .addr_r(sram1_addr_r0),
        .ce_r  (sram1_ce_r0),
        .en_r  (sram1_en_r0),
        .dout_r(sram1_dout_r0)
    );



    // -------------------------------------------------------------------------
    // Lane-derived signals (no int/$unsigned casts; compare via same-width vectors)
    // -------------------------------------------------------------------------
    logic [COUNT_WIDTH-1:0] i0_needed_count, i1_needed_count;
    logic [COUNT_WIDTH:0] i0_count_ext, i1_count_ext;
    logic i0_large_row, i1_large_row;

    always_comb begin : lane_derive
        i0_count_ext = {1'b0, i0_count};
        i1_count_ext = {1'b0, i1_count};

        i0_large_row = (i0_count_ext > TARGET_SUM_EXT);
        i1_large_row = (i1_count_ext > TARGET_SUM_EXT);

        if (!i0_large_row) i0_needed_count = TARGET_SUM_L - i0_count;
        else i0_needed_count = '0;

        if (!i1_large_row) i1_needed_count = TARGET_SUM_L - i1_count;
        else i1_needed_count = '0;
    end

    // -------------------------------------------------------------------------
    // Match search (CAM compare) against BOTH banks
    // -------------------------------------------------------------------------
    logic i0_hit_b0, i0_hit_b1, i1_hit_b0, i1_hit_b1;
    logic [ADDR_W-1:0] i0_hit_b0_addr, i0_hit_b1_addr, i1_hit_b0_addr, i1_hit_b1_addr;
    logic [COUNT_WIDTH-1:0] i0_hit_b0_idx, i0_hit_b1_idx, i1_hit_b0_idx, i1_hit_b1_idx;
    logic [CAM_DEPTH-1:0] i0_match_b0, i0_match_b1, i1_match_b0, i1_match_b1;

    // 1) 并行生成匹配向量 match[a]
    always_comb begin : match_vector
        for (int a = 0; a < CAM_DEPTH; a++) begin
            i0_match_b0[a] = i0_valid && (!i0_large_row) && cam0_valid[a] && (cam0_idx[a] == i0_needed_count);
            i0_match_b1[a] = i0_valid && (!i0_large_row) && cam1_valid[a] && (cam1_idx[a] == i0_needed_count);
            i1_match_b0[a] = i1_valid && (!i1_large_row) && cam0_valid[a] && (cam0_idx[a] == i1_needed_count);
            i1_match_b1[a] = i1_valid && (!i1_large_row) && cam1_valid[a] && (cam1_idx[a] == i1_needed_count);
        end
    end

    // 2) 优先编码（低地址优先）得到 hit_addr
    always_comb begin : match_encode
        i0_hit_b0      = 1'b0;
        i0_hit_b1      = 1'b0;
        i1_hit_b0      = 1'b0;
        i1_hit_b1      = 1'b0;
        i0_hit_b0_addr = '0;
        i0_hit_b1_addr = '0;
        i1_hit_b0_addr = '0;
        i1_hit_b1_addr = '0;

        for (int a = 0; a < CAM_DEPTH; a++) begin
            if (!i0_hit_b0 && i0_match_b0[a]) begin
                i0_hit_b0      = 1'b1;
                i0_hit_b0_addr = a[ADDR_W-1:0];
            end
            if (!i0_hit_b1 && i0_match_b1[a]) begin
                i0_hit_b1      = 1'b1;
                i0_hit_b1_addr = a[ADDR_W-1:0];
            end
            if (!i1_hit_b0 && i1_match_b0[a]) begin
                i1_hit_b0      = 1'b1;
                i1_hit_b0_addr = a[ADDR_W-1:0];
            end
            if (!i1_hit_b1 && i1_match_b1[a]) begin
                i1_hit_b1      = 1'b1;
                i1_hit_b1_addr = a[ADDR_W-1:0];
            end
        end
    end

    // 3) 根据命中的 slot 地址取出 partner 的 idx（仅用于输出）
    always_comb begin : match_idx_read
        i0_hit_b0_idx = i0_hit_b0 ? cam0_idx[i0_hit_b0_addr] : '0;
        i0_hit_b1_idx = i0_hit_b1 ? cam1_idx[i0_hit_b1_addr] : '0;
        i1_hit_b0_idx = i1_hit_b0 ? cam0_idx[i1_hit_b0_addr] : '0;
        i1_hit_b1_idx = i1_hit_b1 ? cam1_idx[i1_hit_b1_addr] : '0;
    end

    // -------------------------------------------------------------------------
    // Output request selection
    // -------------------------------------------------------------------------
    typedef enum logic [2:0] {
        PEND_NONE       = 3'd0,
        PEND_MATCH      = 3'd1,
        PEND_EVICT      = 3'd2,
        PEND_PASS       = 3'd3,
        PEND_INT_SINGLE = 3'd4,
        PEND_SPLIT      = 3'd5
    } pend_t;

    typedef enum logic [2:0] {
        SRC_IN    = 3'd0,
        SRC_B0_R0 = 3'd1,
        SRC_B0_R1 = 3'd2,
        SRC_B1_R0 = 3'd3,
        SRC_B1_R1 = 3'd4,
        SRC_NONE  = 3'd7
    } src_t;

    logic                    sel_valid;
    pend_t                   sel_type;
    logic                    sel_lane;  // 0: lane0, 1: lane1
    logic                    sel_rd_bank;  // 0: bank0, 1: bank1
    logic  [     ADDR_W-1:0] sel_rd_addr;
    logic  [COUNT_WIDTH-1:0] sel_partner_idx;

    always_comb begin : select_request
        sel_valid       = 1'b0;
        sel_type        = PEND_NONE;
        sel_lane        = 1'b0;
        sel_rd_bank     = 1'b0;
        sel_rd_addr     = '0;
        sel_partner_idx = '0;

        // Match priority: lane0 > lane1. Bank preference: bank0 > bank1.
        if (i0_hit_b0 || i0_hit_b1) begin
            sel_valid       = 1'b1;
            sel_type        = PEND_MATCH;
            sel_lane        = 1'b0;
            sel_rd_bank     = i0_hit_b0 ? 1'b0 : 1'b1;
            sel_rd_addr     = i0_hit_b0 ? i0_hit_b0_addr : i0_hit_b1_addr;
            sel_partner_idx = i0_hit_b0 ? i0_hit_b0_idx : i0_hit_b1_idx;
        end
        else if (i1_hit_b0 || i1_hit_b1) begin
            sel_valid       = 1'b1;
            sel_type        = PEND_MATCH;
            sel_lane        = 1'b1;
            sel_rd_bank     = i1_hit_b0 ? 1'b0 : 1'b1;
            sel_rd_addr     = i1_hit_b0 ? i1_hit_b0_addr : i1_hit_b1_addr;
            sel_partner_idx = i1_hit_b0 ? i1_hit_b0_idx : i1_hit_b1_idx;
        end
        else if (i0_valid && i0_large_row) begin
            sel_valid = 1'b1;
            sel_type  = PEND_PASS;
            sel_lane  = 1'b0;
        end
        else if (i1_valid && i1_large_row) begin
            sel_valid = 1'b1;
            sel_type  = PEND_PASS;
            sel_lane  = 1'b1;
        end
    end

    // -------------------------------------------------------------------------
    // Insert requests (force insert for non-selected lane)
    // -------------------------------------------------------------------------
    logic lane0_selected, lane1_selected;
    logic lane0_insert_req, lane1_insert_req;

    always_comb begin : insert_req
        lane0_selected = sel_valid && (!sel_lane);
        lane1_selected = sel_valid && (sel_lane);

        lane0_insert_req = i0_valid && (!i0_large_row) && !(lane0_selected && (sel_type == PEND_MATCH)) &&
                           !(lane0_selected && (sel_type == PEND_PASS));
        lane1_insert_req = i1_valid && (!i1_large_row) && !(lane1_selected && (sel_type == PEND_MATCH)) &&
                           !(lane1_selected && (sel_type == PEND_PASS));
    end

    // -------------------------------------------------------------------------
    // 可选的驱逐选择（仅在未选择 MATCH/PASS 输出时）
    // -------------------------------------------------------------------------
    logic                   evict_valid;
    logic                   evict_lane;
    logic                   evict_bank;
    logic [     ADDR_W-1:0] evict_addr;
    logic [COUNT_WIDTH-1:0] evict_idx;

    always_comb begin : evict_select
        evict_valid = 1'b0;
        evict_lane  = 1'b0;
        evict_bank  = 1'b0;
        evict_addr  = '0;
        evict_idx   = '0;

        if (o_ready && !(sel_valid && ((sel_type == PEND_MATCH) || (sel_type == PEND_PASS)))) begin
            // EVICT priority: lane0 > lane1
            if (lane0_insert_req && !cam0_has_free) begin
                evict_valid = 1'b1;
                evict_lane  = 1'b0;
                evict_bank  = 1'b0;
                evict_addr  = cam0_wr_ptr;
                evict_idx   = cam0_idx[cam0_wr_ptr];
            end
            else if (lane1_insert_req && !cam1_has_free) begin
                evict_valid = 1'b1;
                evict_lane  = 1'b1;
                evict_bank  = 1'b1;
                evict_addr  = cam1_wr_ptr;
                evict_idx   = cam1_idx[cam1_wr_ptr];
            end
        end
    end

    // -------------------------------------------------------------------------
    // 输入准备就绪（背压）：
    // 当接受输入会导致需要进行超过一次的输出事务，
    //或者在选择了 MATCH/PASS 时需要进行 EVICT（以避免数据丢失）时，停止接受输入。
    // -------------------------------------------------------------------------
    logic stall_req;
    logic evict_need0, evict_need1;
    logic matchpass_sel;
    logic split_busy;
    logic split_pick_lane;
    logic [COUNT_WIDTH-1:0] split_pick_count, split_chunk_count;
    logic [DATA_WIDTH-1:0] split_pick_data;
    always_comb begin : ready_calc
        evict_need0 = lane0_insert_req && !cam0_has_free;
        evict_need1 = lane1_insert_req && !cam1_has_free;
        matchpass_sel = sel_valid && ((sel_type == PEND_MATCH) || (sel_type == PEND_PASS));
        split_busy = split0_valid || split1_valid;
        stall_req = split_busy || (matchpass_sel && (evict_need0 || evict_need1)) || (evict_need0 && evict_need1);
        o_ready = !stall_req;
    end

    always_comb begin : split_pick
        logic [COUNT_WIDTH:0] split_pick_count_ext;
        split_pick_lane   = 1'b0;
        split_pick_count  = '0;
        split_pick_data   = '0;
        split_chunk_count = '0;

        if (split0_valid && split0_first) begin
            split_pick_lane  = 1'b0;
            split_pick_count = split0_count;
            split_pick_data  = split0_data;
        end
        else if (split1_valid && split1_first) begin
            split_pick_lane  = 1'b1;
            split_pick_count = split1_count;
            split_pick_data  = split1_data;
        end
        else if (split0_valid) begin
            split_pick_lane  = 1'b0;
            split_pick_count = split0_count;
            split_pick_data  = split0_data;
        end
        else if (split1_valid) begin
            split_pick_lane  = 1'b1;
            split_pick_count = split1_count;
            split_pick_data  = split1_data;
        end

        split_pick_count_ext = {1'b0, split_pick_count};
        if (split_pick_count_ext > TARGET_SUM_EXT) split_chunk_count = TARGET_SUM_L;
        else split_chunk_count = split_pick_count;
    end

    // -------------------------------------------------------------------------
    // CAM 快满/阻塞时的“吐出”简化：
    // - 不做 bank 内部两两配对搜索（避免逻辑复杂/资源消耗大）
    // - 当 o_ready=0（会导致输入被上游 hold）时，从需要腾挪空间的 bank 吐出 1 行（single）
    //   以打破死锁并释放槽位；正常情况下仍然只用“输入行 vs CAM”做互补匹配（sel_valid）。
    // -------------------------------------------------------------------------
    logic                   intsingle_valid;
    logic                   intsingle_bank;  // 0: cam0, 1: cam1
    logic [     ADDR_W-1:0] intsingle_addr;
    logic [COUNT_WIDTH-1:0] intsingle_idx;

    logic drain0_found, drain1_found;
    logic [COUNT_WIDTH-1:0] drain0_idx, drain1_idx;
    logic [ADDR_W-1:0] drain0_addr, drain1_addr;
    logic drain0_addr_found, drain1_addr_found;

    always_comb begin : drain_pick_bank0
        logic [COUNT_WIDTH-1:0] k_idx;
        logic [  COUNT_WIDTH:0] sum_ext;
        drain0_found      = 1'b0;
        drain0_idx        = '0;
        drain0_addr_found = 1'b0;
        drain0_addr       = '0;

        if (evict_need0) begin
            for (int k = IDX_RANGE - 1; k >= 0; k--) begin
                k_idx   = k[COUNT_WIDTH-1:0];
                sum_ext = {1'b0, k_idx} + {1'b0, i0_count};
                if (!drain0_found && (cam0_idx_cnt[k_idx] != '0) && (sum_ext < TARGET_SUM_EXT)) begin
                    drain0_found = 1'b1;
                    drain0_idx   = k_idx;
                end
            end

            if (drain0_found) begin
                for (int a = 0; a < CAM_DEPTH; a++) begin
                    if (!drain0_addr_found && cam0_valid[a] && (cam0_idx[a] == drain0_idx)) begin
                        drain0_addr_found = 1'b1;
                        drain0_addr       = a[ADDR_W-1:0];
                    end
                end
            end
        end
    end

    always_comb begin : drain_pick_bank1
        logic [COUNT_WIDTH-1:0] k_idx;
        logic [  COUNT_WIDTH:0] sum_ext;
        drain1_found      = 1'b0;
        drain1_idx        = '0;
        drain1_addr_found = 1'b0;
        drain1_addr       = '0;

        if (evict_need1) begin
            for (int k = IDX_RANGE - 1; k >= 0; k--) begin
                k_idx   = k[COUNT_WIDTH-1:0];
                sum_ext = {1'b0, k_idx} + {1'b0, i1_count};
                if (!drain1_found && (cam1_idx_cnt[k_idx] != '0) && (sum_ext < TARGET_SUM_EXT)) begin
                    drain1_found = 1'b1;
                    drain1_idx   = k_idx;
                end
            end

            if (drain1_found) begin
                for (int a = 0; a < CAM_DEPTH; a++) begin
                    if (!drain1_addr_found && cam1_valid[a] && (cam1_idx[a] == drain1_idx)) begin
                        drain1_addr_found = 1'b1;
                        drain1_addr       = a[ADDR_W-1:0];
                    end
                end
            end
        end
    end

    always_comb begin : nearfull_drain_single
        intsingle_valid = 1'b0;
        intsingle_bank  = 1'b0;
        intsingle_addr  = '0;
        intsingle_idx   = '0;

        // Only drain when stalled by CAM pressure (not by split backlog).
        if (!o_ready && !split_busy) begin
            intsingle_valid = 1'b1;

            if (evict_need0 && !evict_need1) begin
                intsingle_bank = 1'b0;
                if (drain0_found && drain0_addr_found) begin
                    intsingle_addr = drain0_addr;
                    intsingle_idx  = drain0_idx;
                end
                else begin
                    intsingle_addr = cam0_wr_ptr;
                    intsingle_idx  = cam0_idx[cam0_wr_ptr];
                end
            end
            else if (!evict_need0 && evict_need1) begin
                intsingle_bank = 1'b1;
                if (drain1_found && drain1_addr_found) begin
                    intsingle_addr = drain1_addr;
                    intsingle_idx  = drain1_idx;
                end
                else begin
                    intsingle_addr = cam1_wr_ptr;
                    intsingle_idx  = cam1_idx[cam1_wr_ptr];
                end
            end
            else begin
                // Both banks need eviction: pick the larger feasible idx (tie -> bank0).
                if (drain0_found && drain0_addr_found && drain1_found && drain1_addr_found) begin
                    if (drain1_idx > drain0_idx) begin
                        intsingle_bank = 1'b1;
                        intsingle_addr = drain1_addr;
                        intsingle_idx  = drain1_idx;
                    end
                    else begin
                        intsingle_bank = 1'b0;
                        intsingle_addr = drain0_addr;
                        intsingle_idx  = drain0_idx;
                    end
                end
                else if (drain0_found && drain0_addr_found) begin
                    intsingle_bank = 1'b0;
                    intsingle_addr = drain0_addr;
                    intsingle_idx  = drain0_idx;
                end
                else if (drain1_found && drain1_addr_found) begin
                    intsingle_bank = 1'b1;
                    intsingle_addr = drain1_addr;
                    intsingle_idx  = drain1_idx;
                end
                else begin
                    intsingle_bank = 1'b0;
                    intsingle_addr = cam0_wr_ptr;
                    intsingle_idx  = cam0_idx[cam0_wr_ptr];
                end
            end
        end
    end

    // -------------------------------------------------------------------------
    // 最终输出请求（根据选择请求中的“匹配/通过”选项确定；否则为可选的“移除”）
    // -------------------------------------------------------------------------
    logic  req_valid;
    pend_t req_type;
    logic  req_lane;
    src_t req_A_src, req_B_src;
    logic [ADDR_W-1:0] req_A_addr, req_B_addr;
    logic [COUNT_WIDTH-1:0] req_partner_idx;
    logic [COUNT_WIDTH-1:0] req_evict_idx;

    always_comb begin : req_merge
        req_valid       = 1'b0;
        req_type        = PEND_NONE;
        req_lane        = 1'b0;
        req_A_src       = SRC_NONE;
        req_B_src       = SRC_NONE;
        req_A_addr      = '0;
        req_B_addr      = '0;
        req_partner_idx = '0;
        req_evict_idx   = '0;

        if (split_busy) begin
            req_valid = 1'b1;
            req_type  = PEND_SPLIT;
            req_lane  = split_pick_lane;
            req_A_src = SRC_IN;
        end
        else if (o_ready && sel_valid && ((sel_type == PEND_MATCH) || (sel_type == PEND_PASS))) begin
            req_valid       = 1'b1;
            req_type        = sel_type;
            req_lane        = sel_lane;
            req_partner_idx = sel_partner_idx;
            req_A_src       = SRC_IN;
            if (sel_type == PEND_MATCH) begin
                req_B_src  = sel_rd_bank ? SRC_B1_R0 : SRC_B0_R0;
                req_B_addr = sel_rd_addr;
            end
        end
        else if (o_ready && evict_valid) begin
            req_valid     = 1'b1;
            req_type      = PEND_EVICT;
            req_lane      = evict_lane;
            req_A_src     = evict_bank ? SRC_B1_R0 : SRC_B0_R0;
            req_A_addr    = evict_addr;
            req_evict_idx = evict_idx;
        end
        else if (intsingle_valid) begin
            req_valid  = 1'b1;
            req_type   = PEND_INT_SINGLE;
            req_lane   = 1'b0;
            req_A_src  = intsingle_bank ? SRC_B1_R0 : SRC_B0_R0;
            req_A_addr = intsingle_addr;
            req_B_src  = SRC_NONE;
            req_B_addr = '0;
        end
    end

    // -------------------------------------------------------------------------
    // 在选定的 MATCH 消耗后生效（这样插入操作就可以复用释放的槽位）
    // -------------------------------------------------------------------------

    always_comb begin : valid_effective
        cam0_valid_eff = cam0_valid;
        cam1_valid_eff = cam1_valid;
        // Only MATCH consumes a stored partner; eviction does not.
        if (sel_valid && (sel_type == PEND_MATCH)) begin
            if (!sel_rd_bank) cam0_valid_eff[sel_rd_addr] = 1'b0;
            else cam1_valid_eff[sel_rd_addr] = 1'b0;
        end
    end

    // -------------------------------------------------------------------------
    // 每个bank的空闲槽位搜索
    // -------------------------------------------------------------------------



    always_comb begin : free_search
        cam0_has_free   = 1'b0;
        cam1_has_free   = 1'b0;
        cam0_free_addr  = '0;
        cam1_free_addr  = '0;
        cam0_free_le1   = 1'b1;
        cam1_free_le1   = 1'b1;

        cam0_empty_seen = 2'd0;
        cam1_empty_seen = 2'd0;

        for (int a = 0; a < CAM_DEPTH; a++) begin
            if (!cam0_has_free && !cam0_valid_eff[a]) begin
                cam0_has_free  = 1'b1;
                cam0_free_addr = a[ADDR_W-1:0];
            end
            if (!cam1_has_free && !cam1_valid_eff[a]) begin
                cam1_has_free  = 1'b1;
                cam1_free_addr = a[ADDR_W-1:0];
            end

            if (!cam0_valid_eff[a] && (cam0_empty_seen != 2'd2))
                cam0_empty_seen = cam0_empty_seen + 2'd1;
            if (!cam1_valid_eff[a] && (cam1_empty_seen != 2'd2))
                cam1_empty_seen = cam1_empty_seen + 2'd1;
        end

        cam0_free_le1 = (cam0_empty_seen <= 2'd1);
        cam1_free_le1 = (cam1_empty_seen <= 2'd1);
    end

    // -------------------------------------------------------------------------
    // Next-state: idx/valid update + insertion + optional eviction output
    // -------------------------------------------------------------------------
    logic [ADDR_W-1:0] lane0_wr_addr, lane1_wr_addr;

    // Writes (lane inserts into its fixed bank)
    logic do_write0, do_write1;
    logic [ADDR_W-1:0] wr_addr0, wr_addr1;

    // Pending (registered) output transaction
    logic                    pend_valid;
    pend_t                   pend_type;
    logic  [COUNT_WIDTH-1:0] pend_A_count;
    logic  [ DATA_WIDTH-1:0] pend_A_data;
    logic  [COUNT_WIDTH-1:0] pend_B_count;
    src_t pend_A_src, pend_B_src;

    logic                    pend_valid_n;
    pend_t                   pend_type_n;
    logic  [COUNT_WIDTH-1:0] pend_A_count_n;
    logic  [ DATA_WIDTH-1:0] pend_A_data_n;
    logic  [COUNT_WIDTH-1:0] pend_B_count_n;
    src_t pend_A_src_n, pend_B_src_n;

    always_comb begin : next_state
        // Select slot address for insertion (reuse freed slot if any)
        lane0_wr_addr = cam0_has_free ? cam0_free_addr : cam0_wr_ptr;
        lane1_wr_addr = cam1_has_free ? cam1_free_addr : cam1_wr_ptr;

        // Defaults: carry over
        cam0_valid_n  = o_ready ? cam0_valid_eff : cam0_valid;
        cam1_valid_n  = o_ready ? cam1_valid_eff : cam1_valid;
        cam0_idx_n    = cam0_idx;
        cam1_idx_n    = cam1_idx;
        cam0_wr_ptr_n = cam0_wr_ptr;
        cam1_wr_ptr_n = cam1_wr_ptr;
        cam0_idx_cnt_n = cam0_idx_cnt;
        cam1_idx_cnt_n = cam1_idx_cnt;
        split0_valid_n = split0_valid;
        split1_valid_n = split1_valid;
        split0_count_n = split0_count;
        split1_count_n = split1_count;
        split0_data_n  = split0_data;
        split1_data_n  = split1_data;
        split0_first_n = split0_first;
        split1_first_n = split1_first;

        do_write0 = 1'b0;
        do_write1 = 1'b0;
        wr_addr0  = lane0_wr_addr;
        wr_addr1  = lane1_wr_addr;

        // Defaults: no pending output
        pend_valid_n   = 1'b0;
        pend_type_n    = PEND_NONE;
        pend_A_count_n = '0;
        pend_A_data_n  = '0;
        pend_B_count_n = '0;
        pend_A_src_n   = SRC_NONE;
        pend_B_src_n   = SRC_NONE;

        // 1) If there is a request (MATCH/PASS/EVICT), output that
        if (req_valid && (req_type == PEND_MATCH)) begin
            pend_valid_n = 1'b1;
            pend_type_n  = PEND_MATCH;
            if (!req_lane) begin
                pend_A_count_n = i0_count;
                pend_A_data_n  = i0_data;
            end
            else begin
                pend_A_count_n = i1_count;
                pend_A_data_n  = i1_data;
            end
            pend_B_count_n = req_partner_idx;
            pend_A_src_n   = SRC_IN;
            pend_B_src_n   = req_B_src;
        end
        else if (req_valid && (req_type == PEND_PASS)) begin
            pend_valid_n = 1'b1;
            pend_type_n  = PEND_PASS;
            if (!req_lane) begin
                pend_A_count_n = TARGET_SUM_L;
                pend_A_data_n  = i0_data;
            end
            else begin
                pend_A_count_n = TARGET_SUM_L;
                pend_A_data_n  = i1_data;
            end
            pend_A_src_n = SRC_IN;
            pend_B_src_n = SRC_NONE;
        end
        else if (req_valid && (req_type == PEND_EVICT)) begin
            pend_valid_n   = 1'b1;
            pend_type_n    = PEND_EVICT;
            pend_A_count_n = req_evict_idx;
            pend_A_src_n   = req_A_src;
            pend_B_src_n   = SRC_NONE;
        end
        else if (req_valid && (req_type == PEND_INT_SINGLE)) begin
            pend_valid_n   = 1'b1;
            pend_type_n    = PEND_INT_SINGLE;
            pend_A_count_n = intsingle_idx;
            pend_A_src_n   = intsingle_bank ? SRC_B1_R0 : SRC_B0_R0;
            pend_B_src_n   = SRC_NONE;
        end
        else if (req_valid && (req_type == PEND_SPLIT)) begin
            pend_valid_n   = 1'b1;
            pend_type_n    = PEND_SPLIT;
            pend_A_count_n = split_chunk_count;
            pend_A_data_n  = split_pick_data;
            pend_A_src_n   = SRC_IN;
            pend_B_src_n   = SRC_NONE;
        end

        // Accept oversized inputs: emit one TARGET_SUM chunk now, push remainder/full row into split regs.
        if (o_ready && i0_valid && i0_large_row) begin
            split0_valid_n = 1'b1;
            split0_data_n  = i0_data;
            if (sel_valid && !sel_lane && (sel_type == PEND_PASS)) begin
                split0_count_n = i0_count - TARGET_SUM_L;
                split0_first_n = 1'b0;
            end
            else begin
                split0_count_n = i0_count;
                split0_first_n = 1'b1;
            end
        end
        if (o_ready && i1_valid && i1_large_row) begin
            split1_valid_n = 1'b1;
            split1_data_n  = i1_data;
            if (sel_valid && sel_lane && (sel_type == PEND_PASS)) begin
                split1_count_n = i1_count - TARGET_SUM_L;
                split1_first_n = 1'b0;
            end
            else begin
                split1_count_n = i1_count;
                split1_first_n = 1'b1;
            end
        end

        // Drain split regs one chunk per cycle while external input is stalled.
        if (req_valid && (req_type == PEND_SPLIT)) begin
            if (!req_lane) begin
                if ({1'b0, split0_count} > TARGET_SUM_EXT) begin
                    split0_count_n = split0_count - TARGET_SUM_L;
                    split0_first_n = 1'b0;
                end
                else begin
                    split0_valid_n = 1'b0;
                    split0_count_n = '0;
                    split0_data_n  = '0;
                    split0_first_n = 1'b0;
                end
            end
            else begin
                if ({1'b0, split1_count} > TARGET_SUM_EXT) begin
                    split1_count_n = split1_count - TARGET_SUM_L;
                    split1_first_n = 1'b0;
                end
                else begin
                    split1_valid_n = 1'b0;
                    split1_count_n = '0;
                    split1_data_n  = '0;
                    split1_first_n = 1'b0;
                end
            end
        end

        // 2) Apply removals that change CAM occupancy (update histograms)
        //    - MATCH consumes a stored partner row (input row is not stored).
        //    - INT_SINGLE drains one stored row even while stalled (o_ready=0).
        if (req_valid && (req_type == PEND_MATCH)) begin
            if (!sel_rd_bank) begin
                if (cam0_idx_cnt_n[sel_partner_idx] != '0)
                    cam0_idx_cnt_n[sel_partner_idx] = cam0_idx_cnt_n[sel_partner_idx] - {{(IDX_CNT_W-1){1'b0}}, 1'b1};
            end
            else begin
                if (cam1_idx_cnt_n[sel_partner_idx] != '0)
                    cam1_idx_cnt_n[sel_partner_idx] = cam1_idx_cnt_n[sel_partner_idx] - {{(IDX_CNT_W-1){1'b0}}, 1'b1};
            end
        end
        if (req_valid && (req_type == PEND_INT_SINGLE)) begin
            if (!intsingle_bank) begin
                if (cam0_idx_cnt_n[intsingle_idx] != '0)
                    cam0_idx_cnt_n[intsingle_idx] = cam0_idx_cnt_n[intsingle_idx] - {{(IDX_CNT_W-1){1'b0}}, 1'b1};
            end
            else begin
                if (cam1_idx_cnt_n[intsingle_idx] != '0)
                    cam1_idx_cnt_n[intsingle_idx] = cam1_idx_cnt_n[intsingle_idx] - {{(IDX_CNT_W-1){1'b0}}, 1'b1};
            end
        end

        // 3) Apply inserts (including forced insert for the non-selected lane)
        if (o_ready && lane0_insert_req) begin
            // Overwrite implies an eviction of the old entry at wr_ptr.
            if (!cam0_has_free && cam0_valid_eff[cam0_wr_ptr]) begin
                if (cam0_idx_cnt_n[cam0_idx[cam0_wr_ptr]] != '0)
                    cam0_idx_cnt_n[cam0_idx[cam0_wr_ptr]] = cam0_idx_cnt_n[cam0_idx[cam0_wr_ptr]] - {{(IDX_CNT_W-1){1'b0}}, 1'b1};
            end
            cam0_idx_cnt_n[i0_count] = cam0_idx_cnt_n[i0_count] + {{(IDX_CNT_W - 1) {1'b0}}, 1'b1};

            cam0_valid_n[lane0_wr_addr] = 1'b1;
            cam0_idx_n[lane0_wr_addr] = i0_count;
            do_write0 = 1'b1;
            wr_addr0 = lane0_wr_addr;
            if (!cam0_has_free) begin
                cam0_wr_ptr_n = (cam0_wr_ptr == LAST_ADDR) ? '0 : (cam0_wr_ptr + {{(ADDR_W-1){1'b0}}, 1'b1});
            end
        end

        if (o_ready && lane1_insert_req) begin
            if (!cam1_has_free && cam1_valid_eff[cam1_wr_ptr]) begin
                if (cam1_idx_cnt_n[cam1_idx[cam1_wr_ptr]] != '0)
                    cam1_idx_cnt_n[cam1_idx[cam1_wr_ptr]] = cam1_idx_cnt_n[cam1_idx[cam1_wr_ptr]] - {{(IDX_CNT_W-1){1'b0}}, 1'b1};
            end
            cam1_idx_cnt_n[i1_count] = cam1_idx_cnt_n[i1_count] + {{(IDX_CNT_W - 1) {1'b0}}, 1'b1};

            cam1_valid_n[lane1_wr_addr] = 1'b1;
            cam1_idx_n[lane1_wr_addr] = i1_count;
            do_write1 = 1'b1;
            wr_addr1 = lane1_wr_addr;
            if (!cam1_has_free) begin
                cam1_wr_ptr_n = (cam1_wr_ptr == LAST_ADDR) ? '0 : (cam1_wr_ptr + {{(ADDR_W-1){1'b0}}, 1'b1});
            end
        end

        // Internal pairing consumes two stored rows: clear both slots (same bank)
        // Internal single output frees one slot
        if (req_valid && (req_type == PEND_INT_SINGLE)) begin
            if (!intsingle_bank) cam0_valid_n[intsingle_addr] = 1'b0;
            else cam1_valid_n[intsingle_addr] = 1'b0;
        end
    end

    // -------------------------------------------------------------------------
    // SRAM controls (split out; do not cram everything into one always block)
    // -------------------------------------------------------------------------
    always_comb begin : sram0_ctrl
        sram0_din_w   = i0_data;
        sram0_mask_w  = {DATA_WIDTH{1'b1}};
        sram0_addr_w  = wr_addr0;

        sram0_addr_r0 = '0;
        sram0_addr_r1 = '0;
        if (req_valid) begin
            if (req_A_src == SRC_B0_R0) sram0_addr_r0 = req_A_addr;
            if (req_A_src == SRC_B0_R1) sram0_addr_r1 = req_A_addr;
            if (req_B_src == SRC_B0_R0) sram0_addr_r0 = req_B_addr;
            if (req_B_src == SRC_B0_R1) sram0_addr_r1 = req_B_addr;
        end

        sram0_ce_r0 = 1'b0;
        sram0_en_r0 = 1'b0;
        sram0_ce_r1 = 1'b0;
        sram0_en_r1 = 1'b0;
        sram0_ce_w  = 1'b1;
        sram0_en_w  = 1'b1;
        if (do_write0) begin
            sram0_ce_w = 1'b0;
            sram0_en_w = 1'b0;
        end
    end

    always_comb begin : sram1_ctrl
        sram1_din_w   = i1_data;
        sram1_mask_w  = {DATA_WIDTH{1'b1}};
        sram1_addr_w  = wr_addr1;

        sram1_addr_r0 = '0;
        sram1_addr_r1 = '0;
        if (req_valid) begin
            if (req_A_src == SRC_B1_R0) sram1_addr_r0 = req_A_addr;
            if (req_A_src == SRC_B1_R1) sram1_addr_r1 = req_A_addr;
            if (req_B_src == SRC_B1_R0) sram1_addr_r0 = req_B_addr;
            if (req_B_src == SRC_B1_R1) sram1_addr_r1 = req_B_addr;
        end

        sram1_ce_r0 = 1'b0;
        sram1_en_r0 = 1'b0;
        sram1_ce_r1 = 1'b0;
        sram1_en_r1 = 1'b0;
        sram1_ce_w  = 1'b1;
        sram1_en_w  = 1'b1;
        if (do_write1) begin
            sram1_ce_w = 1'b0;
            sram1_en_w = 1'b0;
        end
    end

    // -------------------------------------------------------------------------
    // Sequential: update CAM state + pend regs; drive outputs from pend regs
    // -------------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin : state_update
        if (!rst_n) begin
            cam0_valid  <= '0;
            cam1_valid  <= '0;
            cam0_idx    <= '0;
            cam1_idx    <= '0;
            cam0_wr_ptr <= '0;
            cam1_wr_ptr <= '0;
            cam0_idx_cnt <= '0;
            cam1_idx_cnt <= '0;
            split0_valid <= 1'b0;
            split1_valid <= 1'b0;
            split0_count <= '0;
            split1_count <= '0;
            split0_data  <= '0;
            split1_data  <= '0;
            split0_first <= 1'b0;
            split1_first <= 1'b0;

            pend_valid   <= 1'b0;
            pend_type    <= PEND_NONE;
            pend_A_count <= '0;
            pend_A_data  <= '0;
            pend_B_count <= '0;
            pend_A_src   <= SRC_NONE;
            pend_B_src   <= SRC_NONE;

            o_match_valid <= 1'b0;
            o_row_A_count <= '0;
            o_row_A_data  <= '0;
            o_row_B_count <= '0;
            o_row_B_data  <= '0;
            o_evict_flag  <= 1'b0;
        end
        else begin
            // Output previous pending transaction
            o_match_valid <= pend_valid;
            o_evict_flag  <= (pend_valid && ((pend_type == PEND_EVICT) || (pend_type == PEND_INT_SINGLE)));

            o_row_A_count <= '0;
            o_row_A_data <= '0;
            o_row_B_count <= '0;
            o_row_B_data <= '0;

            if (pend_valid) begin
                o_row_A_count <= pend_A_count;
                o_row_B_count <= pend_B_count;

                unique case (pend_A_src)
                    SRC_IN:    o_row_A_data <= pend_A_data;
                    SRC_B0_R0: o_row_A_data <= sram0_dout_r0;
                    SRC_B0_R1: o_row_A_data <= sram0_dout_r1;
                    SRC_B1_R0: o_row_A_data <= sram1_dout_r0;
                    SRC_B1_R1: o_row_A_data <= sram1_dout_r1;
                    default:   o_row_A_data <= '0;
                endcase

                unique case (pend_B_src)
                    SRC_B0_R0: o_row_B_data <= sram0_dout_r0;
                    SRC_B0_R1: o_row_B_data <= sram0_dout_r1;
                    SRC_B1_R0: o_row_B_data <= sram1_dout_r0;
                    SRC_B1_R1: o_row_B_data <= sram1_dout_r1;
                    default:   o_row_B_data <= '0;
                endcase

                if (pend_type == PEND_EVICT || pend_type == PEND_PASS || pend_type == PEND_INT_SINGLE || pend_type == PEND_SPLIT) begin
                    o_row_B_count <= '0;
                    o_row_B_data  <= '0;
                end
            end

            // Update state
            cam0_valid  <= cam0_valid_n;
            cam1_valid  <= cam1_valid_n;
            cam0_idx    <= cam0_idx_n;
            cam1_idx    <= cam1_idx_n;
            cam0_wr_ptr <= cam0_wr_ptr_n;
            cam1_wr_ptr <= cam1_wr_ptr_n;
            cam0_idx_cnt <= cam0_idx_cnt_n;
            cam1_idx_cnt <= cam1_idx_cnt_n;
            split0_valid <= split0_valid_n;
            split1_valid <= split1_valid_n;
            split0_count <= split0_count_n;
            split1_count <= split1_count_n;
            split0_data  <= split0_data_n;
            split1_data  <= split1_data_n;
            split0_first <= split0_first_n;
            split1_first <= split1_first_n;

            // Latch new pending transaction
            pend_valid   <= pend_valid_n;
            pend_type    <= pend_type_n;
            pend_A_count <= pend_A_count_n;
            pend_A_data  <= pend_A_data_n;
            pend_B_count <= pend_B_count_n;
            pend_A_src   <= pend_A_src_n;
            pend_B_src   <= pend_B_src_n;
        end
    end

endmodule

module bitonic_merge32 #(
    parameter int W     = 32,
    parameter int N     = 32,
    parameter int KEY_W = 5
) (
    input  logic                clk,
    input  logic                rst_n,
    input  logic                in_valid,
    input  logic [N-1:0][W-1:0] din,        // bitonic: [A升序, B逆序]
    output logic                out_valid,
    output logic [N-1:0][W-1:0] dout        // 升序 (registered)
);
    // =========================================================================
    // Static bitonic-merge network (feed-forward assigns; avoids tool "feedback" warnings)
    // =========================================================================
    localparam int DEPTH = $clog2(N);

    /* verilator lint_off UNOPTFLAT */
    logic [N-1:0][W-1:0] stage     [0:DEPTH];
    /* verilator lint_on UNOPTFLAT */
    logic [N-1:0][W-1:0] dout_comb;
    logic [N-1:0][W-1:0] din_g;

    // Use in_valid to control merge activity:
    // when in_valid=0, freeze network input to 0 to avoid meaningless toggling.
    always_comb begin
        for (int i = 0; i < N; i++) begin
            din_g[i] = in_valid ? din[i] : '0;
        end
    end

    generate
        for (genvar i = 0; i < N; i++) begin : G_IN
            assign stage[0][i] = din_g[i];
        end

        for (genvar level = 1; level <= DEPTH; level++) begin : G_LEVELS
            localparam int DIST = 2 ** (DEPTH - level);
            localparam int SEG_SIZE = 2 * DIST;

            for (genvar idx = 0; idx < N; idx++) begin : G_IDX
                if ((idx % SEG_SIZE) < DIST) begin : G_A
                    // A-side output (min by key)
                    wire swap = (stage[level-1][idx][KEY_W-1:0] < stage[level-1][idx+DIST][KEY_W-1:0]);
                    assign stage[level][idx] = swap ? stage[level-1][idx] : stage[level-1][idx+DIST];
                end
                else if ((idx % SEG_SIZE) >= DIST) begin : G_B
                    // B-side output (max by key)
                    localparam int A_IDX = idx - DIST;
                    wire swap = (stage[level-1][A_IDX][KEY_W-1:0] < stage[level-1][idx][KEY_W-1:0]);
                    assign stage[level][idx] = swap ? stage[level-1][idx] : stage[level-1][A_IDX];
                end
            end
        end

        for (genvar i = 0; i < N; i++) begin : G_OUT
            assign dout_comb[i] = stage[DEPTH][i];
        end
    endgenerate

    // =========================================================================
    // 1-cycle latency for valid + data
    // =========================================================================
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            out_valid <= 1'b0;
            dout      <= '0;
        end
        else begin
            out_valid <= in_valid;
            if (in_valid) begin
                dout <= dout_comb;
            end
        end
    end

endmodule

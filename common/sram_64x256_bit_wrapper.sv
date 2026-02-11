module sram_64x256_bit_wrapper #(
    parameter DATA_WIDTH = 256,  // 地址宽度参数
    parameter ADDR_WIDTH = 7,    // 地址宽度参数
    parameter ADDR_SPACE = 64    // 地址空间参数
) (
    // 写端口
    input                  clk_w,   // 时钟输入
    input [ADDR_WIDTH-1:0] addr_w,  // 写地址输入
    input [DATA_WIDTH-1:0] din_w,   // 写数据输入
    input [DATA_WIDTH-1:0] mask_w,  // 写掩码输入
    input                  ce_w,    // 写使能输入 (低有效)
    input                  en_w,    // 写使能输入 (低有效)

    // 读端口
    input                         clk_r,   // 时钟输入
    input        [ADDR_WIDTH-1:0] addr_r,  // 读地址输入
    input                         ce_r,    // 读使能输入 (低有效)
    input                         en_r,    // 读使能输入 (低有效)
    output logic [DATA_WIDTH-1:0] dout_r   // 读数据输出 
);
    logic [ADDR_WIDTH-1:0] addr_w_2;
    logic [ADDR_WIDTH-1:0] addr_r_2;
    assign addr_w_2 = {addr_w};
    assign addr_r_2 = {addr_r};
    parameter BLOCK_NUM = 16;
    // 将512位分成4个128位分块
    logic [BLOCK_NUM-1:0][128-1:0] sram_din_w;
    always @(*) begin
        for (int i = 0; i < BLOCK_NUM - 1; i = i + 1) begin
            sram_din_w[i] = din_w[128*(i+1)-1-:128];
        end
    end
    // 分割写掩码
    logic [BLOCK_NUM-1:0][128-1:0] sram_mask_w;
    always @(*) begin
        for (int i = 0; i < BLOCK_NUM; i = i + 1) begin
            sram_mask_w[i] = mask_w[128*(i+1)-1-:128];
        end
    end

    logic [BLOCK_NUM-1:0][128-1:0] sram_dout_r;
    always @(*) begin
        for (int i = 0; i < BLOCK_NUM; i = i + 1) begin
            dout_r[128*(i+1)-1-:128] = sram_dout_r[i];
        end
    end
    generate
        for (genvar k = 0; k < BLOCK_NUM; k = k + 1) begin
            upddpsramt_64x128 sram_degree (
                .RTSEL(2'b00),
                .WTSEL(2'b00),
                .PTSEL(2'b00),
                .AA   (addr_w_2),
                .DA   (sram_din_w[k]),
                .WEBA (en_w),
                .CEBA (ce_w),
                .CLK  (clk_w),
                .AB   (addr_r_2),
                .DB   (128'd0),
                .WEBB (en_r),
                .CEBB (ce_r),
                .QA   (),
                .QB   (sram_dout_r[k])
            );
        end
    endgenerate
    // module upddpsramf_32x128
    //     (
    //            RTSEL,
    //            WTSEL,
    //            PTSEL,
    //     AA,
    //     DA,
    //     WEBA,CEBA,CLK,
    //     AB,
    //     DB,
    //     WEBB,CEBB,
    //     VDD,
    //     VSS,
    //     QA,
    //     QB
    //   );
endmodule

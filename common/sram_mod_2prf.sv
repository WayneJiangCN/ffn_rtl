// **********************************************************
// * Author : Wangxl
// * Email : wangxl@fvchip.com
// * Create time : 2023-04-14
// * Last modified : 2023-04-14
// *
// * Filename : sram_mod_2prf.v
// * Description : v1.0
// * Copyright (c) : FvChip 2023. All rights reserved.
// **********************************************************

module sram_mod_2prf #(
    parameter ADDR_WIDTH = 10,   // Address width parameter
    parameter DATA_WIDTH = 8,    // Data width parameter
    parameter ADDR_SPACE = 1024
)  // Address space parameter
(
    input                       clk_w,   // Clock input
    input      [ADDR_WIDTH-1:0] addr_w,  // Write address input
    input      [DATA_WIDTH-1:0] din_w,   // Write data input
    input      [DATA_WIDTH-1:0] mask_w,
    input                       ce_w,    // Write chip enable input (low-active)
    input                       en_w,    // Write enable input (low-active)
    input                       clk_r,   // Clock input
    input      [ADDR_WIDTH-1:0] addr_r,  // Read address input
    input                       ce_r,    // Read chip enable input (low-active)
    input                       en_r,    // Read enable input (low-active)
    output reg [DATA_WIDTH-1:0] dout_r   // Read data output
);

  reg [DATA_WIDTH-1:0] memory[ADDR_SPACE-1:0];  // Declare memory array
`ifndef SYNTHESIS
  initial begin
    for (int i = 0; i < ADDR_SPACE; i++) begin
      memory[i] = {DATA_WIDTH{1'b0}};  // 仿真初始化为 0（综合时忽略）
    end
  end
`endif
  always @(posedge clk_w) begin
    if (!ce_w) begin  // if chip enable is low (active low)
      if (!en_w) begin  // if write enable is low (active low)
        // memory[addr_w] <= din_w ; // Write data to memory at the specified address and bit position
        memory[addr_w] <= (memory[addr_w] & ~mask_w) | (din_w & mask_w);
      end else;
    end else;
  end

  always @(posedge clk_r) begin
    if (!ce_r && !en_r) begin  // Check if read chip enable
      dout_r <= memory[addr_r];

      if (!ce_w && !en_w && addr_w == addr_r) begin
        //Waring: if reading and writing same address
        //$display("Waring: 2prf sram reading and writing same address at time:  %.1f ns", $time);
      end
    end
  end

endmodule

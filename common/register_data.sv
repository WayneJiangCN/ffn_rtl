//`define rst_n_data
//`define soft_rst_data
`define clk_en_data 

module register_data #(
    parameter N = 8
) (
    input         clk,
    input         rst_n,
    input         soft_rst,
    input         clk_en,
    input [N-1:0] data_in,

    output reg [N-1:0] data_out
);



    wire d_rst_n, d_soft_rst, d_clk_en;

`ifdef rst_n_data
    assign d_rst_n = rst_n;
`else
    assign d_rst_n = 1'b1;
`endif

`ifdef soft_rst_data
    assign d_soft_rst = soft_rst;
`else
    assign d_soft_rst = 1'b0;
`endif

`ifdef clk_en_data
    assign d_clk_en = clk_en;
`else
    assign d_clk_en = 1'b1;
`endif


    always @(posedge clk or negedge d_rst_n) begin
        if (~d_rst_n) data_out <= {N{1'b0}};
        else if (d_soft_rst) data_out <= {N{1'b0}};
        else if (d_clk_en) data_out <= data_in;
    end
endmodule

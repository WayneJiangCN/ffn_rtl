module mul_array #(
    parameter int DW = 16  // Data width for fixed-point numbers
) (
    input logic clk,
    input logic rst_n,

    // Input data interface
    input logic          data_in_vld,
    input logic [DW-1:0] a,
    input logic [DW-1:0] b,

    // Output data interface
    output logic            data_out_vld,
    output logic [2*DW-1:0] out
);

    // 定点乘法信号
    logic signed [DW-1:0] a_s, b_s;
    logic signed [2*DW-1:0] product_c;
    assign a_s       = a;
    assign b_s       = b;
    assign product_c = {{DW{a_s[DW-1]}}, a_s} * {{DW{b_s[DW-1]}}, b_s};

    // 定点输出寄存
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            data_out_vld <= 1'b0;
            out          <= '0;
        end
        else begin
            data_out_vld <= data_in_vld;
            out          <= product_c;
        end
    end

endmodule

module adder_array #(
    parameter int DW = 16  // Data width for integers
) (
    input logic clk,
    input logic rst_n,
    input logic data_in_vld, // Valid signal for input a

    // Input data interface
    input logic [DW-1:0] a,  // Second operand (int16)
    input logic [DW-1:0] b,  // Third operand (int16)

    // Output data interface
    output logic        data_out_vld,
    output logic [DW:0] out            // Result (int16)
);

    // Internal signals for single-stage pipeline
    logic        result_vld;
    logic [DW:0] result_data;

    assign result_data  = {a[DW-1], a} + {b[DW-1], b};

    assign data_out_vld = data_in_vld;
    assign out          = result_data;

    // end

    // // Single-stage output register
    // always_ff @(posedge clk or negedge rst_n) begin
    //     if (!rst_n) begin
    //         data_out_vld <= 1'b0;
    //         out          <= '0;
    //     end else begin
    //         data_out_vld <= result_vld;
    //         out          <= result_data;
    //     end
    // end   



endmodule

module cmp_swap #(
    parameter W     = 32,  // 数据宽度
    parameter KEY_W = 5    // 比较 key 的位宽 (din[KEY_W-1:0])
) (
    input  logic [W-1:0] in_a,
    input  logic [W-1:0] in_b,
    output logic [W-1:0] out_a,
    output logic [W-1:0] out_b
);

    wire swap = (in_a[KEY_W-1:0] < in_b[KEY_W-1:0]);

    assign out_a = swap ? in_a : in_b;
    assign out_b = swap ? in_b : in_a;

endmodule

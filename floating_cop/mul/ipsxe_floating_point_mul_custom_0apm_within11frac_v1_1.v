//////////////////////////////////////////////////////////////////////////////
//
// Copyright (c) 2014 PANGO MICROSYSTEMS, INC
// ALL RIGHTS REVERVED.
//
// THE SOURCE CODE CONTAINED HEREIN IS PROPRIETARY TO PANGO MICROSYSTEMS, INC.
// IT SHALL NOT BE REPRODUCED OR DISCLOSED IN WHOLE OR IN PART OR USED BY
// PARTIES WITHOUT WRITTEN AUTHORIZATION FROM THE OWNER.
//
//////////////////////////////////////////////////////////////////////////////
//
// Library:
// Filename:float_mul.v
// Function: c=a*b
//
//////////////////////////////////////////////////////////////////////////////
`timescale 1ns / 1ns

module ipsxe_floating_point_mul_custom_0apm_within11frac_v1_1 #(
    parameter EXPONENT_LENTH = 5,
    SIGNIFICANT_LENTH = 10,
    APM_USAGE = 0
) (
    i_clk,
    i_rst_n,
    i_aclken,
    i_axis_or_ab_tvalid,
    i_axis_a_tdata,
    i_axis_b_tdata,

    o_axis_result_tdata,
    o_axis_result_tvalid
);


    localparam LENTH = 1 + EXPONENT_LENTH + SIGNIFICANT_LENTH;
    localparam FRACTION_LENTH = 1 + SIGNIFICANT_LENTH;
    //In this case, the situation is no apm usage, the apm number is 0, the fractional bits ranges from 6-11.


    input i_clk;
    input i_aclken;
    input i_rst_n;
    input i_axis_or_ab_tvalid;
    input [LENTH-1:0] i_axis_a_tdata;
    input [LENTH-1:0] i_axis_b_tdata;

    output [LENTH-1:0] o_axis_result_tdata;
    output o_axis_result_tvalid;

    wire [SIGNIFICANT_LENTH:0] mul_op1, mul_op2;  //operators for mul

    //significand bit for input float a\b and output float o
    wire [SIGNIFICANT_LENTH-1:0] sign_a, sign_b;
    wire [SIGNIFICANT_LENTH:0] sign_o_temp, sign_o;
    //sign bit for input float a\b and output float o
    wire s_a, s_b, s_o;
    //exponent bit for input float a\b and output float o
    wire [EXPONENT_LENTH-1:0] exp_a, exp_b, exp_o;

    //the principle of the multiply process
    wire [                    1:0] inte;  //integer
    wire [                   23:0] mul_moduled;
    wire [2*SIGNIFICANT_LENTH+3:0] mul  /*synthesis syn_dspstyle = "logic" */;
    wire [  SIGNIFICANT_LENTH-1:0] dec;  //actual decimal part
    wire guard_bit, round_bit, sticky_bit;  //rounding bits
    wire                    carry_compensate;  //compensate the carry forward bit in the next stage

    //flow declare
    wire [EXPONENT_LENTH:0] flow_temp;  //temporary flow calculation
    wire [EXPONENT_LENTH:0] flow;  //correct exponent

    //zero input/output detect
    wire zero_a, zero_b;
    wire             underflow_check;

    //output result
    reg  [LENTH-1:0] o_axis_result_tdata;
    reg              o_axis_result_tvalid;

    wire a_inf, a_nan;
    wire b_inf, b_nan;

    wire [EXPONENT_LENTH:0] exp_sum;

    //The floating point multiplier first intercepts the corresponding parts of the two input floating point numbers into sign bits, exponent bits and tail bits respectively.
    assign s_a = i_axis_a_tdata[LENTH-1];
    assign exp_a = i_axis_a_tdata[LENTH-2:LENTH-EXPONENT_LENTH-1];
    assign sign_a = i_axis_a_tdata[SIGNIFICANT_LENTH-1:0];

    assign s_b = i_axis_b_tdata[LENTH-1];
    assign exp_b = i_axis_b_tdata[LENTH-2:LENTH-EXPONENT_LENTH-1];
    assign sign_b = i_axis_b_tdata[SIGNIFICANT_LENTH-1:0];

    assign exp_sum = exp_b + exp_a;
    assign flow_temp = i_axis_or_ab_tvalid ? exp_sum - {(EXPONENT_LENTH - 1) {1'b1}} : 0;
    assign underflow_check = i_axis_or_ab_tvalid?exp_sum >= {(EXPONENT_LENTH-1){1'b1}}? 1'b1:1'b0:0;
    assign s_o = s_a ^ s_b;
    assign a_nan = (exp_a == {(EXPONENT_LENTH) {1'b1}} & sign_a != 0);
    assign b_nan = (exp_b == {(EXPONENT_LENTH) {1'b1}} & sign_b != 0);
    assign a_inf = (exp_a == {(EXPONENT_LENTH) {1'b1}} & sign_a == 0);
    assign b_inf = (exp_b == {(EXPONENT_LENTH) {1'b1}} & sign_b == 0);
    assign zero_a = exp_a == 0;
    assign zero_b = exp_b == 0;

    //-------------------begin mul----------------
    assign mul_op1 = {1'b1, sign_a};
    assign mul_op2 = {1'b1, sign_b};
    // mult12x12 u_mult12x12 (
    //     .i_clk    (i_clk),
    //     .i_rstn   (i_rst_n),
    //     .i_multa  ({1'b0, mul_op1}),  // Multiplicand 
    //     .neg      (neg),
    //     .zero     (zero),
    //     .one      (one),
    //     .two      (two),
    //     .o_product(mul_moduled)
    // );
    assign mul_moduled = mul_op1 * mul_op2;



    assign mul = mul_moduled[2*SIGNIFICANT_LENTH+3:0];

    assign dec = mul[2*SIGNIFICANT_LENTH-1:SIGNIFICANT_LENTH];
    assign inte = mul[2*SIGNIFICANT_LENTH+3:2*SIGNIFICANT_LENTH];

    assign guard_bit = inte[1] ? dec[1] : dec[0];  //LSB of the result
    assign round_bit = inte[1] ? dec[0] : mul[SIGNIFICANT_LENTH-1];  //1st removed bit
    assign sticky_bit = inte[1]?(|mul[SIGNIFICANT_LENTH-1:0]):(|mul[SIGNIFICANT_LENTH-2:0]);//OR for the remained bits


    assign flow = flow_temp + inte[1];
    assign carry_compensate = (sticky_bit & round_bit) | (guard_bit & round_bit & (!sticky_bit));
    assign sign_o_temp = inte[1]?{inte[0],dec[SIGNIFICANT_LENTH-1:1]}:dec[SIGNIFICANT_LENTH-1:0];


    assign sign_o = sign_o_temp + carry_compensate;
    assign exp_o = flow[EXPONENT_LENTH-1:0]=={(EXPONENT_LENTH){1'b1}}?{(EXPONENT_LENTH){1'b1}}:flow[EXPONENT_LENTH-1:0]+sign_o[SIGNIFICANT_LENTH];

    // Output valid signal follows input valid signal
    assign o_axis_result_tvalid = i_axis_or_ab_tvalid;

    always @(*) begin : blk_result_calculation
        if (a_nan | b_nan) begin  //a or b is nan
            o_axis_result_tdata = {
                1'b0, {EXPONENT_LENTH{1'b1}}, 1'b1, {(SIGNIFICANT_LENTH - 1) {1'b0}}
            };
        end
        else if (zero_a & b_inf) begin  //0 * inf = nan
            o_axis_result_tdata = {
                1'b0, {EXPONENT_LENTH{1'b1}}, 1'b1, {(SIGNIFICANT_LENTH - 1) {1'b0}}
            };
        end
        else if (zero_b & a_inf) begin  //0 * inf = nan
            o_axis_result_tdata = {
                1'b0, {EXPONENT_LENTH{1'b1}}, 1'b1, {(SIGNIFICANT_LENTH - 1) {1'b0}}
            };
        end
        else if (zero_a | zero_b) begin  //a or b is 0
            o_axis_result_tdata = {s_o, {(LENTH - 1) {1'b0}}};
        end
        else if (a_inf | b_inf) begin  //a or b is inf
            o_axis_result_tdata = {s_o, {EXPONENT_LENTH{1'b1}}, {(SIGNIFICANT_LENTH) {1'b0}}};
        end
        else if (underflow_check&(&exp_o|flow[EXPONENT_LENTH]))begin//sum>127 and 1 --->overflow
            o_axis_result_tdata = {s_o, {EXPONENT_LENTH{1'b1}}, {(SIGNIFICANT_LENTH) {1'b0}}};
        end
        else if ((~underflow_check) | exp_o == 0) begin  //underflow
            o_axis_result_tdata = {s_o, {(LENTH - 1) {1'b0}}};
        end
        else begin  //normal cases
            o_axis_result_tdata = {s_o, exp_o, sign_o[SIGNIFICANT_LENTH-1:0]};
        end
    end

    //Direct output without register
    // o_axis_result_tdata is assigned in the always block
endmodule

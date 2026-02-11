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
// Filename:ipsxe_floating_point_addsub_v1_0.v
// Function: p=a+/-b
//
//////////////////////////////////////////////////////////////////////////////
`timescale 1ns / 1ns

module ipsxe_floating_point_addsub_16bit_v1_1 #(
    parameter E = 5,
    parameter F = 11,
    parameter APM_USAGE = 0,
    parameter RNE = 11,
    parameter LATENCY_CONFIG = 0
) (
    input                i_aclk,
    input                i_rst_n,
    input                i_axis_aboperation_tvalid,
    input      [E+F-1:0] i_axis_a_tdata,
    input      [E+F-1:0] i_axis_b_tdata,
    output reg [E+F-1:0] o_axis_result_tdata,
    output reg           o_axis_result_tvalid
);

    localparam int LENTH = E + F;

    wire [F-2:0] sign_a = i_axis_a_tdata[F-2:0];
    wire [F-2:0] sign_b = i_axis_b_tdata[F-2:0];
    wire [E-1:0] exp_a = i_axis_a_tdata[E+F-2:F-1];
    wire [E-1:0] exp_b = i_axis_b_tdata[E+F-2:F-1];
    wire s_a = i_axis_a_tdata[LENTH-1];
    wire s_b = i_axis_b_tdata[LENTH-1];

    wire op_sel = 1'b0;
    wire s_b_eff = s_b ^ op_sel;

    wire a_or_b_nan = (((exp_a == {E{1'b1}}) & (|sign_a)) | ((exp_b == {E{1'b1}}) & (|sign_b)));
    wire a_inf = (exp_a == {E{1'b1}}) & (~(|sign_a));
    wire b_inf = (exp_b == {E{1'b1}}) & (~(|sign_b));

    wire is_input_a_zero = ~(|exp_a);
    wire is_input_b_zero = ~(|exp_b);
    wire a_or_b_zero = is_input_a_zero ^ is_input_b_zero;

    wire a_g_b = {exp_a, sign_a} >= {exp_b, sign_b};
    wire [E-1:0] exp_diff = a_g_b ? (exp_a - exp_b) : (exp_b - exp_a);
    wire [E-1:0] exp_buffer = a_g_b ? exp_a : exp_b;

    reg [F-2+RNE+1:0] sign_exp_bigger;
    reg [F-2+RNE+1:0] sign_exp_smaller;
    reg [F-2+RNE+1:0] sign_exp_smaller_shift;

    reg [F+RNE-1:0] sign_shift_1;
    reg [F+RNE-1:0] sign_shift_2;
    reg [F+RNE-1:0] sign_shift_4;
    reg [F+RNE-1:0] sign_shift_8;
    reg [F+RNE-1:0] sign_shift_16;

    reg [F+RNE:0] sign_buffer;
    reg s_o;
    reg a_and_b_zero;
    reg check_invalid;

    wire a_b_same = (exp_diff == 0) & (sign_a == sign_b);
    wire same_sign_effective = (s_a == s_b_eff);

    always @(*) begin : mantissa_prepare
        if (a_g_b) begin
            sign_exp_bigger  = {1'b1, sign_a, {RNE{1'b0}}};
            sign_exp_smaller = a_or_b_zero ? {(F + RNE - 1) {1'b0}} : {1'b1, sign_b, {RNE{1'b0}}};
        end
        else begin
            sign_exp_bigger  = {1'b1, sign_b, {RNE{1'b0}}};
            sign_exp_smaller = a_or_b_zero ? {(F + RNE - 1) {1'b0}} : {1'b1, sign_a, {RNE{1'b0}}};
        end
    end

    always @(*) begin : align_smaller
        sign_shift_1           = exp_diff[0] ? (sign_exp_smaller >> 1) : sign_exp_smaller;
        sign_shift_2           = exp_diff[1] ? (sign_shift_1 >> 2) : sign_shift_1;
        sign_shift_4           = exp_diff[2] ? (sign_shift_2 >> 4) : sign_shift_2;
        sign_shift_8           = exp_diff[3] ? (sign_shift_4 >> 8) : sign_shift_4;
        sign_shift_16          = exp_diff[4] ? (sign_shift_8 >> 16) : sign_shift_8;
        sign_exp_smaller_shift = sign_shift_16;
    end

    always @(*) begin : addsub_core
        check_invalid = 1'b0;
        a_and_b_zero  = 1'b0;

        if (is_input_a_zero & is_input_b_zero) begin
            sign_buffer = '0;
            s_o = s_a & s_b_eff;
            a_and_b_zero = 1'b1;
        end
        else if (same_sign_effective) begin
            sign_buffer = sign_exp_bigger + sign_exp_smaller_shift;
            s_o = s_a;
        end
        else begin
            sign_buffer = sign_exp_bigger - sign_exp_smaller_shift;
            s_o = a_b_same ? 1'b0 : (a_g_b ? s_a : s_b_eff);
            a_and_b_zero = a_b_same;
            check_invalid = a_inf & b_inf;
        end
    end

    wire [F+RNE:0] find_one = i_axis_aboperation_tvalid ? sign_buffer : '0;
    reg  [    4:0] fst_one_index;

    always @(*) begin : find_first_one
        fst_one_index = '0;
        for (int idx = F + RNE; idx >= 0; idx = idx - 1) begin
            if ((find_one[idx] == 1'b1) && (fst_one_index == '0)) begin
                fst_one_index = idx[4:0];
            end
        end
    end

    wire [4:0] lenth_diff = (F + RNE + 1) - fst_one_index;
    wire [F+RNE:0] sign_out_before_rounding_buffer = find_one << lenth_diff;
    wire [F+RNE-2:0] sign_out_before_rounding = sign_out_before_rounding_buffer[F+RNE:2];

    wire guard_bit = sign_out_before_rounding[RNE];
    wire round_bit = sign_out_before_rounding[RNE-1];
    wire sticky_bit = |sign_out_before_rounding[RNE-2:0];

    wire carry_compensate = round_bit & (sticky_bit | guard_bit);
    wire [F-2:0] sign_out = carry_compensate
                          ? (sign_out_before_rounding[F+RNE-2:RNE] + 1'b1)
                          : sign_out_before_rounding[F+RNE-2:RNE];

    wire sign_buffer_carry = sign_buffer[F+RNE];
    wire exp_carry = carry_compensate & (&sign_out_before_rounding[F+RNE-2:RNE]);
    wire exp_carry_in = exp_carry | sign_buffer_carry;
    wire [4:0] lenth_diff_shift = (lenth_diff > 2) ? (lenth_diff - 2) : 0;

    reg [E:0] exp_out;
    always @(*) begin : exp_obtainer
        if (exp_buffer <= lenth_diff_shift[E-1:0]) begin
            exp_out = '0;
        end
        else if (exp_carry_in) begin
            exp_out = exp_buffer + 1'b1 - lenth_diff_shift[E-1:0];
        end
        else begin
            exp_out = exp_buffer - lenth_diff_shift[E-1:0];
        end
    end

    always @(*) begin : output_pack
        o_axis_result_tvalid = i_axis_aboperation_tvalid;

        if (a_or_b_nan) begin
            o_axis_result_tdata = {1'b0, {E{1'b1}}, 1'b1, {(F - 2) {1'b0}}};
        end
        else if (a_inf & (~b_inf)) begin
            o_axis_result_tdata = {s_a, {E{1'b1}}, {(F - 1) {1'b0}}};
        end
        else if ((~a_inf) & b_inf) begin
            o_axis_result_tdata = {s_b_eff, {E{1'b1}}, {(F - 1) {1'b0}}};
        end
        else if (a_inf & b_inf) begin
            if (same_sign_effective) begin
                o_axis_result_tdata = {s_a, {E{1'b1}}, {(F - 1) {1'b0}}};
            end
            else begin
                o_axis_result_tdata = {1'b0, {E{1'b1}}, 1'b1, {(F - 2) {1'b0}}};
            end
        end
        else if (&exp_out[E-1:0]) begin
            o_axis_result_tdata = {s_o, {E{1'b1}}, {(F - 1) {1'b0}}};
        end
        else if ((!a_and_b_zero) & (exp_out == 0)) begin
            o_axis_result_tdata = {s_o, {E{1'b0}}, {(F - 1) {1'b0}}};
        end
        else begin
            o_axis_result_tdata = {s_o, exp_out[E-1:0], sign_out};
        end
    end

    wire _unused_ok = i_aclk ^ i_rst_n ^ APM_USAGE[0] ^ LATENCY_CONFIG[0] ^ check_invalid;

endmodule

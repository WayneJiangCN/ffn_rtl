`ifndef __DEFINES_SVH
`define __DEFINES_SVH

`include "addr.svh"

package defines;

    //Design Compile define
    `define SIMULATION 0
    // `define SYNTHESIS  1
    `define VS 24 //vertex_num_size


    `define WORD_SIZE 16

    `define NUM_CHANNELS 8
    `define NUM_CORES 8
    `define NUM_THREAD 16


    `define DRAM_BURST_SIZE 64
    `define BITMAP_WIDTH 32
    `define FEATURE_ALU_NUM 1


    `define NUM_SYS 8
    `define WEIHGT_NUM 64
    `define SYS_OUT_NUM 128

    //dram_arb
    `define DRAM_ARB_RD_CH 6
    `define DRAM_ARB_WR_CH 2
    `define DRAM_ARB_FIFO_DEPTH 16
    `define WR_NUM 2
    `define RD_NUM 8
    `define RDY_CNT 32


    parameter FEATURE_WIDTH = 2048;
    parameter WEIGHT_WIDTH = `WEIHGT_NUM * 32;
    parameter SYS_OUT_WIDTH = `SYS_OUT_NUM * 32;
    parameter SYS_OUT_NUM_LOG = $clog2(`SYS_OUT_NUM);

    parameter DRAM_BURST_WIDTH = `DRAM_BURST_SIZE * `WORD_SIZE;
    parameter BMP_SEG_WIDTH = `BITMAP_WIDTH / 4;


endpackage : defines

`endif

// SPDX-License-Identifier: GPL-2.0-or-later
//
// Copyright (C) 2026 Eivind Bøhler

// =============================================================================
// pcm_engine_stub.sv — placeholder device under test.
//
// This module implements the PORT LIST and the HANDSHAKES of
// ../port-contract.md and nothing else: it accepts commands, goes busy, fetches
// two wave bytes per tick, and completes ticks with a tick_done pulse. It
// computes NO audio and keeps NO state, so it fails essentially every vector.
//
// Its purpose is to let the harness be built and validated before an
// implementation exists, and to give an implementer a compiling skeleton with
// the right pins to start from. Replace it:
//
//     make DUT=/path/to/your_engine.sv VECTORS=../vectors
//
// The replacement must be named pcm_engine and expose exactly these ports.
// =============================================================================

module pcm_engine #(parameter bit MK1 = 1'b1) (
    input  logic               clk,
    input  logic               rst_n,

    input  logic  [1:0]        cmd,
    input  logic  [5:0]        addr,
    input  logic  [7:0]        wdata,
    output logic  [7:0]        rdata,
    output logic               cmd_busy,
    output logic               tick_done,
    output logic               irq_line,
    output logic [63:0]        cycle_count,

    output logic signed [31:0] samp_l0,
    output logic signed [31:0] samp_r0,
    output logic signed [31:0] samp_l1,
    output logic signed [31:0] samp_r1,
    output logic  [1:0]        samp_n,

    output logic               wv_req,
    output logic [23:0]        wv_a,
    output logic  [4:0]        wv_slot,
    input  logic  [7:0]        wv_data,
    input  logic               wv_ack,

    input  logic               rom_we,
    input  logic  [1:0]        rom_sel,
    input  logic [20:0]        rom_addr,
    input  logic  [7:0]        rom_data,

    output logic [63:0]        state_hash,
    input  logic  [4:0]        dbg_slot,
    input  logic  [3:0]        dbg_idx,
    output logic [31:0]        dbg_state32,
    output logic [15:0]        dbg_state16,
    output logic signed [31:0] dbg_mix_l,
    output logic signed [31:0] dbg_mix_r,
    output logic signed [31:0] dbg_fx0,
    output logic signed [31:0] dbg_fx1,
    output logic  [1:0]        dbg_section
);

    // the reserved loader port is ignored, per the contract
    wire _unused = &{1'b0, rom_we, rom_sel, rom_addr, rom_data,
                     dbg_slot, dbg_idx, addr, wdata, MK1, 1'b0};

    typedef enum logic [2:0] { S_INIT, S_IDLE, S_F0, S_F1, S_DONE } state_e;
    state_e st;

    logic [7:0]  init_cnt;
    logic [7:0]  b0, b1;

    assign cmd_busy    = (st != S_IDLE);
    assign wv_req      = (st == S_F0) || (st == S_F1);
    assign wv_a        = (st == S_F0) ? 24'h000000 : 24'h000001;
    assign wv_slot     = 5'd0;
    assign dbg_section = (st == S_F0 || st == S_F1) ? 2'd2 : 2'd0;

    // no architectural state to digest
    assign state_hash  = 64'd0;
    assign dbg_state32 = 32'd0;
    assign dbg_state16 = 16'd0;
    // proof-of-plumbing: the bytes the harness served on the fetch port
    assign dbg_mix_l   = signed'({16'd0, b1, b0});
    assign dbg_mix_r   = 32'sd0;
    assign dbg_fx0     = 32'sd0;
    assign dbg_fx1     = 32'sd0;

    always_ff @(posedge clk) begin
        tick_done <= 1'b0;
        if (!rst_n) begin
            st <= S_INIT; init_cnt <= 8'd0;
            rdata <= 8'd0; irq_line <= 1'b0; cycle_count <= 64'd0;
            samp_l0 <= '0; samp_r0 <= '0; samp_l1 <= '0; samp_r1 <= '0;
            samp_n <= 2'd0; b0 <= 8'd0; b1 <= 8'd0;
        end else begin
            case (st)
                S_INIT: begin
                    // a short stand-in for the initialisation interval
                    if (init_cnt == 8'd15) st <= S_IDLE;
                    init_cnt <= init_cnt + 8'd1;
                end
                S_IDLE: begin
                    case (cmd)
                        2'd1: ;                       // write: accepted, discarded
                        2'd2: rdata <= 8'd0;          // read: always zero
                        2'd3: st <= S_F0;             // tick: start the sequence
                        default: ;
                    endcase
                end
                S_F0: if (wv_ack) begin b0 <= wv_data; st <= S_F1; end
                S_F1: if (wv_ack) begin b1 <= wv_data; st <= S_DONE; end
                S_DONE: begin
                    samp_n    <= 2'd1;
                    samp_l0   <= '0;
                    samp_r0   <= '0;
                    tick_done <= 1'b1;
                    st        <= S_IDLE;
                end
                default: st <= S_IDLE;
            endcase
        end
    end
endmodule

// SPDX-License-Identifier: GPL-2.0-or-later
//
// Copyright (C) 2026 Eivind Bøhler
//
// Derived from the PCM chip emulation in Nuked-SC55,
// https://github.com/jcmoyer/Nuked-SC55. The interpolation table
// comes from its source code:
//   Copyright (C) 2021, 2024 nukeykt
//   Modified by J.C. Moyer
//
// This program is free software; you can redistribute it and/or
// modify it under the terms of the GNU General Public License
// as published by the Free Software Foundation; either version 2
// of the License, or (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.

// ===========================================================================
// pcm_engine — SC-55 mk1 PCM / synthesis ASIC
//
// Implements the pin contract of port-contract.md and the datapath of
// regmap.md, math-pitch.md, math-filter.md, math-envelope.md, math-mixer.md,
// math-effects.md and quirks.md.  Section references in comments name those
// documents (S<n> is that document's own section numbering).
//
// One clock, one flat service FSM walking the schedule the part walks:
// output stage, rotation counter, depth pair, the two bus intakes with the
// swept-gain envelope between them, then N voice slot-times, each carrying
// one effect-return injection, one effect transaction group and one voice.
//
// Storage patterns (chosen for clean mapping on XC7S50):
//   rf20 / rf16  paged register files — asynchronous read, synchronous write
//                (distributed RAM), used consistently for both files.
//   dmem         16384 x 16 delay memory — synchronous read, synchronous
//                write, registered address (block RAM).
// ===========================================================================

module pcm_engine #(parameter bit MK1 = 1'b1) (
    // ---- clock / reset -------------------------------------------------
    input  logic               clk,
    input  logic               rst_n,

    // ---- host command port ---------------------------------------------
    input  logic  [1:0]        cmd,
    input  logic  [5:0]        addr,
    input  logic  [7:0]        wdata,
    output logic  [7:0]        rdata,
    output logic               cmd_busy,
    output logic               tick_done,
    output logic               irq_line,
    output logic [63:0]        cycle_count,

    // ---- audio frame port ------------------------------------------------
    output logic signed [31:0] samp_l0,
    output logic signed [31:0] samp_r0,
    output logic signed [31:0] samp_l1,
    output logic signed [31:0] samp_r1,
    output logic  [1:0]        samp_n,

    // ---- external wave memory fetch --------------------------------------
    output logic               wv_req,
    output logic [23:0]        wv_a,
    output logic  [4:0]        wv_slot,
    input  logic  [7:0]        wv_data,
    input  logic               wv_ack,

    // ---- reserved loader port — ignored entirely (S8.1) ------------------
    input  logic               rom_we,
    input  logic  [1:0]        rom_sel,
    input  logic [20:0]        rom_addr,
    input  logic  [7:0]        rom_data,

    // ---- observability ---------------------------------------------------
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

// Generated from math-pitch.md S9.1 by model/lut.py — do not edit by hand.
// Interpolation coefficient table: 3 columns x 128 entries, unsigned 12-bit.
localparam logic [11:0] INTERP_LUT [0:2][0:127] = '{
    '{
        12'd3385, 12'd3401, 12'd3417, 12'd3432, 12'd3448, 12'd3463, 12'd3478, 12'd3492,
        12'd3506, 12'd3521, 12'd3534, 12'd3548, 12'd3562, 12'd3575, 12'd3588, 12'd3601,
        12'd3614, 12'd3626, 12'd3638, 12'd3650, 12'd3662, 12'd3673, 12'd3685, 12'd3696,
        12'd3707, 12'd3718, 12'd3728, 12'd3739, 12'd3749, 12'd3759, 12'd3768, 12'd3778,
        12'd3787, 12'd3796, 12'd3805, 12'd3814, 12'd3823, 12'd3831, 12'd3839, 12'd3847,
        12'd3855, 12'd3863, 12'd3870, 12'd3878, 12'd3885, 12'd3892, 12'd3899, 12'd3905,
        12'd3912, 12'd3918, 12'd3924, 12'd3930, 12'd3936, 12'd3942, 12'd3948, 12'd3953,
        12'd3958, 12'd3963, 12'd3968, 12'd3973, 12'd3978, 12'd3983, 12'd3987, 12'd3991,
        12'd3995, 12'd4000, 12'd4004, 12'd4007, 12'd4011, 12'd4015, 12'd4018, 12'd4022,
        12'd4025, 12'd4028, 12'd4031, 12'd4034, 12'd4037, 12'd4040, 12'd4042, 12'd4045,
        12'd4047, 12'd4050, 12'd4052, 12'd4054, 12'd4057, 12'd4059, 12'd4061, 12'd4063,
        12'd4064, 12'd4066, 12'd4068, 12'd4070, 12'd4071, 12'd4073, 12'd4074, 12'd4076,
        12'd4077, 12'd4078, 12'd4079, 12'd4081, 12'd4082, 12'd4083, 12'd4084, 12'd4085,
        12'd4086, 12'd4086, 12'd4087, 12'd4088, 12'd4089, 12'd4089, 12'd4090, 12'd4091,
        12'd4091, 12'd4092, 12'd4092, 12'd4093, 12'd4093, 12'd4094, 12'd4094, 12'd4094,
        12'd4094, 12'd4095, 12'd4095, 12'd4095, 12'd4095, 12'd4095, 12'd4095, 12'd4095
    },
    '{
        12'd710, 12'd726, 12'd742, 12'd758, 12'd775, 12'd792, 12'd809, 12'd826,
        12'd844, 12'd861, 12'd879, 12'd897, 12'd915, 12'd933, 12'd952, 12'd971,
        12'd990, 12'd1009, 12'd1028, 12'd1047, 12'd1067, 12'd1087, 12'd1106, 12'd1126,
        12'd1147, 12'd1167, 12'd1188, 12'd1208, 12'd1229, 12'd1250, 12'd1271, 12'd1292,
        12'd1314, 12'd1335, 12'd1357, 12'd1379, 12'd1400, 12'd1423, 12'd1445, 12'd1467,
        12'd1489, 12'd1512, 12'd1534, 12'd1557, 12'd1580, 12'd1602, 12'd1625, 12'd1648,
        12'd1671, 12'd1695, 12'd1718, 12'd1741, 12'd1764, 12'd1788, 12'd1811, 12'd1835,
        12'd1858, 12'd1882, 12'd1906, 12'd1929, 12'd1953, 12'd1977, 12'd2000, 12'd2024,
        12'd2048, 12'd2069, 12'd2095, 12'd2119, 12'd2143, 12'd2166, 12'd2190, 12'd2214,
        12'd2237, 12'd2261, 12'd2284, 12'd2308, 12'd2331, 12'd2355, 12'd2378, 12'd2401,
        12'd2425, 12'd2448, 12'd2471, 12'd2494, 12'd2517, 12'd2539, 12'd2562, 12'd2585,
        12'd2607, 12'd2630, 12'd2652, 12'd2674, 12'd2696, 12'd2718, 12'd2740, 12'd2762,
        12'd2783, 12'd2805, 12'd2826, 12'd2847, 12'd2868, 12'd2889, 12'd2910, 12'd2931,
        12'd2951, 12'd2971, 12'd2991, 12'd3011, 12'd3031, 12'd3051, 12'd3070, 12'd3089,
        12'd3108, 12'd3127, 12'd3146, 12'd3164, 12'd3182, 12'd3200, 12'd3218, 12'd3236,
        12'd3253, 12'd3271, 12'd3288, 12'd3304, 12'd3321, 12'd3338, 12'd3354, 12'd3370
    },
    '{
        12'd0, 12'd0, 12'd0, 12'd1, 12'd1, 12'd1, 12'd2, 12'd2,
        12'd3, 12'd3, 12'd3, 12'd4, 12'd4, 12'd5, 12'd5, 12'd6,
        12'd6, 12'd7, 12'd8, 12'd8, 12'd9, 12'd10, 12'd10, 12'd11,
        12'd12, 12'd13, 12'd14, 12'd15, 12'd16, 12'd17, 12'd18, 12'd19,
        12'd20, 12'd22, 12'd23, 12'd24, 12'd26, 12'd27, 12'd29, 12'd30,
        12'd32, 12'd34, 12'd36, 12'd38, 12'd40, 12'd42, 12'd44, 12'd46,
        12'd49, 12'd51, 12'd53, 12'd56, 12'd59, 12'd62, 12'd65, 12'd68,
        12'd71, 12'd74, 12'd77, 12'd81, 12'd84, 12'd88, 12'd92, 12'd96,
        12'd100, 12'd104, 12'd109, 12'd113, 12'd118, 12'd122, 12'd127, 12'd132,
        12'd137, 12'd143, 12'd148, 12'd154, 12'd160, 12'd165, 12'd171, 12'd178,
        12'd184, 12'd191, 12'd197, 12'd204, 12'd211, 12'd219, 12'd226, 12'd234,
        12'd241, 12'd249, 12'd257, 12'd266, 12'd274, 12'd283, 12'd292, 12'd301,
        12'd310, 12'd319, 12'd329, 12'd339, 12'd349, 12'd359, 12'd369, 12'd380,
        12'd391, 12'd402, 12'd413, 12'd424, 12'd436, 12'd448, 12'd460, 12'd472,
        12'd484, 12'd497, 12'd510, 12'd523, 12'd536, 12'd549, 12'd563, 12'd577,
        12'd591, 12'd605, 12'd619, 12'd634, 12'd648, 12'd663, 12'd679, 12'd694
    }
};

    // =================================================================
    // arithmetic primitives (math-mixer.md S2, math-effects.md S2)
    // =================================================================
    // ADD(a,b,c) = <a> + <b> + c.  Only the low 20 bits are ever consumed
    // and every consumer re-applies sx20, so the plain 20-bit sum is exact.
    function automatic logic [19:0] add20(input logic [19:0] a,
                                          input logic [19:0] b,
                                          input logic        c);
        add20 = a + b + {19'd0, c};
    endfunction

    // SUB(a,b) = ADD(a, b XOR 0xFFFFF, 1) — consumes the carry input, so a
    // subtraction can never also carry a rounding bit.
    function automatic logic [19:0] sub20(input logic [19:0] a,
                                          input logic [19:0] b);
        sub20 = a - b;
    endfunction

    function automatic logic signed [27:0] mul20x8(input logic [19:0] a,
                                                   input logic signed [7:0] b);
        mul20x8 = $signed(a) * b;
    endfunction

    // Node reduction inside the TVF.  The mk1 reduces every filter operand
    // and every filter node to 20 bits (math-filter.md S3); the mk2 does not
    // and carries the two integrators at full width (mk2-deltas.md S3.1).
    // MK1 is elaboration-time, so one of the two collapses away.
    function automatic logic [31:0] red32(input logic [31:0] v);
        red32 = MK1 ? {{12{v[19]}}, v[19:0]} : v;
    endfunction

    // A 20-bit datapath result on its way into the 32-bit register file.  On
    // the mk1 every word is 20 bits and the top 12 are its sign extension
    // (port-contract.md S8.3); on the mk2 only FLP/FBP ever hold more.
    function automatic logic [31:0] sx32(input logic [19:0] v);
        sx32 = {{12{v[19]}}, v};
    endfunction

    // ---- delay-memory codec (math-effects.md S3) --------------------
    function automatic logic [15:0] dm_pack(input logic [19:0] v);
        logic [6:0] top;
        logic [1:0] scale;
        begin
            top = v[19:13];
            if (top[6]) top = top ^ 7'h7F;              // fold for sign
            if      (top >= 7'd16) scale = 2'd3;
            else if (top >= 7'd4)  scale = 2'd2;
            else if (top >= 7'd1)  scale = 2'd1;
            else                   scale = 2'd0;
            case (scale)
                2'd0:    dm_pack = {scale, v[13:0]};
                2'd1:    dm_pack = {scale, v[15:2]};
                2'd2:    dm_pack = {scale, v[17:4]};
                default: dm_pack = {scale, v[19:6]};
            endcase
        end
    endfunction

    // g = 1 is the half-gain read: one place further right, applied to the
    // mantissa, so it floors at SCALE = 0 (S3.3.2).
    function automatic logic [19:0] dm_unpack(input logic [15:0] w,
                                              input logic        g);
        logic signed [31:0] t;
        logic        [5:0]  sh;
        begin
            t         = $signed({w[13:0], 18'd0});
            sh        = 6'd18 - {3'd0, w[15:14], 1'b0} + {5'd0, g};
            dm_unpack = 20'(t >>> sh);
        end
    endfunction

    // =================================================================
    // storage
    // =================================================================
    // ---------------------------------------------------------------
    // Register files, one array per word index.
    //
    // Splitting by word index is what makes these map to distributed RAM
    // rather than flops: each array is 32 deep, has exactly ONE write
    // statement, and is read asynchronously.  All writes are funnelled
    // through the p_*/q_* triples below and committed once at the bottom
    // of the sequencer, which mirrors the part's own single shared write
    // latch (regmap.md S3.1).
    //
    // Word indices 6/7 of the 20-bit file and 12..15 of the 16-bit file
    // have no host address and no use (quirks.md Q04), so they are not
    // stored at all; they read as zero.
    //
    // Only FBP and FLP are carried wider than 20 bits, and only on the mk2
    // (mk2-deltas.md S3.1).  Every other word is 20 bits on both.
    // ---------------------------------------------------------------
    localparam int RFW = MK1 ? 20 : 32;

    logic [19:0]    rf_w0 [0:31];        // R[0x0C]  SSTOP
    logic [RFW-1:0] rf_w1 [0:31];        // R[0x2C]  FBP    <- wide on the mk2
    logic [19:0]    rf_w2 [0:31];        // R[0x08]  SLOOP
    logic [RFW-1:0] rf_w3 [0:31];        // R[0x28]  FLP    <- wide on the mk2
    logic [19:0]    rf_w4 [0:31];        // R[0x04]  SPTR
    logic [19:0]    rf_w5 [0:31];        // R[0x24]  SREF

    logic [15:0] rg_w0  [0:31];          // R[0x10]  PITCH
    logic [15:0] rg_w1  [0:31];          // R[0x12]  PAN
    logic [15:0] rg_w2  [0:31];          // R[0x14]  FXSEND
    logic [15:0] rg_w3  [0:31];          // R[0x16]  ENVA0
    logic [15:0] rg_w4  [0:31];          // R[0x18]  ENVA1
    logic [15:0] rg_w5  [0:31];          // R[0x1A]  ENVA2
    logic [15:0] rg_w6  [0:31];          // R[0x1C]  VCTL
    logic [15:0] rg_w7  [0:31];          // R[0x1E]  VCFG
    logic [15:0] rg_w8  [0:31];          // R[0x30]  PHASE
    logic [15:0] rg_w9  [0:31];          // R[0x32]  LEV0
    logic [15:0] rg_w10 [0:31];          // R[0x34]  LEV1
    logic [15:0] rg_w11 [0:31];          // R[0x36]  LEV2

    // one write port per plane; driven by blocking assignments inside the
    // sequencer and committed by the single always_ff at the bottom
    logic  [5:0] p_we;
    logic  [4:0] p_wa [0:5];
    logic [31:0] p_wd [0:5];
    logic [11:0] q_we;
    logic  [4:0] q_wa [0:11];
    logic [15:0] q_wd [0:11];

    task automatic wr20(input logic [2:0] i, input logic [4:0] s,
                        input logic [31:0] d);
`ifdef RF_CONFLICT_CHECK
        if (p_we[i] && (p_wa[i] != s))
            $display("RFCONFLICT20 state=%0d p=%0d idx=%0d slots=%0d,%0d",
                     state, scan_p, i, p_wa[i], s);
`endif
        p_we[i] = 1'b1; p_wa[i] = s; p_wd[i] = d;
    endtask
    task automatic wr16(input logic [3:0] j, input logic [4:0] s,
                        input logic [15:0] d);
`ifdef RF_CONFLICT_CHECK
        if (q_we[j] && (q_wa[j] != s))
            $display("RFCONFLICT16 state=%0d p=%0d idx=%0d slots=%0d,%0d",
                     state, scan_p, j, q_wa[j], s);
`endif
        q_we[j] = 1'b1; q_wa[j] = s; q_wd[j] = d;
    endtask

    function automatic logic [31:0] fsx(input logic [RFW-1:0] v);
        fsx = 32'($signed(v));
    endfunction

    // Read muxes, used only where the word index is genuinely dynamic: the
    // host window and the debug probe.  Every datapath read names its plane
    // directly, so it costs one read port on that plane and nothing else.
    function automatic logic [19:0] rd20(input logic [2:0] i, input logic [4:0] sl);
        case (i)
            3'd0:    rd20 = rf_w0[sl];
            3'd1:    rd20 = rf_w1[sl][19:0];
            3'd2:    rd20 = rf_w2[sl];
            3'd3:    rd20 = rf_w3[sl][19:0];
            3'd4:    rd20 = rf_w4[sl];
            3'd5:    rd20 = rf_w5[sl];
            default: rd20 = 20'd0;          // words 6 and 7 are not stored
        endcase
    endfunction

    function automatic logic [15:0] rd16(input logic [3:0] j, input logic [4:0] sl);
        case (j)
            4'd0:    rd16 = rg_w0[sl];
            4'd1:    rd16 = rg_w1[sl];
            4'd2:    rd16 = rg_w2[sl];
            4'd3:    rd16 = rg_w3[sl];
            4'd4:    rd16 = rg_w4[sl];
            4'd5:    rd16 = rg_w5[sl];
            4'd6:    rd16 = rg_w6[sl];
            4'd7:    rd16 = rg_w7[sl];
            4'd8:    rd16 = rg_w8[sl];
            4'd9:    rd16 = rg_w9[sl];
            4'd10:   rd16 = rg_w10[sl];
            4'd11:   rd16 = rg_w11[sl];
            default: rd16 = 16'd0;          // words 12..15 are not stored
        endcase
    endfunction

    // The 32-bit view of a 20-bit word, for state_hash and the debug probe.
    // The call result goes through a variable: a bit-select applied straight
    // to a function call is not IEEE 1800 syntax, whatever a simulator may
    // accept.  Declared after rd20/rd16 because it calls them.
    function automatic logic [31:0] dbg_w32(input logic [2:0] i, input logic [4:0] sl);
        logic [19:0] v;
        begin
            case (i)
                3'd1: dbg_w32 = fsx(rf_w1[sl]);
                3'd3: dbg_w32 = fsx(rf_w3[sl]);
                default: begin
                    v       = rd20(i, sl);
                    dbg_w32 = {{12{v[19]}}, v};
                end
            endcase
        end
    endfunction

    logic [15:0] dmem [0:16383];

    logic [13:0] dm_a;
    logic [15:0] dm_d, dm_q;
    logic        dm_we;

    always_ff @(posedge clk) begin
        if (dm_we) dmem[dm_a] <= dm_d;
        dm_q <= dmem[dm_a];
    end

    // The word-index-to-host-offset mapping now lives on the plane
    // declarations above (regmap.md S3, quirks.md Q04,
    // math-effects.md S4.3).

    // =================================================================
    // global host-visible state
    // =================================================================
    logic [27:0] keyen_pend, keyen_comm;
    logic        upd;
    logic  [4:0] irqslot;
    logic [19:0] wrl, rdl;
    logic  [4:0] slotsel;
    logic  [7:0] slotcfg;
    logic [19:0] cfg_offset;
    logic  [3:0] cfg_dither, cfg_trunc;
    logic        cfg_ovs;
    logic [23:0] peek_addr;
    logic  [7:0] peek_byte;

    logic [13:0] rot;                  // shared ROT / ECNT (quirks.md Q44)
    logic        first_pass;
    logic [19:0] sum_l, sum_r, bus0, bus1;
    logic [63:0] cyc;

    wire  [7:0] status_byte = {2'b00, upd, irqslot};

    // bank decode (regmap.md S2.2, port-contract.md S7.2) — unchanged
    // between the revisions (mk2-deltas.md S4.1)
    function automatic logic [2:0] wv_bank(input logic [23:0] a);
        wv_bank = slotcfg[5] ? a[23:21] : a[21:19];
    endfunction

    // Fetch-address packing.  The mk1 drops offset bit 20, so each 1 MiB
    // device appears twice; the mk2 keeps it, which makes bank 0 a 2 MiB
    // device.  Banks 1 and 2 stay 1 MiB windows on both, with offset[20]
    // dropped by the server (port-contract.md S7.2, mk2-deltas.md S4).
    function automatic logic [23:0] wv_pack(input logic [23:0] a);
        wv_pack = MK1 ? {1'b0, wv_bank(a), a[19:0]}
                      : {      wv_bank(a), a[20:0]};
    endfunction

    // host offset decode
    function automatic logic is_w20(input logic [5:0] a);
        is_w20 = ((a >= 6'h04) && (a <= 6'h0F)) ||
                 ((a >= 6'h24) && (a <= 6'h2F));
    endfunction
    function automatic logic is_w16(input logic [5:0] a);
        is_w16 = ((a >= 6'h10) && (a <= 6'h1F)) ||
                 ((a >= 6'h30) && (a <= 6'h37));
    endfunction
    // index bit 0 is address bit 5, bit 1 the inverse of address bit 2,
    // bit 2 the inverse of address bit 3 (quirks.md Q04)
    function automatic logic [2:0] idx20(input logic [5:0] a);
        idx20 = {~a[3], ~a[2], a[5]};
    endfunction
    function automatic logic [3:0] idx16(input logic [5:0] a);
        idx16 = a[5] ? {2'b10, a[2:1]} : {1'b0, a[3:1]};
    endfunction

    // =================================================================
    // envelope generator (math-envelope.md S4) — combinational
    // returns {new_level[15:0], gain[15:0]}
    // =================================================================
    function automatic logic [31:0] env_calc(
            input logic [15:0] cmdw, input logic [15:0] lvlw,
            input logic active, input logic is1, input logic is2,
            input logic first, input logic [13:0] ecnt);
        logic  [7:0] tgt;
        logic  [3:0] expf, manf, dth, win, msb, sh;
        logic        wen, gated, appr, n, ovr;
        logic [14:0] l;
        logic [19:0] base, err, acc, err2;
        logic [15:0] q, newl, gain;
        logic [13:0] mag;
        logic signed [19:0] serr, sacc;
        logic signed [15:0] stepv;
        begin
            tgt  = cmdw[15:8];
            expf = cmdw[7:4];
            manf = cmdw[3:0];

            // rate class: DTH tap window and update divider (S4.3).
            // Note D3 qualifies on seven counter bits, not eight (Q74).
            case (expf)
                4'd12:   begin msb = 4'd5;  wen = (ecnt[1:0] == 2'd0); end
                4'd13:   begin msb = 4'd7;  wen = (ecnt[3:0] == 4'd0); end
                4'd14:   begin msb = 4'd9;  wen = (ecnt[5:0] == 6'd0); end
                4'd15:   begin msb = 4'd11; wen = (ecnt[6:0] == 7'd0); end
                default: begin msb = 4'd3;  wen = 1'b1;                end
            endcase
            if (!active) wen = 1'b1;        // forced true while silent (S4.3)

            // DTH is a bit-reversed window of the counter (S4.2, Q46)
            win = ecnt[msb -: 4];
            dth = {win[0], win[1], win[2], win[3]};

            l     = lvlw[14:0];             // bit 15 cleared every tick (Q41)
            gated = (!is2) || active;       // instance-2 feedback gate (S4.7)
            base  = gated ? {1'b0, l, 4'd0} : 20'd0;
            err   = {1'b0, tgt, 11'd0} - base;
            serr  = $signed(err);
            n     = err[19];

            appr = first || (expf >= 4'd11);   // first tick forces approach (S8)
            if (appr) begin
                sh  = 4'd10 - manf;            // MAN > 10 wraps, not clamps
                acc = base + {16'd0, dth} + $unsigned(20'(serr >>> sh));
            end else begin
                sh    = 4'd10 - ((expf == 4'd0) ? 4'd1 : expf);
                mag   = {1'b0, manf, 9'd0} | ((expf != 4'd0) ? 14'h2000 : 14'd0);
                // the sign flips the magnitude through an XOR bank covering
                // bits 19:6 only, which is exactly -(MAG + 64)  (S4.5, Q75)
                stepv = n ? -$signed({2'd0, mag} + 16'd64)
                          :  $signed({2'd0, mag});
                acc   = $unsigned(20'(stepv >>> sh))
                        + (gated ? ({1'b0, l, 4'd0} + {16'd0, dth}) : 20'd0);
            end
            sacc = $signed(acc);
            q    = 16'(sacc >>> 4);

            ovr = 1'b0;
            if (!appr) begin                   // ramp arrival detector (S4.6)
                err2 = {1'b0, tgt, 11'd0} - {q, 4'd0};
                ovr  = (err2[19] != n);
            end

            newl = {1'b0, l};
            if (wen && !first)
                newl = ovr ? {1'b0, tgt, 7'd0} : {1'b0, q[14:0]};
            // ENV1 substitutes the clean target on overshoot; ENV0 does not,
            // and its 14-bit mask can wrap (E-4, Q73)
            gain = (is1 && ovr) ? {1'b0, tgt, 7'd0} : {1'b0, q[14:1], 1'b0};

            env_calc = {newl, gain};
        end
    endfunction

    // =================================================================
    // address-generator step (math-pitch.md S7.3) — returns {A', PPDIR'}
    // =================================================================
    function automatic logic [20:0] step_addr(
            input logic [19:0] a, input logic ppdir,
            input logic [19:0] sloop, input logic [19:0] sstop,
            input logic loopmode, input logic dirb);
        logic [19:0] tgt, bse, an;
        logic        hit, inc, dec;
        begin
            tgt = ppdir ? sloop : sstop;
            hit = (tgt == a);
            bse = (!loopmode && hit) ? sloop : a;
            inc = (!hit && !loopmode) || (!hit && loopmode && !ppdir);
            dec = (!hit) && loopmode && ppdir;
            an  = bse;
            if (inc) an = dirb ? (bse - 20'd1) : (bse + 20'd1);
            if (dec) an = dirb ? (bse + 20'd1) : (bse - 20'd1);
            step_addr = {an, (loopmode && (ppdir ^ hit))};
        end
    endfunction

    // =================================================================
    // one amplitude stage (math-envelope.md S7)
    // =================================================================
    function automatic logic [19:0] tva(input logic [19:0] x,
                                        input logic [15:0] gain);
        logic signed [27:0] ph, pl;
        begin
            ph  = mul20x8(x, {1'b0, gain[14:8]});
            pl  = mul20x8(x, {1'b0, gain[7:1]});
            // each shifted partial truncated to 20 bits and sign-extended
            // before the add; one shared OR-round carry (E-9)
            tva = 20'(ph >>> 6) + 20'(pl >>> 13) + {19'd0, (ph[5] | pl[12])};
        end
    endfunction

    function automatic logic [15:0] lfsr_step(input logic [15:0] v);
        lfsr_step = {(v[0] ^ v[1] ^ v[7] ^ v[12]), v[15:1]};
    endfunction

    // =================================================================
    // effect-return tap table (math-mixer.md S4.3.1, math-effects.md S5.1)
    // =================================================================
    logic  [4:0] scan_p;
    logic [19:0] ret_node;
    logic [15:0] ret_coef;
    logic        ret_isL, ret_bus1, ret_hit;

    always_comb begin
        ret_node = 20'd0; ret_coef = 16'd0;
        ret_isL  = 1'b0;  ret_bus1 = 1'b0; ret_hit = 1'b0;
        case (scan_p)
            5'd17: begin ret_hit=1'b1; ret_node=rf_w5[28][19:0]; ret_coef=rg_w2[30]; ret_isL=1'b1; ret_bus1=1'b1; end
            5'd18: begin ret_hit=1'b1; ret_node=rf_w2[28][19:0]; ret_coef=rg_w3[30]; ret_isL=1'b0; ret_bus1=1'b1; end
            5'd21: begin ret_hit=1'b1; ret_node=rf_w5[29][19:0]; ret_coef=rg_w2[31]; ret_isL=1'b1; ret_bus1=1'b0; end
            5'd22: begin ret_hit=1'b1; ret_node=rf_w5[29][19:0]; ret_coef=rg_w3[31]; ret_isL=1'b0; ret_bus1=1'b1; end
            5'd23: begin ret_hit=1'b1; ret_node=rf_w1[28][19:0]; ret_coef=rg_w4[31]; ret_isL=1'b1; ret_bus1=1'b0; end
            5'd31: begin ret_hit=1'b1; ret_node=rf_w1[28][19:0]; ret_coef=rg_w5[31]; ret_isL=1'b0; ret_bus1=1'b1; end
            default: ;
        endcase
    end

    // =================================================================
    // FSM
    // =================================================================
    typedef enum logic [5:0] {
        ST_INIT, ST_IDLE, ST_PEEK,
        ST_OUT, ST_ROT, ST_DEPTH, ST_IN1, ST_ENVG, ST_IN0, ST_CLRACC,
        ST_SLOT, ST_RET, ST_FX,
        ST_V_PRE, ST_V_EXPA, ST_V_EXPW,
        ST_V_WALKA, ST_V_WALKW, ST_V_WALKD,
        ST_V_INTERP, ST_V_INTERP1, ST_V_INTERP2,
        ST_V_FILT1, ST_V_FILT1B, ST_V_FILT1C, ST_V_FILT2, ST_V_ENV,
        ST_V_TVA1, ST_V_TVA2, ST_V_MIX, ST_V_WB,
        ST_TICKEND
    } state_t;

    state_t      state;
    logic [14:0] init_ctr;
    logic  [5:0] slot_i, scan_n;
    logic        scan_last;
    logic  [3:0] fx_step;
    logic  [2:0] walk_k;

    // per-slot working set
    logic [19:0] v_sptr, v_sloop, v_sstop, v_sref;
    logic [31:0] v_flp, v_fbp;          // wide on the mk2 (S3.1)
    logic [15:0] v_vctl, v_vcfg, v_phase, v_pan, v_fxsend;
    logic [15:0] v_lev0, v_lev1, v_lev2, v_cmd0, v_cmd1, v_cmd2;
    logic        v_key, v_active, v_kon, v_ef;
    logic  [2:0] v_steps;
    logic [13:0] v_frac;
    logic  [6:0] v_r;
    logic  [3:0] v_nib, v_xnew;
    logic        v_nsel;
    logic [19:0] v_a, v_anext;
    logic        v_d, v_dnext, v_leftblk;
    logic  [7:0] v_byte;
    logic signed [7:0] v_samp0, v_samp1, v_samp2;
    logic  [3:0] v_sh0, v_sh1, v_sh2;
    logic [19:0] v_y, v_yf, v_x1, v_sref0;
    logic [31:0] v_flpn, v_fbpn, v_fdif;
    logic [15:0] v_g0, v_g1;
    logic [15:0] v_nl0, v_nl1, v_nl2;

    logic [19:0] fx_lead0, fx_lead1;
    logic [19:0] out_accl, out_accr;
    logic [15:0] out_lfsr;

    // scratch (blocking, inside the sequencer)
    logic [19:0] t_a, t_b, t_z, t_u, t_s, t_f, t_y, t_na;
    logic signed [27:0] p_a, p_b, p_c, p_d;
    logic signed [39:0] f_p, f_q, f_r;   // 32 x 8 filter products
    logic        [31:0] f_a, f_b, f_d, f_z;
    logic signed [27:0] q_v;
    logic signed [19:0] q_t;
    logic [20:0] st_r;
    logic [21:0] ef_sum;
    logic  [2:0] sw_steps;
    logic [13:0] sw_frac;
    logic [31:0] ev;
    logic [15:0] w_t;
    logic  [3:0] e_k, sh_k;
    logic        blk_k, bcmp, n4, x2, chk, x1, nadd, nsub;

    assign cmd_busy   = (state != ST_IDLE);
    assign cycle_count = cyc;

    always_ff @(posedge clk) begin
        // No write unless the sequencer asks for one this cycle.  These are
        // blocking-assigned variables, not state.
        p_we = 6'd0;  q_we = 12'd0;
        for (int i = 0; i < 6; i++)  begin p_wa[i] = 5'd0; p_wd[i] = 32'd0; end
        for (int j = 0; j < 12; j++) begin q_wa[j] = 5'd0; q_wd[j] = 16'd0; end

        if (!rst_n) begin
            state      <= ST_INIT;   init_ctr   <= '0;
            keyen_pend <= '0;        keyen_comm <= '0;
            upd        <= 1'b0;      irqslot    <= '0;
            irq_line   <= 1'b0;      wrl        <= '0;   rdl <= '0;
            slotsel    <= '0;        slotcfg    <= '0;
            cfg_offset <= '0;        cfg_dither <= '0;
            cfg_trunc  <= '0;        cfg_ovs    <= 1'b0;
            peek_addr  <= '0;        peek_byte  <= '0;
            rot        <= '0;        first_pass <= 1'b1;
            sum_l      <= '0;        sum_r      <= '0;
            bus0       <= '0;        bus1       <= '0;
            rdata      <= '0;        tick_done  <= 1'b0;
            samp_l0    <= '0;        samp_r0    <= '0;
            samp_l1    <= '0;        samp_r1    <= '0;
            samp_n     <= 2'd0;      cyc        <= '0;
            wv_req     <= 1'b0;      wv_a       <= '0;   wv_slot <= '0;
            dm_a       <= '0;        dm_d       <= '0;   dm_we   <= 1'b0;
            dbg_section <= 2'd0;     scan_p     <= '0;
        end else begin
            tick_done <= 1'b0;
            dm_we     <= 1'b0;

            case (state)

            // -------------------------------------------------------
            // initialisation: clear both register files and the whole
            // delay memory (math-effects.md S3.4.1), 16384 cycles
            // -------------------------------------------------------
            ST_INIT: begin
                dm_a  <= init_ctr[13:0];
                dm_d  <= 16'd0;
                dm_we <= 1'b1;
                // one slot per cycle, every plane at once — each plane
                // still takes exactly one write, which is what keeps the
                // single-write-port inference
                if (init_ctr < 15'd32) begin
                    for (int i = 0; i < 6; i++)  wr20(3'(i), init_ctr[4:0], 32'd0);
                    for (int j = 0; j < 12; j++) wr16(4'(j), init_ctr[4:0], 16'd0);
                end
                if (init_ctr == 15'd16383) begin
                    init_ctr <= '0;
                    state    <= ST_IDLE;
                end else
                    init_ctr <= init_ctr + 15'd1;
            end

            // -------------------------------------------------------
            ST_IDLE: begin
                dbg_section <= 2'd0;
                case (cmd)
                2'd1: begin                                    // WRITE
                    if (addr <= 6'h03) begin
                        case (addr[1:0])
                            2'd0: keyen_pend[27:24] <= wdata[3:0];
                            2'd1: keyen_pend[23:16] <= wdata;
                            2'd2: keyen_pend[15:8]  <= wdata;
                            2'd3: keyen_pend[7:0]   <= wdata;
                        endcase
                        upd <= 1'b1;
                    end else if (is_w20(addr)) begin
                        case (addr[1:0])
                            2'd0: ;                            // inert (Q03)
                            2'd1: wrl[19:16] <= wdata[3:0];
                            2'd2: wrl[15:8]  <= wdata;
                            2'd3: begin                        // commits (Q05)
                                wrl[7:0] <= wdata;
                                wr20(idx20(addr), slotsel, {12'd0, wrl[19:8], wdata});
                            end
                        endcase
                    end else if (is_w16(addr)) begin
                        if (addr[0]) begin
                            wrl[7:0] <= wdata;
                            wr16(idx16(addr), slotsel, {wrl[15:8], wdata});
                        end else
                            wrl[15:8] <= wdata;
                    end else begin
                        case (addr)
                        6'h21: peek_addr[23:16] <= wdata;
                        6'h22: peek_addr[15:8]  <= wdata;
                        6'h23: begin                           // the trigger (Q11)
                            peek_addr[7:0] <= wdata;
                            if (wv_bank({peek_addr[23:8], wdata}) >= 3'd3)
                                peek_byte <= 8'd0;             // no device fitted
                            else begin
                                wv_req  <= 1'b1;
                                wv_a    <= wv_pack({peek_addr[23:8], wdata});
                                wv_slot <= 5'd31;
                                state   <= ST_PEEK;
                            end
                        end
                        6'h3C: begin
                            // The DC offset and the oversampling flag are only
                            // ever set (Q57); the truncation mask is
                            // re-assigned and the dither width holds its field
                            // on sub-code 0 (math-mixer.md S6.3).
                            cfg_trunc <= wdata[7] ? (|wdata[5:4] ? 4'hF : 4'h3)
                                                  : 4'h0;
                            if (|wdata[5:4]) begin
                                case (wdata[3:2])
                                    2'd1: cfg_dither <= 4'd3;
                                    2'd2: cfg_dither <= 4'd7;
                                    2'd3: cfg_dither <= 4'd15;
                                    default: ;
                                endcase
                                cfg_offset <= cfg_offset
                                    | ((wdata[1:0] == 2'd1) ? 20'h00100 :
                                       (wdata[1:0] == 2'd2) ? 20'h00400 : 20'd0)
                                    | ((wdata[5:4] == 2'd3) ? 20'h01000 : 20'd0);
                            end else begin
                                case (wdata[3:2])
                                    2'd1: cfg_dither <= 4'd0;
                                    2'd2: cfg_dither <= 4'd1;
                                    2'd3: cfg_dither <= 4'd3;
                                    default: ;
                                endcase
                                cfg_offset <= cfg_offset
                                    | ((wdata[1:0] == 2'd1) ? 20'h00040 :
                                       (wdata[1:0] == 2'd2) ? 20'h00100 : 20'd0);
                            end
                            if (wdata[6]) cfg_ovs <= 1'b1;
                        end
                        6'h3D: slotcfg <= wdata;
                        6'h3E: slotsel <= wdata[4:0];
                        default: ;                             // discarded (S1.4)
                        endcase
                    end
                end
                2'd2: begin                                    // READ
                    rdata <= 8'd0;                             // windows read 0 (Q01)
                    if (addr <= 6'h03) begin
                        keyen_comm <= keyen_pend;              // commit (Q12)
                        upd        <= 1'b0;
                    end else if (is_w20(addr)) begin
                        if (addr[1:0] == 2'd1)                 // byte 1 only (Q02)
                            rdl <= rd20(idx20(addr), slotsel);
                    end else if (is_w16(addr)) begin
                        if (!addr[0])
                            rdl <= {4'd0, rd16(idx16(addr), slotsel)};
                    end else begin
                        case (addr)
                            6'h39: rdata <= {4'd0, rdl[19:16]};
                            6'h3A: rdata <= rdl[15:8];
                            6'h3B: rdata <= rdl[7:0];
                            6'h3C: rdata <= status_byte;       // no ack (Q08)
                            6'h3E: begin
                                rdata    <= status_byte;
                                irq_line <= 1'b0;              // acknowledges
                            end
                            6'h3F: rdata <= peek_byte;
                            default: ;
                        endcase
                    end
                end
                2'd3: begin                                    // TICK
                    scan_n <= {1'b0, slotcfg[4:0]} + 6'd1;
                    state  <= ST_OUT;
                end
                default: ;
                endcase
            end

            ST_PEEK: if (wv_ack) begin
                peek_byte <= wv_data;
                wv_req    <= 1'b0;
                state     <= ST_IDLE;
            end

            // =======================================================
            // output stage (math-mixer.md S7) — frame 0
            // =======================================================
            ST_OUT: begin
                dbg_section <= 2'd0;
                t_a  = add20(sum_l, rf_w0[30][19:0], 1'b0);        // + residue
                t_b  = add20(sum_r, rf_w1[30][19:0], 1'b0);
                w_t  = lfsr_step(rg_w10[30]);
                t_u  = cfg_offset | {16'd0, (w_t[3:0] & cfg_dither)};
                out_accl     <= t_a;
                out_accr     <= t_b;
                out_lfsr     <= w_t;
                wr16(10, 30, w_t);
                wr20(0, 30, sx32(t_a & {16'd0, cfg_trunc}));      // residue kept
                wr20(1, 30, sx32(t_b & {16'd0, cfg_trunc}));
                wr20(2, 30, sx32(add20(t_a, t_u, 1'b0)));
                wr20(4, 30, sx32(add20(t_b, t_u, 1'b0)));
                samp_l0 <= {(add20(t_a, t_u, 1'b0) & ~{16'd0, cfg_trunc}), 12'd0};
                samp_r0 <= {(add20(t_b, t_u, 1'b0) & ~{16'd0, cfg_trunc}), 12'd0};
                samp_n  <= cfg_ovs ? 2'd2 : 2'd1;
                state   <= ST_ROT;
            end

            // frame 1 — always computed, committed only when oversampling
            // is on (S7.3.3); plus the rotation counter and the depth pair
            ST_ROT: begin
                w_t = lfsr_step(out_lfsr);
                t_a = add20(out_accl, out_accl & {16'd0, cfg_trunc}, 1'b0);
                t_b = add20(out_accr, out_accr & {16'd0, cfg_trunc}, 1'b0);
                t_u = cfg_offset | {16'd0, (w_t[3:0] & cfg_dither)};
                wr20(3, 30, sx32(add20(t_a, t_u, 1'b0)));
                wr20(5, 30, sx32(add20(t_b, t_u, 1'b0)));
                samp_l1 <= {(add20(t_a, t_u, 1'b0) & ~{16'd0, cfg_trunc}), 12'd0};
                samp_r1 <= {(add20(t_b, t_u, 1'b0) & ~{16'd0, cfg_trunc}), 12'd0};
                if (cfg_ovs) begin
                    wr20(0, 30, sx32(t_a & {16'd0, cfg_trunc}));
                    wr20(1, 30, sx32(t_b & {16'd0, cfg_trunc}));
                    wr16(10, 30, w_t);
                end

                state <= ST_DEPTH;
            end

            // The rotation counter and the depth pair.  Split out of ST_ROT
            // only because the depth pair writes 16-bit plane 10 at slot 31
            // while the frame-1 conversion writes it at slot 30, and one
            // plane takes one write per cycle.
            ST_DEPTH: begin
                // seeded once from the modulation phase word (S4.1.2, Q67)
                rot <= first_pass ? (rg_w8[31][13:0] - 14'd1) : (rot - 14'd1);

                // depth pair, from the phase word as it stands now (S7.2).
                // Both tests can select the same register; the second wins
                // and the other keeps its previous value (Q61) — which is
                // exactly what the blocking write-port assignment does.
                t_a = {4'd0, rg_w8[31]};
                t_b = {4'd0, (16'h4000 - rg_w8[31])};
                if (t_a[15]) wr16(9, 31, t_a[15:0] & 16'h7FFF);
                else         wr16(10, 31, t_a[15:0] & 16'h7FFF);
                if (t_b[15]) wr16(10, 31, t_b[15:0] & 16'h7FFF);
                else         wr16(9, 31, t_b[15:0] & 16'h7FFF);

                state <= ST_IN1;
            end

            // bus 1 intake, then the swept-gain envelope, then bus 0 (S5.2.5)
            ST_IN1: begin
                dbg_section <= 2'd1;
                p_a = mul20x8(rf_w1[29][19:0], $signed(rg_w1[31][15:8]));
                p_b = mul20x8(bus1,        $signed(rg_w1[31][7:0]));
                wr20(1, 29, sx32(add20(20'(p_a >>> 6), 20'(p_b >>> 6),
                                     (p_a[5] | p_b[5]))));
                state <= ST_ENVG;
            end

            ST_ENVG: begin
                ev = env_calc(rg_w0[30], rg_w9[30], rg_w7[31][5],
                              1'b0, 1'b0, first_pass, rot);
                wr16(9, 30, ev[31:16]);
                state <= ST_IN0;
            end

            ST_IN0: begin
                p_a = mul20x8(rf_w0[29][19:0], $signed(rg_w1[30][15:8]));
                p_b = mul20x8(bus0,        $signed(rg_w1[30][7:0]));
                wr20(0, 29, sx32(add20(20'(p_a >>> 6), 20'(p_b >>> 6),
                                     (p_a[5] | p_b[5]))));
                state <= ST_CLRACC;
            end

            // accumulators cleared before the first voice slot (S4.1.1)
            ST_CLRACC: begin
                wr20(1, 31, 32'd0);                          // ACC_L
                wr20(3, 31, 32'd0);                          // ACC_R
                bus0   <= 20'd0;
                bus1   <= 20'd0;
                slot_i <= 6'd0;
                state  <= ST_SLOT;
            end

            // =======================================================
            // one slot-time
            // =======================================================
            ST_SLOT: begin
                scan_last <= (slot_i == scan_n - 6'd1);
                scan_p    <= (slot_i == scan_n - 6'd1) ? 5'd31
                                                       : (slot_i[4:0] + 5'd1);
                fx_step   <= 4'd0;
                state     <= ST_RET;
            end

            // effect-return injection, ahead of the voice contribution (S4.3)
            ST_RET: begin
                dbg_section <= 2'd1;
                if (ret_hit) begin
                    p_a = mul20x8(ret_node, $signed(ret_coef[15:8]));
                    p_b = mul20x8(ret_node, $signed(ret_coef[7:0]));
                    // the return always lands in ACC itself; only the voice
                    // accumulate hands off to the hold pair (S4.3.1/S4.4.2)
                    if (ret_isL) wr20(1, 31, sx32(add20(rf_w1[31][19:0], 20'(p_a >>> 6), p_a[5])));
                    else         wr20(3, 31, sx32(add20(rf_w3[31][19:0], 20'(p_a >>> 6), p_a[5])));
                    if (ret_bus1) bus1 <= add20(bus1, 20'(p_b >>> 6), p_b[5]);
                    else          bus0 <= add20(bus0, 20'(p_b >>> 6), p_b[5]);
                end
                state <= ST_FX;
            end

            // =======================================================
            // effect transaction group (math-effects.md S5, S6)
            //
            // A delay-memory read issued in step k has its data in dm_q at
            // step k+2.  A write issued in step k lands at the edge ending
            // step k+1, so a trailing dead step protects it.
            // =======================================================
            ST_FX: begin
                fx_step <= fx_step + 4'd1;
                case (scan_p)

                // ---- diffuser stages 1..4 (S6.1) ----
                5'd1, 5'd2, 5'd3, 5'd4: begin
                    case (fx_step)
                    4'd0: dm_a <= 14'((scan_p == 5'd1) ? rg_w1[28] :
                                      (scan_p == 5'd2) ? rg_w2[28] :
                                      (scan_p == 5'd3) ? rg_w3[28] :
                                                         rg_w4[28]) + rot;
                    4'd1: ;
                    4'd2: begin
                        w_t = (scan_p == 5'd4) ? rg_w5[30] : rg_w4[30];
                        t_s = dm_unpack(dm_q, 1'b0);
                        t_f = (|(w_t & 16'h0030)) ? dm_unpack(dm_q, 1'b1) : 20'd0;
                        // stage 1 alone applies the input gain, a plain
                        // truncating >>6 with no rounding carry (S6.1.1)
                        if (scan_p == 5'd1) begin
                            p_a = mul20x8(rf_w0[29][19:0], $signed(rg_w4[30][15:8]));
                            t_u = 20'(p_a >>> 6);
                        end else
                            t_u = rf_w3[28][19:0];
                        t_z = sub20(t_u, t_f);
                        p_b = mul20x8(t_z, $signed(w_t[7:0]));
                        t_y = add20(20'(p_b >>> 6), t_s, p_b[5]);
                        wr20(3, 28, sx32(t_y));
                        case (scan_p)
                            5'd1: wr20(4, 29, sx32(t_z));
                            5'd2: wr20(5, 29, sx32(t_z));
                            5'd3: wr20(0, 28, sx32(t_z));
                            default: wr20(1, 28, sx32(t_z));
                        endcase
                        // stages 3 and 4 also load a tank all-pass A term
                        if (scan_p == 5'd3)      dm_a <= 14'(rg_w5[28]) + rot;
                        else if (scan_p == 5'd4) dm_a <= 14'(rg_w1[29]) + rot;
                        else                     state <= ST_V_PRE;
                    end
                    4'd3: ;
                    default: begin
                        if (scan_p == 5'd3) wr20(2, 28, sx32(dm_unpack(dm_q, 1'b0)));
                        else                wr20(4, 28, sx32(dm_unpack(dm_q, 1'b0)));
                        state <= ST_V_PRE;
                    end
                    endcase
                end

                // ---- damping one-poles (S6.3) + diffuser node stores ----
                5'd5, 5'd6: begin
                    case (fx_step)
                    4'd0: dm_a <= 14'((scan_p == 5'd5) ? rg_w0[29]
                                                       : rg_w8[29]) + rot;
                    4'd1: ;
                    4'd2: begin
                        w_t = (scan_p == 5'd5) ? rg_w7[30] : rg_w8[30];
                        t_s = dm_unpack(dm_q, 1'b0);
                        t_a = (scan_p == 5'd5) ? rf_w2[29][19:0] : rf_w3[29][19:0];
                        p_a = mul20x8(t_a, $signed(w_t[15:8]));
                        p_b = mul20x8(t_s, $signed(w_t[7:0]));
                        t_z = add20(20'(p_a >>> 6), 20'(p_b >>> 6),
                                    (p_a[5] | p_b[5]));
                        if (scan_p == 5'd5) wr20(2, 29, sx32(t_z));
                        else                wr20(3, 29, sx32(t_z));
                        dm_a  <= 14'((scan_p == 5'd5) ? rg_w0[28]
                                                      : rg_w1[28]) + rot;
                        dm_d  <= dm_pack((scan_p == 5'd5) ? rf_w4[29][19:0]
                                                          : rf_w5[29][19:0]);
                        dm_we <= 1'b1;
                    end
                    4'd3: begin
                        if (scan_p == 5'd6) begin
                            dm_a  <= 14'(rg_w2[28]) + rot;
                            dm_d  <= dm_pack(rf_w0[28][19:0]);
                            dm_we <= 1'b1;
                        end else
                            state <= ST_V_PRE;
                    end
                    default: state <= ST_V_PRE;
                    endcase
                end

                // ---- recirculation split (S6.2) + diffuser 4 node store ----
                5'd7: begin
                    case (fx_step)
                    4'd0: begin
                        t_u = rf_w3[28][19:0];                     // diffuser 4 out
                        p_a = mul20x8(rf_w2[29][19:0], $signed(rg_w9[30][15:8]));
                        p_b = mul20x8(rf_w3[29][19:0], $signed(rg_w9[30][15:8]));
                        wr20(3, 28, sx32(add20(t_u, 20'(p_a >>> 6), p_a[5])));
                        wr20(5, 28, sx32(add20(t_u, 20'(p_b >>> 6), p_b[5])));
                        dm_a  <= 14'(rg_w3[28]) + rot;
                        dm_d  <= dm_pack(rf_w1[28][19:0]);
                        dm_we <= 1'b1;
                    end
                    default: state <= ST_V_PRE;
                    endcase
                end

                // ---- tank all-pass section A (S6.4) ----
                5'd8, 5'd9: begin
                    case (fx_step)
                    4'd0: begin
                        w_t = rg_w6[30];
                        t_a = (scan_p == 5'd8) ? rf_w2[28][19:0] : rf_w4[28][19:0]; // d
                        t_u = (scan_p == 5'd8) ? rf_w3[28][19:0] : rf_w5[28][19:0]; // x
                        p_a = mul20x8(t_a, $signed(w_t[15:8]));
                        t_z = add20(t_u, 20'(p_a >>> 6), p_a[5]);
                        p_b = mul20x8(t_z, $signed(w_t[7:0]));
                        t_b = add20(t_a, 20'(p_b >>> 6), p_b[5]);
                        if (scan_p == 5'd8) begin
                            wr20(3, 28, sx32(t_z));  wr20(2, 28, sx32(t_b));
                            dm_a <= 14'(rg_w9[28]) + rot;
                        end else begin
                            wr20(5, 28, sx32(t_z));  wr20(4, 28, sx32(t_b));
                            dm_a <= 14'(rg_w5[29]) + rot;
                        end
                    end
                    4'd1: ;
                    default: begin
                        if (scan_p == 5'd8) wr20(1, 28, sx32(dm_unpack(dm_q, 1'b0)));
                        else                wr20(4, 29, sx32(dm_unpack(dm_q, 1'b0)));
                        state <= ST_V_PRE;
                    end
                    endcase
                end

                // ---- tank all-pass section B (S6.4) ----
                5'd10, 5'd11: begin
                    case (fx_step)
                    4'd0: dm_a <= 14'((scan_p == 5'd10) ? rg_w8[28]
                                                        : rg_w4[29]) + rot;
                    4'd1: ;
                    4'd2: begin
                        w_t = rg_w6[30];
                        t_a = (scan_p == 5'd10) ? rf_w1[28][19:0] : rf_w4[29][19:0]; // v
                        t_s = dm_unpack(dm_q, 1'b0);
                        p_a = mul20x8(t_a, $signed(w_t[15:8]));
                        t_z = add20(20'(p_a >>> 6), t_s, p_a[5]);
                        p_b = mul20x8(t_z, $signed(w_t[7:0]));
                        t_y = add20(20'(p_b >>> 6), t_a, p_b[5]);
                        if (scan_p == 5'd10) begin
                            wr20(1, 28, sx32(t_z));  wr20(5, 29, sx32(t_y));
                            dm_a  <= 14'(rg_w4[28]) + rot;
                            dm_d  <= dm_pack(rf_w3[28][19:0]);     // left tank signal
                            dm_we <= 1'b1;
                        end else begin
                            wr20(4, 29, sx32(t_z));  wr20(0, 28, sx32(t_y));
                            dm_a  <= 14'(rg_w5[28]) + rot;
                            dm_d  <= dm_pack(rf_w2[28][19:0]);     // left y_A
                            dm_we <= 1'b1;
                        end
                    end
                    4'd3: begin
                        if (scan_p == 5'd11) begin
                            dm_a  <= 14'(rg_w0[29]) + rot;
                            dm_d  <= dm_pack(rf_w5[28][19:0]);     // right tank signal
                            dm_we <= 1'b1;
                        end else
                            state <= ST_V_PRE;
                    end
                    default: state <= ST_V_PRE;
                    endcase
                end

                // ---- output taps (S6.5) ----
                5'd12: begin
                    case (fx_step)
                    4'd0: dm_a <= 14'(rg_w6[28]) + rot;
                    4'd1: ;
                    default: begin
                        wr20(5, 28, sx32(dm_unpack(dm_q, 1'b0)));
                        state <= ST_V_PRE;
                    end
                    endcase
                end
                5'd13: begin
                    case (fx_step)
                    4'd0: dm_a <= 14'(rg_w10[28]) + rot;
                    4'd1: ;
                    4'd2: begin
                        wr20(5, 28, sx32(add20(rf_w5[28][19:0], dm_unpack(dm_q, 1'b0), 1'b0)));
                        dm_a <= 14'(rg_w2[29]) + rot;
                    end
                    4'd3: ;
                    default: begin
                        wr20(2, 28, sx32(dm_unpack(dm_q, 1'b0)));  // t
                        state <= ST_V_PRE;
                    end
                    endcase
                end
                5'd14: begin
                    case (fx_step)
                    4'd0: dm_a <= 14'(rg_w6[29]) + rot;
                    4'd1: ;
                    4'd2: begin
                        wr20(5, 28, sx32(add20(add20(dm_unpack(dm_q, 1'b0),
                                                   rf_w2[28][19:0], 1'b0),
                                             rf_w5[28][19:0], 1'b0)));
                        dm_a <= 14'(rg_w7[28]) + rot;
                    end
                    4'd3: ;
                    default: begin
                        wr20(2, 28, sx32(dm_unpack(dm_q, 1'b0)));  // R starts
                        state <= ST_V_PRE;
                    end
                    endcase
                end
                5'd15: begin
                    case (fx_step)
                    4'd0: dm_a <= 14'(rg_w11[28]) + rot;
                    4'd1: ;
                    4'd2: begin
                        wr20(2, 28, sx32(add20(rf_w2[28][19:0], dm_unpack(dm_q, 1'b0), 1'b0)));
                        dm_a <= 14'(rg_w3[29]) + rot;
                    end
                    4'd3: ;
                    default: begin
                        wr20(3, 28, sx32(dm_unpack(dm_q, 1'b0)));  // u
                        state <= ST_V_PRE;
                    end
                    endcase
                end
                5'd16: begin
                    case (fx_step)
                    4'd0: dm_a <= 14'(rg_w7[29]) + rot;
                    4'd1: ;
                    4'd2: begin
                        wr20(2, 28, sx32(add20(add20(dm_unpack(dm_q, 1'b0),
                                                   rf_w2[28][19:0], 1'b0),
                                             rf_w3[28][19:0], 1'b0)));
                        dm_a  <= 14'(rg_w1[29]) + rot;
                        dm_d  <= dm_pack(rf_w4[28][19:0]);         // right y_A
                        dm_we <= 1'b1;
                    end
                    4'd3: begin
                        dm_a  <= 14'(rg_w8[28]) + rot;
                        dm_d  <= dm_pack(rf_w1[28][19:0]);         // left z_B
                        dm_we <= 1'b1;
                    end
                    default: state <= ST_V_PRE;
                    endcase
                end

                // ---- modulated taps (S6.7) ----
                5'd17: begin
                    case (fx_step)
                    4'd0: dm_a <= 14'(rg_w10[29]) + rot + 14'd1;   // RD+
                    4'd1: ;
                    4'd2: begin
                        fx_lead0 <= dm_unpack(dm_q, 1'b0);
                        dm_a  <= 14'(rg_w9[28]) + rot;
                        dm_d  <= dm_pack(rf_w5[29][19:0]);         // left y_B
                        dm_we <= 1'b1;
                    end
                    default: state <= ST_V_PRE;
                    endcase
                end
                5'd18: begin
                    case (fx_step)
                    4'd0: dm_a <= 14'(rg_w11[29]) + rot + 14'd1;   // RD+
                    4'd1: ;
                    default: begin
                        fx_lead1 <= dm_unpack(dm_q, 1'b0);
                        state <= ST_V_PRE;
                    end
                    endcase
                end
                5'd19, 5'd20: begin
                    case (fx_step)
                    4'd0: dm_a <= 14'((scan_p == 5'd19) ? rg_w10[29]
                                                        : rg_w11[29]) + rot;
                    4'd1: ;
                    4'd2: begin
                        t_s = dm_unpack(dm_q, 1'b0);
                        t_u = (scan_p == 5'd19) ? fx_lead0 : fx_lead1;
                        // only the high byte of the depth word is read (S6.7.1)
                        w_t = (scan_p == 5'd19) ? rg_w9[31] : rg_w10[31];
                        p_a = mul20x8(t_s, $signed(w_t[15:8]));
                        p_b = mul20x8(t_u, $signed(w_t[15:8]));
                        // the subtraction consumes the carry, so -a*s is
                        // truncated while +a*lead is carry-rounded (S6.7.2)
                        t_z = sub20(t_s, 20'(p_a >>> 6));
                        t_y = add20(t_z, 20'(p_b >>> 6), p_b[5]);
                        if (scan_p == 5'd19) begin
                            wr20(5, 29, sx32(t_y));
                            dm_a  <= 14'(rg_w4[29]) + rot;
                            dm_d  <= dm_pack(rf_w4[29][19:0]);     // right z_B
                            dm_we <= 1'b1;
                        end else begin
                            wr20(1, 28, sx32(t_y));
                            dm_a  <= 14'(rg_w5[29]) + rot;
                            dm_d  <= dm_pack(rf_w0[28][19:0]);     // right y_B
                            dm_we <= 1'b1;
                        end
                    end
                    4'd3: begin
                        if (scan_p == 5'd20) begin
                            dm_a  <= 14'(rg_w9[29]) + rot;
                            dm_d  <= dm_pack(rf_w1[29][19:0]);     // chorus input
                            dm_we <= 1'b1;
                        end else
                            state <= ST_V_PRE;
                    end
                    default: state <= ST_V_PRE;
                    endcase
                end

                // ---- modulation sweep (S7.1, math-pitch.md S12) ----
                5'd31: begin
                    t_a = rf_w4[31][19:0];
                    st_r = step_addr(t_a, rg_w8[31][15],
                                     rf_w2[31][19:0], rf_w0[31][19:0],
                                     rg_w7[31][6], rg_w7[31][7]);
                    // exactly one step per pass, whatever the increment (S12.1)
                    {sw_steps, sw_frac} = {3'd0, rg_w8[31][13:0]} +
                                          {1'b0, rg_w0[rg_w7[31][4:0]]};
                    if (|sw_steps) begin
                        t_b = st_r[20:1];
                        t_z = {19'd0, st_r[0]};
                    end else begin
                        t_b = t_a;
                        t_z = {19'd0, rg_w8[31][15]};
                    end
                    // the sweep's own write-back is suppressed on the first
                    // pass; the two tap-base writes are not (S10.2.1)
                    if (!first_pass) begin
                        if (rg_w7[31][5]) wr20(4, 31, sx32(t_b));
                        wr16(8, 31, {t_z[0], rg_w8[31][14], sw_frac});
                    end
                    t_u = (!first_pass && rg_w7[31][5]) ? t_b : t_a;
                    wr16(10, 29, 16'(rf_w0[31][19:0] -
                                        (t_u - rf_w2[31][19:0])));
                    wr16(11, 29, 16'(t_u));
                    state <= ST_V_PRE;
                end

                default: state <= ST_V_PRE;                    // idle positions
                endcase
            end

            // =======================================================
            // voice service
            // =======================================================
            ST_V_PRE: begin
                dbg_section <= 2'd2;
                v_sptr  <= rf_w4[slot_i[4:0]][19:0];
                v_sloop <= rf_w2[slot_i[4:0]][19:0];
                v_sstop <= rf_w0[slot_i[4:0]][19:0];
                v_sref  <= rf_w5[slot_i[4:0]][19:0];
                v_flp   <= fsx(rf_w3[slot_i[4:0]]);
                v_fbp   <= fsx(rf_w1[slot_i[4:0]]);
                v_pan   <= rg_w1[slot_i[4:0]];
                v_fxsend<= rg_w2[slot_i[4:0]];
                v_vctl  <= rg_w6[slot_i[4:0]];
                v_vcfg  <= rg_w7[slot_i[4:0]];
                v_phase <= rg_w8[slot_i[4:0]];
                v_lev0  <= rg_w9[slot_i[4:0]];
                v_lev1  <= rg_w10[slot_i[4:0]];
                v_lev2  <= rg_w11[slot_i[4:0]];
                v_cmd0  <= rg_w3[slot_i[4:0]];
                v_cmd1  <= rg_w4[slot_i[4:0]];
                v_cmd2  <= rg_w5[slot_i[4:0]];
                v_nib   <= rg_w7[slot_i[4:0]][15:12];
                v_sref0 <= rf_w5[slot_i[4:0]][19:0];   // interpolator base
                v_r     <= rg_w8[slot_i[4:0]][13:7];   // pre-increment

                // slots 28..31 have no key bit and can never be keyed (Q13)
                blk_k = (slot_i < 6'd28) && keyen_comm[slot_i[4:0]]
                                         && keyen_pend[slot_i[4:0]];
                v_key    <= blk_k;
                v_active <= blk_k &&  rg_w7[slot_i[4:0]][5];
                v_kon    <= blk_k && !rg_w7[slot_i[4:0]][5];

                {v_steps, v_frac} <=
                    {3'd0, rg_w8[slot_i[4:0]][13:0]} +
                    {1'b0, rg_w0[rg_w7[slot_i[4:0]][4:0]]};

                state <= ST_V_EXPA;
            end

            // ---- exponent prefetch (S6.3) ----
            ST_V_EXPA: begin
                t_a   = v_phase[15] ? v_sloop : v_sstop;       // TGT
                bcmp  = (t_a[19:4] == v_sptr[19:4]);
                t_na  = (!v_vcfg[6] && bcmp) ? v_sloop : v_sptr;
                n4    = t_na[4];
                x2    = n4 ^ v_vcfg[7];
                chk   = x2 & v_active;
                x1    = v_phase[15] ^ (~bcmp);
                nadd  = v_vcfg[6] ? (chk & x1) : ((~bcmp) & chk);
                nsub  = v_vcfg[6] & (~x1) & v_active & (~x2);
                t_z   = {5'd0, t_na[19:5]};
                if (nadd) t_z = v_vcfg[7] ? (t_z - 20'd1) : (t_z + 20'd1);
                if (nsub) t_z = v_vcfg[7] ? (t_z + 20'd1) : (t_z - 20'd1);
                v_nsel <= n4 ^ ((v_vcfg[6] | (~bcmp)) & v_vcfg[5]);

                // end-of-wave flag: the carry out of a 20-bit add, taken
                // from the pre-walk state, sense inverted by DIR (S7.6)
                ef_sum = v_kon ? ({2'd0, t_a}    + {2'd0, v_sloop})
                               : ({2'd0, v_sptr} + {2'd0, ((~v_sloop) + 20'd1)});
                v_ef <= ef_sum[20] ^ v_vcfg[7];

                walk_k <= 3'd0;
                v_a    <= v_sptr;
                v_d    <= v_phase[15];
                if (wv_bank({v_vcfg[11:8], t_z}) >= 3'd3) begin
                    v_xnew <= 4'd0;                            // reads as 0x00
                    state  <= ST_V_WALKA;
                end else begin
                    wv_req  <= 1'b1;
                    wv_a    <= wv_pack({v_vcfg[11:8], t_z});
                    wv_slot <= slot_i[4:0];
                    state   <= ST_V_EXPW;
                end
            end

            ST_V_EXPW: if (wv_ack) begin
                wv_req <= 1'b0;
                v_xnew <= v_nsel ? wv_data[7:4] : wv_data[3:0];
                state  <= ST_V_WALKA;
            end

            // ---- four-step walk (S7.4): four fetches whatever STEPS is ----
            ST_V_WALKA: begin
                if (walk_k == 3'd4) begin
                    // k = 4 takes the capture but not the fetch, and PPDIR is
                    // deliberately not captured here (S7.4.1)
                    if (v_steps >= 3'd4) begin
                        v_anext   <= v_a;
                        v_leftblk <= (v_a[19:4] != v_sptr[19:4]);
                    end
                    state <= ST_V_INTERP;
                end else if (wv_bank({v_vcfg[11:8], v_a}) >= 3'd3) begin
                    v_byte <= 8'd0;
                    state  <= ST_V_WALKD;
                end else begin
                    wv_req  <= 1'b1;
                    wv_a    <= wv_pack({v_vcfg[11:8], v_a});
                    wv_slot <= slot_i[4:0];
                    state   <= ST_V_WALKW;
                end
            end

            ST_V_WALKW: if (wv_ack) begin
                wv_req <= 1'b0;
                v_byte <= wv_data;
                state  <= ST_V_WALKD;
            end

            ST_V_WALKD: begin
                blk_k = (v_a[19:4] == v_sptr[19:4]);
                e_k   = blk_k ? v_nib : v_xnew;                // S8.1
                sh_k  = 4'd10 - e_k;                           // (10-E) mod 16
                q_t   = 20'($signed({v_byte[7], v_byte, 11'd0}) >>> sh_k);

                if ({1'b0, v_steps} >= {1'b0, walk_k} + 4'd1)
                    v_sref <= add20(v_sref, 20'(q_t >>> 1), q_t[0]);

                if ((walk_k == 3'd0) || (v_steps >= walk_k)) begin
                    v_anext   <= v_a;
                    v_leftblk <= ~blk_k;
                    v_dnext   <= v_d;
                end

                case (walk_k)
                    3'd0: begin v_samp0 <= $signed(v_byte); v_sh0 <= sh_k; end
                    3'd1: begin v_samp1 <= $signed(v_byte); v_sh1 <= sh_k; end
                    3'd2: begin v_samp2 <= $signed(v_byte); v_sh2 <= sh_k; end
                    default: ;
                endcase

                st_r   = step_addr(v_a, v_d, v_sloop, v_sstop,
                                   v_vcfg[6], v_vcfg[7]);
                v_a    <= st_r[20:1];
                v_d    <= st_r[0];
                walk_k <= walk_k + 3'd1;
                state  <= ST_V_WALKA;
            end

            // ---- fractional-phase interpolation (S9.2) ----
            // Two truncations, then one half-up round; they are not
            // equivalent to a single rounded multiply (S9.4).  One tap
            // per state so the three products are not one combinational cone.
            ST_V_INTERP: begin
                p_a = mul20x8({2'd0, INTERP_LUT[0][v_r], 6'd0}, v_samp0);
                q_v = ((p_a >>> 8) <<< 1) >>> v_sh0;
                v_y   <= add20(v_sref0, 20'(q_v >>> 1), q_v[0]);
                state <= ST_V_INTERP1;
            end
            ST_V_INTERP1: begin
                p_b = mul20x8({2'd0, INTERP_LUT[1][v_r], 6'd0}, v_samp1);
                q_v = ((p_b >>> 8) <<< 1) >>> v_sh1;
                v_y   <= add20(v_y, 20'(q_v >>> 1), q_v[0]);
                state <= ST_V_INTERP2;
            end
            ST_V_INTERP2: begin
                p_c = mul20x8({2'd0, INTERP_LUT[2][v_r], 6'd0}, v_samp2);
                q_v = ((p_c >>> 8) <<< 1) >>> v_sh2;
                v_y   <= add20(v_y, 20'(q_v >>> 1), q_v[0]);
                state <= ST_V_FILT1;
            end

            // ---- two-pole TVF (math-filter.md S5) ----
            // The topology, shift amounts, carry injections, operand ages and
            // output tap are the same on both revisions; red32() is the only
            // difference (math-filter.md S5, mk2-deltas.md S3.2).  One
            // product-and-add per state; v_flpn holds t, then FLP'.
            ST_V_FILT1: begin
                f_p = $signed(red32(v_fbp)) * $signed(v_lev2[15:8]);   // Phi
                f_a = red32(red32(v_flp) + red32(32'(f_p >>> 6))
                            + {31'd0, f_p[5]});
                v_flpn <= f_a;
                state  <= ST_V_FILT1B;
            end
            ST_V_FILT1B: begin
                f_q = $signed(red32(v_fbp)) * $signed({1'b0, v_lev2[7:1]});
                f_b = red32(v_flpn + red32(32'(f_q >>> 13))
                            + {31'd0, f_q[12]});                       // FLP'
                v_flpn <= f_b;
                state  <= ST_V_FILT1C;
            end
            ST_V_FILT1C: begin
                f_r = $signed(red32(v_fbp)) * $signed({1'b0, v_vctl[14:8]});
                f_d = red32(v_flpn + red32(32'(f_r >>> 6))
                            + {31'd0, f_r[5]});                        // D
                // XIN is reduced with sx20 on both revisions (D1-W5)
                f_z = red32({{12{v_y[19]}}, v_y} - f_d);               // FDIF
                v_fdif <= f_z;
                // the output tap is 20 bits on both revisions (D1-W6)
                v_yf   <= v_vctl[1] ? f_z[19:0] : v_flpn[19:0];
                state  <= ST_V_FILT2;
            end

            ST_V_FILT2: begin
                f_p = $signed(red32(v_fdif)) * $signed(v_lev2[15:8]);  // Qhi
                f_q = $signed(red32(v_fdif)) * $signed({1'b0, v_lev2[7:1]});
                f_a = red32(red32(v_fbp) + red32(32'(f_p >>> 6))
                            + {31'd0, f_p[5]});
                v_fbpn <= red32(f_a + red32(32'(f_q >>> 13))
                                + {31'd0, f_q[12]});
                state  <= ST_V_ENV;
            end

            // ---- envelopes, after the filter has read LEV2 (S1, C5-O1) ----
            ST_V_ENV: begin
                ev = env_calc(v_cmd0, v_lev0, v_active, 1'b0, 1'b0,
                              first_pass, rot);
                v_nl0 <= ev[31:16];  v_g0 <= ev[15:0];
                ev = env_calc(v_cmd1, v_lev1, v_active, 1'b1, 1'b0,
                              first_pass, rot);
                v_nl1 <= ev[31:16];  v_g1 <= ev[15:0];
                ev = env_calc(v_cmd2, v_lev2, v_active, 1'b0, 1'b1,
                              first_pass, rot);
                v_nl2 <= ev[31:16];
                state <= ST_V_TVA1;
            end

            ST_V_TVA1: begin v_x1 <= tva(v_yf, v_g0); state <= ST_V_TVA2; end
            ST_V_TVA2: begin v_x1 <= tva(v_x1, v_g1); state <= ST_V_MIX; end

            // ---- pan, sends, accumulation, write-back ----
            ST_V_MIX: begin
                // an inactive slot substitutes zero coefficients, not a zero
                // sample: its datapath still runs (Q17, S3.5.2)
                p_a = v_active ? mul20x8(v_x1, $signed(v_pan[15:8]))    : 28'sd0;
                p_b = v_active ? mul20x8(v_x1, $signed(v_pan[7:0]))     : 28'sd0;
                p_c = v_active ? mul20x8(v_x1, $signed(v_fxsend[15:8])) : 28'sd0;
                p_d = v_active ? mul20x8(v_x1, $signed(v_fxsend[7:0]))  : 28'sd0;

                if (scan_last) begin
                    sum_l <= add20(rf_w1[31][19:0], 20'(p_a >>> 6), p_a[5]);
                    sum_r <= add20(rf_w3[31][19:0], 20'(p_b >>> 6), p_b[5]);
                end else begin
                    wr20(1, 31, sx32(add20(rf_w1[31][19:0], 20'(p_a >>> 6), p_a[5])));
                    wr20(3, 31, sx32(add20(rf_w3[31][19:0], 20'(p_b >>> 6), p_b[5])));
                end
                bus0 <= add20(bus0, 20'(p_c >>> 6), p_c[5]);
                bus1 <= add20(bus1, 20'(p_d >>> 6), p_d[5]);
                state <= ST_V_WB;
            end

            // The voice write-back.  Split from the accumulation above only
            // because both touch 20-bit planes 1 and 3 — the accumulators at
            // slot 31 and the filter state at this slot — and one plane takes
            // one write per cycle.  Everything it uses is already latched.
            ST_V_WB: begin
                // ---- write-back ----
                // SREF is written unconditionally, even on the suppressed
                // first pass (S8.3); the filter's own state writes are not
                // suppressed either (C5-N1).
                wr20(5, slot_i[4:0], sx32(v_sref));
                wr20(3, slot_i[4:0], v_flpn);
                wr20(1, slot_i[4:0], v_fbpn);
                wr16(9, slot_i[4:0], v_nl0);
                wr16(10, slot_i[4:0], v_nl1);
                wr16(11, slot_i[4:0], v_nl2);

                // the line asserts even on the suppressed first pass; only
                // IRQLAT, which lives in the PHASE word, misses its write
                blk_k = v_active & v_vctl[0] & ~v_phase[14] & ~irq_line & v_ef;

                if (!first_pass) begin
                    if (v_active) wr20(4, slot_i[4:0], sx32(v_anext));
                    wr16(8, slot_i[4:0], {v_dnext, (v_phase[14] | blk_k), v_frac});
                    if (v_key)
                        wr16(7, slot_i[4:0], {((v_leftblk | v_kon) ? v_xnew : v_nib),
                             v_vcfg[11:6], 1'b1, v_vcfg[4:0]});
                end
                if (blk_k) begin
                    irq_line <= 1'b1;
                    irqslot  <= slot_i[4:0];
                end

                // inactive-voice clear (regmap.md S3.9, Q16): the 16-bit
                // clears always happen, the 20-bit ones are suppressed on
                // the first pass out of reset
                if (!v_active) begin
                    wr16(8, slot_i[4:0], 16'd0);
                    wr16(9, slot_i[4:0], 16'd0);
                    wr16(10, slot_i[4:0], 16'd0);
                    if (!first_pass) begin
                        wr20(5, slot_i[4:0], 32'd0);
                        wr20(3, slot_i[4:0], 32'd0);
                        wr20(1, slot_i[4:0], 32'd0);
                    end
                end

                if (scan_last) state <= ST_TICKEND;
                else begin
                    slot_i <= slot_i + 6'd1;
                    state  <= ST_SLOT;
                end
            end

            // =======================================================
            ST_TICKEND: begin
                dbg_section <= 2'd3;
                // slot 31's RUN is forced set at the end of every pass, so
                // the sweep runs from the third pass onward (regmap.md S6)
                if (!first_pass) wr16(7, 31, rg_w7[31] | 16'h0020);
                first_pass <= 1'b0;
                cyc        <= cyc + (({59'd0, slotcfg[4:0]} + 64'd2) * 64'd25);
                tick_done  <= 1'b1;
                state      <= ST_IDLE;
            end

            default: state <= ST_IDLE;
            endcase
        end

        // -----------------------------------------------------------
        // Register-file write ports.  Exactly one write statement per
        // plane, in the same always_ff that produced the request, so the
        // blocking triples above stay plain intra-cycle temporaries and
        // there is no cross-block ordering to depend on.  This is what
        // lets each plane map to a single-write-port distributed RAM.
        // -----------------------------------------------------------
        if (p_we[0]) rf_w0[p_wa[0]] <= p_wd[0][19:0];
        if (p_we[1]) rf_w1[p_wa[1]] <= p_wd[1][RFW-1:0];
        if (p_we[2]) rf_w2[p_wa[2]] <= p_wd[2][19:0];
        if (p_we[3]) rf_w3[p_wa[3]] <= p_wd[3][RFW-1:0];
        if (p_we[4]) rf_w4[p_wa[4]] <= p_wd[4][19:0];
        if (p_we[5]) rf_w5[p_wa[5]] <= p_wd[5][19:0];

        if (q_we[0])  rg_w0 [q_wa[0]]  <= q_wd[0];
        if (q_we[1])  rg_w1 [q_wa[1]]  <= q_wd[1];
        if (q_we[2])  rg_w2 [q_wa[2]]  <= q_wd[2];
        if (q_we[3])  rg_w3 [q_wa[3]]  <= q_wd[3];
        if (q_we[4])  rg_w4 [q_wa[4]]  <= q_wd[4];
        if (q_we[5])  rg_w5 [q_wa[5]]  <= q_wd[5];
        if (q_we[6])  rg_w6 [q_wa[6]]  <= q_wd[6];
        if (q_we[7])  rg_w7 [q_wa[7]]  <= q_wd[7];
        if (q_we[8])  rg_w8 [q_wa[8]]  <= q_wd[8];
        if (q_we[9])  rg_w9 [q_wa[9]]  <= q_wd[9];
        if (q_we[10]) rg_w10[q_wa[10]] <= q_wd[10];
        if (q_we[11]) rg_w11[q_wa[11]] <= q_wd[11];
    end

    // =================================================================
    // observability (port-contract.md S8)
    // =================================================================
`ifdef SYNTHESIS
    assign state_hash  = 64'd0;
    assign dbg_state32 = 32'd0;
    assign dbg_state16 = 16'd0;
`else
    always_comb begin
        state_hash = 64'd0;
        for (int c = 0; c < 32; c++) begin
            for (int i = 0; i < 8; i++)
                state_hash = state_hash + {32'd0, dbg_w32(3'(i), 5'(c))};
            for (int j = 0; j < 16; j++)
                state_hash = state_hash + {48'd0, rd16(4'(j), 5'(c))};
        end
        state_hash = state_hash + {32'd0, fsx(rf_w1[31])} + {32'd0, fsx(rf_w3[31])}
                                + {32'd0, sx32(bus0)}  + {32'd0, sx32(bus1)}
                                + {63'd0, irq_line}    + {56'd0, status_byte}
                                + {40'd0, peek_addr}   + {56'd0, peek_byte};
    end
    assign dbg_state32 = dbg_w32(dbg_idx[2:0], dbg_slot);
    assign dbg_state16 = rd16(dbg_idx, dbg_slot);
`endif

    assign dbg_mix_l = fsx(rf_w1[31]);
    assign dbg_mix_r = fsx(rf_w3[31]);
    assign dbg_fx0   = sx32(bus0);
    assign dbg_fx1   = sx32(bus1);

    // reserved loader port is ignored entirely (S8.1)
    wire _unused = &{1'b0, rom_we, rom_sel, rom_addr, rom_data, 1'b0};

endmodule

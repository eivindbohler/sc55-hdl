// SPDX-License-Identifier: GPL-2.0-or-later
//
// Copyright (C) 2026 Eivind Bøhler
//
// Derived from the sub-MCU emulation in Nuked-SC55,
// https://github.com/jcmoyer/Nuked-SC55:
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
// sm37450_cpu — SC-55mkII MIDI sub-processor
//
// Implements the pin contract of sm37450/port-contract.md and the behaviour
// of sm37450/isa.md and sm37450/quirks.md.  References in comments name those
// documents: S<n> is an isa.md / port-contract.md section, Q<n> a quirk id.
//
// One clock, one flat service FSM.  A service slot is the interrupt poll,
// then one instruction unless the part is stopped, then the peripheral
// advance (port-contract.md S4).  Every memory access — instruction bytes,
// operands, stack, vectors — goes through one shared bus state, so the
// thirteen-line decode and every read and write side effect live in exactly
// one place.
// ===========================================================================

`default_nettype none

module sm37450_cpu (
    // ---- clock and reset -------------------------------------------------
    input  wire         clk,
    input  wire         rst_n,

    // ---- program memory fetch --------------------------------------------
    output logic        pm_req,
    output logic [11:0] pm_addr,
    input  wire  [7:0]  pm_data,
    input  wire         pm_ack,

    // ---- execution pacing -------------------------------------------------
    input  wire         step,
    output logic        busy,
    output logic        retire,
    output logic        did_exec,

    // ---- host-facing window ------------------------------------------------
    input  wire         h_req,
    input  wire         h_we,
    input  wire  [7:0]  h_addr,
    input  wire  [7:0]  h_wdata,
    output logic [7:0]  h_rdata,
    output logic        h_ack,

    // ---- serial receive line ------------------------------------------------
    input  wire         rx_valid,
    input  wire  [7:0]  rx_data,
    output logic        rx_take,
    output logic        rx_enabled,

    // ---- outbound request line ----------------------------------------------
    output logic        req_out,

    // ---- parallel port latches ----------------------------------------------
    output logic [7:0]  p0_out,
    output logic [7:0]  p0_dir,
    output logic [7:0]  p1_out,
    output logic [7:0]  p1_dir,

    // ---- shared-window write strobe ------------------------------------------
    output logic        sw_valid,
    output logic [7:0]  sw_addr,
    output logic [7:0]  sw_data,

    // ---- internal clock counter ----------------------------------------------
    output logic [63:0] clk_count,

    // ---- state read-back (verification only) ---------------------------------
    input  wire  [2:0]  dbg_sel,
    input  wire  [7:0]  dbg_idx,
    output logic [7:0]  dbg_rdata
);

    // =================================================================
    // architectural state (S1.1)
    // =================================================================
    logic [7:0]  reg_a, reg_x, reg_y, reg_s, reg_ps;
    logic [15:0] reg_pc;
    logic        stopped;

    // PS is N V T B D I Z C from bit 7 down to bit 0 (S1.2).  B and V are
    // named for completeness: nothing this part reaches computes them, and
    // the only route that can set them is RTI restoring the whole byte.  D
    // and T are named for the same reason: the flag instructions that write
    // them now carry their bit number in the decode ROM.
    localparam int F_C = 0, F_Z = 1, F_I = 2, F_D = 3,
                   F_B = 4, F_T = 5, F_V = 6, F_N = 7;
    /* verilator lint_off UNUSEDPARAM */
    localparam int F_B_UNUSED = F_B, F_V_UNUSED = F_V,
                   F_D_UNUSED = F_D, F_T_UNUSED = F_T;
    /* verilator lint_on UNUSEDPARAM */

    // =================================================================
    // storage
    // =================================================================
    logic [7:0] ram [0:127];      // [0x0000]-[0x007F]
    logic [7:0] shm [0:191];      // [0x0200]-[0x02BF]
    logic [7:0] flg [0:23];       // [0x00C0]-[0x00D7], read-only to the part
    logic [7:0] sfr [0:31];       // stored bytes; not what every read returns

    // State that is not an SFR stored byte (S10, dbg_sel = 5).  SFR[0x00] and
    // SFR[0x01] have no stored byte of their own — they route to the port 1
    // latches, and their stored bytes stay zero for ever.
    logic [7:0]  tmr_pre, tmr_cnt;   // timer live counts (Q04)
    logic [7:0]  rx_hold;            // serial receive holding byte
    logic        rx_full;            // receive-full flag, SFR[0x09][1]
    logic [15:0] rx_wait;            // internal clocks left before the next take

    // =================================================================
    // service FSM
    //
    // A slot is: the interrupt poll (folded into the step edge), the
    // instruction, and the peripheral advance (folded into whichever cycle
    // finishes the instruction).  Program fetches are pipelined one byte per
    // cycle: the byte arriving at an edge decides the next fetch, so a
    // zero-latency server costs one cycle per program byte rather than
    // three.  Internal accesses are combinational and happen in the cycle
    // that needs them, so an operand read costs nothing beyond its execute.
    // =================================================================
    typedef enum logic [4:0] {
        S_RST0, S_RST1,
        S_IDLE,
        S_INT1, S_INT2, S_INT3, S_INT4,
        S_F0, S_F0B, S_F1, S_F2,
        S_PTA, S_PTB,
        S_EXEC, S_MULTI,
        S_TICK, S_RET
    } state_e;

    state_e state;
    logic [2:0] mstep;                 // sub-step of a multi-cycle instruction
    logic [1:0] tick_n;                // prescaler step of the peripheral tail

    logic [7:0]  opr1, opr2, ptr_lo;
    logic [2:0]  bitn;    // the bit number the opcode carries (S4)
    logic [15:0] ea;
    logic        exec_flag;
    logic [3:0]  irq_src;
    logic        fprog;                // the byte in flight comes from the ROM
    logic        dprog;                // the data operand comes from the ROM

    // =================================================================
    // decode (S4, S5)
    // =================================================================
    typedef enum logic [3:0] {
        M_IMP, M_ACC, M_IMM, M_ZP, M_ZPX, M_ZPY, M_ABS, M_ABX, M_ABY,
        M_REL, M_IMMZP, M_SPG, M_IZX, M_IZY, M_IND, M_INDZP
    } mode_e;

    typedef enum logic [5:0] {
        C_BAD, C_NOP, C_LDA, C_LDX, C_LDY, C_STA, C_STX, C_STY, C_LDM,
        C_ORA, C_AND, C_CMP, C_CPX, C_CPY, C_INC, C_DEC,
        C_TAX, C_TXA, C_TXS, C_PHA, C_PLA, C_INCA, C_DECA, C_INX, C_INY,
        C_SEB, C_CLB, C_BBS, C_BBC, C_BR, C_JMP, C_JSR, C_RTS, C_RTI,
        C_FLAG, C_STP
    } cls_e;

    // ---------------------------------------------------------------------
    // The decode ROM.
    //
    // Everything the sequencer needs to know about an opcode byte -- its
    // class and addressing mode, a branch condition or a flag select, how
    // many operand bytes follow, and the three derived questions the fetch
    // and execute states ask -- is one word per byte.  The two wide cases
    // this replaces (a hundred-arm map from the byte to class and mode, and
    // a second, independent map from the byte to its operand count) were
    // pure tables over one byte, which is what block RAM is for; the
    // instrument has tiles to spare and no LUTs.
    //
    //   [5:0]   cl        instruction class
    //   [9:6]   md        addressing mode
    //   [12:10] brcond    branch condition (S5.9)
    //   [15:13] flagsel   which PS bit a flag instruction writes
    //   [16]    flagval   the value it writes
    //   [18:17] n_opr     operand bytes following the opcode
    //   [19]    is_ptr    the mode fetches a pointer first
    //   [20]    needs_ld  it reads a memory operand before acting
    //
    // The read is registered and loaded in the cycle S_F0 takes the opcode
    // byte off the bus, so the word is valid from S_F0B onward -- every
    // state that consults it -- and holds until the next opcode.
    (* rom_style = "block" *)
    logic [20:0] decrom [0:255];
    logic [20:0] dec_q;
    logic        dec_ld;

    initial begin
        decrom[8'h00]=21'h000000; decrom[8'h01]=21'h120309; decrom[8'h02]=21'h0203DF; decrom[8'h03]=21'h02005B;
        decrom[8'h04]=21'h000000; decrom[8'h05]=21'h1200C9; decrom[8'h06]=21'h000000; decrom[8'h07]=21'h1400DB;
        decrom[8'h08]=21'h000000; decrom[8'h09]=21'h020089; decrom[8'h0A]=21'h000000; decrom[8'h0B]=21'h000059;
        decrom[8'h0C]=21'h000000; decrom[8'h0D]=21'h140189; decrom[8'h0E]=21'h000000; decrom[8'h0F]=21'h1200D9;
        decrom[8'h10]=21'h02025D; decrom[8'h11]=21'h120349; decrom[8'h12]=21'h00A022; decrom[8'h13]=21'h02005C;
        decrom[8'h14]=21'h000000; decrom[8'h15]=21'h120109; decrom[8'h16]=21'h000000; decrom[8'h17]=21'h1400DC;
        decrom[8'h18]=21'h000022; decrom[8'h19]=21'h140209; decrom[8'h1A]=21'h000056; decrom[8'h1B]=21'h00005A;
        decrom[8'h1C]=21'h000000; decrom[8'h1D]=21'h1401C9; decrom[8'h1E]=21'h000000; decrom[8'h1F]=21'h1200DA;
        decrom[8'h20]=21'h04019F; decrom[8'h21]=21'h12030A; decrom[8'h22]=21'h0202DF; decrom[8'h23]=21'h02005B;
        decrom[8'h24]=21'h000000; decrom[8'h25]=21'h1200CA; decrom[8'h26]=21'h000000; decrom[8'h27]=21'h1400DB;
        decrom[8'h28]=21'h000000; decrom[8'h29]=21'h02008A; decrom[8'h2A]=21'h000000; decrom[8'h2B]=21'h000059;
        decrom[8'h2C]=21'h000000; decrom[8'h2D]=21'h14018A; decrom[8'h2E]=21'h000000; decrom[8'h2F]=21'h1200D9;
        decrom[8'h30]=21'h02065D; decrom[8'h31]=21'h12034A; decrom[8'h32]=21'h000000; decrom[8'h33]=21'h02005C;
        decrom[8'h34]=21'h000000; decrom[8'h35]=21'h12010A; decrom[8'h36]=21'h000000; decrom[8'h37]=21'h1400DC;
        decrom[8'h38]=21'h010022; decrom[8'h39]=21'h14020A; decrom[8'h3A]=21'h000055; decrom[8'h3B]=21'h00005A;
        decrom[8'h3C]=21'h040288; decrom[8'h3D]=21'h1401CA; decrom[8'h3E]=21'h000000; decrom[8'h3F]=21'h1200DA;
        decrom[8'h40]=21'h000021; decrom[8'h41]=21'h000000; decrom[8'h42]=21'h000023; decrom[8'h43]=21'h02005B;
        decrom[8'h44]=21'h000000; decrom[8'h45]=21'h000000; decrom[8'h46]=21'h000000; decrom[8'h47]=21'h1400DB;
        decrom[8'h48]=21'h000013; decrom[8'h49]=21'h000000; decrom[8'h4A]=21'h000000; decrom[8'h4B]=21'h000059;
        decrom[8'h4C]=21'h04019E; decrom[8'h4D]=21'h000000; decrom[8'h4E]=21'h000000; decrom[8'h4F]=21'h1200D9;
        decrom[8'h50]=21'h000000; decrom[8'h51]=21'h000000; decrom[8'h52]=21'h000000; decrom[8'h53]=21'h02005C;
        decrom[8'h54]=21'h000000; decrom[8'h55]=21'h000000; decrom[8'h56]=21'h000000; decrom[8'h57]=21'h1400DC;
        decrom[8'h58]=21'h004022; decrom[8'h59]=21'h000000; decrom[8'h5A]=21'h000000; decrom[8'h5B]=21'h00005A;
        decrom[8'h5C]=21'h000000; decrom[8'h5D]=21'h000000; decrom[8'h5E]=21'h000000; decrom[8'h5F]=21'h1200DA;
        decrom[8'h60]=21'h000020; decrom[8'h61]=21'h000000; decrom[8'h62]=21'h000000; decrom[8'h63]=21'h02005B;
        decrom[8'h64]=21'h000000; decrom[8'h65]=21'h000000; decrom[8'h66]=21'h000000; decrom[8'h67]=21'h1400DB;
        decrom[8'h68]=21'h000014; decrom[8'h69]=21'h000000; decrom[8'h6A]=21'h000000; decrom[8'h6B]=21'h000059;
        decrom[8'h6C]=21'h04039E; decrom[8'h6D]=21'h000000; decrom[8'h6E]=21'h000000; decrom[8'h6F]=21'h1200D9;
        decrom[8'h70]=21'h000000; decrom[8'h71]=21'h000000; decrom[8'h72]=21'h000000; decrom[8'h73]=21'h02005C;
        decrom[8'h74]=21'h000000; decrom[8'h75]=21'h000000; decrom[8'h76]=21'h000000; decrom[8'h77]=21'h1400DC;
        decrom[8'h78]=21'h014022; decrom[8'h79]=21'h000000; decrom[8'h7A]=21'h000000; decrom[8'h7B]=21'h00005A;
        decrom[8'h7C]=21'h000000; decrom[8'h7D]=21'h000000; decrom[8'h7E]=21'h000000; decrom[8'h7F]=21'h1200DA;
        decrom[8'h80]=21'h021A5D; decrom[8'h81]=21'h020305; decrom[8'h82]=21'h000000; decrom[8'h83]=21'h02005B;
        decrom[8'h84]=21'h0200C7; decrom[8'h85]=21'h0200C5; decrom[8'h86]=21'h0200C6; decrom[8'h87]=21'h1400DB;
        decrom[8'h88]=21'h000000; decrom[8'h89]=21'h000000; decrom[8'h8A]=21'h000011; decrom[8'h8B]=21'h000059;
        decrom[8'h8C]=21'h040187; decrom[8'h8D]=21'h040185; decrom[8'h8E]=21'h040186; decrom[8'h8F]=21'h1200D9;
        decrom[8'h90]=21'h020A5D; decrom[8'h91]=21'h020345; decrom[8'h92]=21'h000000; decrom[8'h93]=21'h02005C;
        decrom[8'h94]=21'h020107; decrom[8'h95]=21'h020105; decrom[8'h96]=21'h020146; decrom[8'h97]=21'h1400DC;
        decrom[8'h98]=21'h000000; decrom[8'h99]=21'h040205; decrom[8'h9A]=21'h000012; decrom[8'h9B]=21'h00005A;
        decrom[8'h9C]=21'h000000; decrom[8'h9D]=21'h0401C5; decrom[8'h9E]=21'h000000; decrom[8'h9F]=21'h1200DA;
        decrom[8'hA0]=21'h020084; decrom[8'hA1]=21'h120302; decrom[8'hA2]=21'h020083; decrom[8'hA3]=21'h02005B;
        decrom[8'hA4]=21'h1200C4; decrom[8'hA5]=21'h1200C2; decrom[8'hA6]=21'h1200C3; decrom[8'hA7]=21'h1400DB;
        decrom[8'hA8]=21'h000000; decrom[8'hA9]=21'h020082; decrom[8'hAA]=21'h000010; decrom[8'hAB]=21'h000059;
        decrom[8'hAC]=21'h140184; decrom[8'hAD]=21'h140182; decrom[8'hAE]=21'h140183; decrom[8'hAF]=21'h1200D9;
        decrom[8'hB0]=21'h020E5D; decrom[8'hB1]=21'h120342; decrom[8'hB2]=21'h0203DE; decrom[8'hB3]=21'h02005C;
        decrom[8'hB4]=21'h120104; decrom[8'hB5]=21'h120102; decrom[8'hB6]=21'h120143; decrom[8'hB7]=21'h1400DC;
        decrom[8'hB8]=21'h000000; decrom[8'hB9]=21'h140202; decrom[8'hBA]=21'h000000; decrom[8'hBB]=21'h00005A;
        decrom[8'hBC]=21'h1401C4; decrom[8'hBD]=21'h1401C2; decrom[8'hBE]=21'h140203; decrom[8'hBF]=21'h1200DA;
        decrom[8'hC0]=21'h02008D; decrom[8'hC1]=21'h12030B; decrom[8'hC2]=21'h000000; decrom[8'hC3]=21'h02005B;
        decrom[8'hC4]=21'h1200CD; decrom[8'hC5]=21'h1200CB; decrom[8'hC6]=21'h1200CF; decrom[8'hC7]=21'h1400DB;
        decrom[8'hC8]=21'h000018; decrom[8'hC9]=21'h02008B; decrom[8'hCA]=21'h000000; decrom[8'hCB]=21'h000059;
        decrom[8'hCC]=21'h14018D; decrom[8'hCD]=21'h14018B; decrom[8'hCE]=21'h14018F; decrom[8'hCF]=21'h1200D9;
        decrom[8'hD0]=21'h02125D; decrom[8'hD1]=21'h12034B; decrom[8'hD2]=21'h000000; decrom[8'hD3]=21'h02005C;
        decrom[8'hD4]=21'h000000; decrom[8'hD5]=21'h12010B; decrom[8'hD6]=21'h12010F; decrom[8'hD7]=21'h1400DC;
        decrom[8'hD8]=21'h006022; decrom[8'hD9]=21'h14020B; decrom[8'hDA]=21'h000000; decrom[8'hDB]=21'h00005A;
        decrom[8'hDC]=21'h000000; decrom[8'hDD]=21'h1401CB; decrom[8'hDE]=21'h1401CF; decrom[8'hDF]=21'h1200DA;
        decrom[8'hE0]=21'h02008C; decrom[8'hE1]=21'h000000; decrom[8'hE2]=21'h000000; decrom[8'hE3]=21'h02005B;
        decrom[8'hE4]=21'h1200CC; decrom[8'hE5]=21'h000000; decrom[8'hE6]=21'h1200CE; decrom[8'hE7]=21'h1400DB;
        decrom[8'hE8]=21'h000017; decrom[8'hE9]=21'h000000; decrom[8'hEA]=21'h000001; decrom[8'hEB]=21'h000059;
        decrom[8'hEC]=21'h14018C; decrom[8'hED]=21'h000000; decrom[8'hEE]=21'h14018E; decrom[8'hEF]=21'h1200D9;
        decrom[8'hF0]=21'h02165D; decrom[8'hF1]=21'h000000; decrom[8'hF2]=21'h000000; decrom[8'hF3]=21'h02005C;
        decrom[8'hF4]=21'h000000; decrom[8'hF5]=21'h000000; decrom[8'hF6]=21'h12010E; decrom[8'hF7]=21'h1400DC;
        decrom[8'hF8]=21'h000000; decrom[8'hF9]=21'h000000; decrom[8'hFA]=21'h000000; decrom[8'hFB]=21'h00005A;
        decrom[8'hFC]=21'h000000; decrom[8'hFD]=21'h000000; decrom[8'hFE]=21'h1401CE; decrom[8'hFF]=21'h1200DA;
    end

    mode_e       md;
    cls_e        cl;
    logic  [2:0] brcond, flagsel;
    logic        flagval;
    logic  [1:0] n_opr;
    logic        is_ptr, needs_ld;

    always_comb begin
        cl       = cls_e'(dec_q[5:0]);
        md       = mode_e'(dec_q[9:6]);
        brcond   = dec_q[12:10];
        flagsel  = dec_q[15:13];
        flagval  = dec_q[16];
        n_opr    = dec_q[18:17];
        is_ptr   = dec_q[19];
        needs_ld = dec_q[20];
    end

    // =================================================================
    function automatic logic [7:0] ser_status(input logic full);
        ser_status = {6'b0, full, 1'b1} | 8'h04;
    endfunction

    // =================================================================
    // interrupt poll (S7.1)
    // =================================================================
    logic       irq_any;
    logic [3:0] irq_pick;
    always_comb begin
        logic s1, s2, s3, s4, s5, s6, s7, s8, s9;
        s1 = sfr[5'h06][3] & sfr[5'h1B][7] & sfr[5'h1C][7];
        s2 = sfr[5'h0A][3] & sfr[5'h1B][6] & sfr[5'h1C][6];
        s3 = sfr[5'h0E][3] & sfr[5'h1B][5] & sfr[5'h1C][5];
        s4 = sfr[5'h1F][7] & sfr[5'h1B][4] & sfr[5'h1C][4];  // gates live in
        s5 = sfr[5'h1F][6] & sfr[5'h1B][3] & sfr[5'h1C][3];  // the timer ctl (Q06)
        s6 = sfr[5'h1A][6] & sfr[5'h1A][7];                  // collision (Q17)
        // the transmit gates also take a send-permission input the
        // integration does not carry, so the gate is the control bit alone
        s7 = ~sfr[5'h06][4] & sfr[5'h1B][2] & sfr[5'h1C][2];
        s8 = ~sfr[5'h0A][4] & sfr[5'h1B][1] & sfr[5'h1C][1];
        s9 = ~sfr[5'h0E][4] & sfr[5'h1B][0] & sfr[5'h1C][0];
        irq_any = (s1|s2|s3|s4|s5|s6|s7|s8|s9) & ~reg_ps[F_I];
        if      (s1) irq_pick = 4'd1;            // strict priority (S7.1)
        else if (s2) irq_pick = 4'd2;
        else if (s3) irq_pick = 4'd3;
        else if (s4) irq_pick = 4'd4;
        else if (s5) irq_pick = 4'd5;
        else if (s6) irq_pick = 4'd6;
        else if (s7) irq_pick = 4'd7;
        else if (s8) irq_pick = 4'd8;
        else         irq_pick = 4'd9;
    end

    // The ten vectors fill 0xFFEC-0xFFFF and the table is read from the
    // bottom up, so the vector is an arithmetic step rather than a table:
    // source s takes 0xFFE - 2s, and the high half is the next byte up.
    wire [11:0] irq_v  = 12'hFFE - {7'd0, irq_src, 1'b0};

    // Its request bit walks down from bit 7 the same way, with the gap at
    // the collision source, which has no bit of its own (Q17).
    wire [7:0]  irq_b  = (irq_src == 4'd6) ? 8'h00
                       : 8'h80 >> (irq_src - (irq_src > 4'd6 ? 4'd2 : 4'd1));

    // =================================================================
    // flag helpers (S1.3)
    // =================================================================
    function automatic logic [7:0] set_nz(input logic [7:0] ps,
                                          input logic [7:0] r);
        set_nz = ps;
        set_nz[F_Z] = (r == 8'h00);
        set_nz[F_N] = r[7];
    endfunction

    function automatic logic [7:0] set_cmp(input logic [7:0] ps,
                                           input logic [7:0] a,
                                           input logic [7:0] m);
        logic [8:0] d;
        d = {1'b0, a} - {1'b0, m};
        set_cmp = ps;
        set_cmp[F_Z] = (d[7:0] == 8'h00);
        set_cmp[F_N] = d[7];
        set_cmp[F_C] = ~d[8];       // C = 1 exactly when a >= m unsigned
    endfunction

    wire br_taken = (brcond == 3'd0) ? ~reg_ps[F_N] :
                    (brcond == 3'd1) ?  reg_ps[F_N] :
                    (brcond == 3'd2) ? ~reg_ps[F_C] :
                    (brcond == 3'd3) ?  reg_ps[F_C] :
                    (brcond == 3'd4) ? ~reg_ps[F_Z] :
                    (brcond == 3'd5) ?  reg_ps[F_Z] : 1'b1;

    // the branch displacement is the last operand byte
    wire [7:0] rel   = (n_opr == 2'd2) ? opr2 : opr1;
    wire [15:0] pc_br = reg_pc + {{8{rel[7]}}, rel};


    // The internal (non-program) read, as a function so a state can use the
    // byte in the same cycle it names the address.  Side effects are applied
    // separately, once, by the access funnel at the bottom of the sequencer.
    function automatic logic [7:0] int_rd(input logic [12:0] a);
        logic [11:0] dl; logic [4:0] si;
        begin
            dl = a[11:0]; si = dl[4:0];
            if (a[12])                                int_rd = 8'h00;
            else if (dl <= 12'h07F)                   int_rd = ram[dl[6:0]];
            else if (dl >= 12'h0C0 && dl <= 12'h0D7)  int_rd = flg[5'(dl - 12'h0C0)];
            else if (dl >= 12'h0E0 && dl <= 12'h0FF)
                unique case (si)
                    5'h00:   int_rd = p1_out;
                    5'h01:   int_rd = p1_dir;
                    5'h05:   int_rd = ser_status(1'b0);
                    5'h08:   int_rd = rx_hold;
                    5'h09:   int_rd = ser_status(rx_full);
                    5'h0D:   int_rd = ser_status(1'b0);
                    5'h1D:   int_rd = tmr_pre;
                    5'h1E:   int_rd = tmr_cnt;
                    default: int_rd = sfr[si];
                endcase
            else if (dl >= 12'h200 && dl <= 12'h2BF) int_rd = shm_q;
            else                                     int_rd = 8'h00;
        end
    endfunction

    // The effective address.  One base, one index and one adder serve every
    // mode: the operand bytes are taken from the bus in the cycle they
    // arrive, so the address is ready at the edge that issues the operand
    // access.  The zero-page forms mask the sum to eight bits (Q07).
    wire  [7:0]  ea_o1 = (state == S_F1) ? b : opr1;
    wire  [7:0]  ea_o2 = (state == S_F2) ? b : opr2;
    logic [15:0] ea_base;
    logic [7:0]  ea_idx;
    logic        ea_zp;
    always_comb begin
        if (state == S_PTB) begin                 // the fetched pointer
            ea_base = {b, ptr_lo};
            ea_idx  = (md == M_IZY) ? reg_y : 8'h00;
            ea_zp   = 1'b0;
        end else begin
            unique case (md)
                M_ABS, M_ABX, M_ABY: begin ea_base = {ea_o2, ea_o1}; ea_zp = 1'b0; end
                M_SPG:               begin ea_base = {8'hFF, ea_o1}; ea_zp = 1'b0; end
                M_IMMZP:             begin ea_base = {8'h00, ea_o2}; ea_zp = 1'b1; end
                default:             begin ea_base = {8'h00, ea_o1}; ea_zp = 1'b1; end
            endcase
            unique case (md)
                M_ZPX, M_ABX, M_IZX: ea_idx = reg_x;
                M_ZPY, M_ABY:        ea_idx = reg_y;
                default:             ea_idx = 8'h00;
            endcase
        end
    end
    wire [15:0] ea_sum = ea_base + {8'h00, ea_idx};
    wire [15:0] ea_c   = ea_zp ? {8'h00, ea_sum[7:0]} : ea_sum;

    // =================================================================
    // outputs that are pure functions of state
    // =================================================================
    assign busy       = (state != S_IDLE);
    assign retire     = (state == S_RET);
    assign did_exec   = exec_flag;
    assign rx_enabled = sfr[5'h06][2];
    // a pure combinational function of two register bits (S7, Q20); the
    // polarity is the trap — a CLEAR control bit asserts
    assign req_out    = sfr[5'h0D][7] & ~sfr[5'h0E][5];

    // =================================================================
    // host-facing window decode (S2.3, S5)
    // =================================================================
    wire       hw_shm = (h_addr <= 8'hBF);
    wire [2:0] hw_blk = h_addr[7:5];             // 32-byte block for SFR[0x02]
    wire [4:0] hw_mb  = {3'b100, h_addr[1:0]};   // inbound  0x10..0x13
    wire [4:0] hw_mbo = {3'b101, h_addr[1:0]};   // outbound 0x14..0x17
    logic [7:0] h_rd_c;
    always_comb begin
        if      (hw_shm)          h_rd_c = shm_q;
        else if (h_addr == 8'hF5) h_rd_c = p1_out;
        else if (h_addr == 8'hF6) h_rd_c = p0_out;
        else if (h_addr == 8'hF7) h_rd_c = p0_dir;
        else if (h_addr >= 8'hF8 && h_addr <= 8'hFB) h_rd_c = sfr[hw_mbo];
        else if (h_addr == 8'hFF) h_rd_c = sfr[5'h19];
        else                      h_rd_c = 8'h00;   // undecoded (S2.3)
    end
    logic h_done;

    // =================================================================
    // the sequencer
    // =================================================================
    // Blocking working copies.  sfr[0x1C] and rx_full are touched by the
    // instruction, by the host window and by the peripheral advance, all of
    // which can land in one cycle now, so they are carried through the cycle
    // in program order and written back once at the bottom.
    logic [7:0]  w_req;
    logic        w_rxf;
    // internal access funnel: one read and one write per cycle, applied once
    logic        ia_rd, ia_wr, ia_raw;
    logic [7:0]  ia_wdb;
    // scratch
    logic [15:0] e;
    logic        fin;
    logic [15:0] n_rx;
    logic [7:0]  sh_off;
    // Write funnels.  Every execute arm sets these; one assignment at the
    // bottom of the sequencer performs the write, so the register file and
    // the status byte each cost one multiplexer instead of one per arm.
    logic        a_en, x_en, y_en;
    logic [1:0]  s_sel;             // 0 none, 1 pre-decrement, 2 post-increment, 3 <= res
    logic        pc_en, pc_inc;
    logic [15:0] pc_val;
    logic [1:0]  ps_sel;            // 0 none, 1 whole byte, 2 N/Z, 3 compare
    // The flag array is touched by a host write, a host read, and the part's
    // own read, never two in a cycle -- the host is served only at an
    // instruction boundary.  One funnel, so the array carries one write
    // decoder instead of three.  The shared block's write is the same shape.
    logic        fg_en, fg_set;
    logic [4:0]  fg_idx;
    logic [2:0]  fg_bit;
    logic [7:0]  fg_m;
    logic        shm_we;
    logic [7:0]  shm_wa, shm_wd;

    // Start a fetch of `a`: program bytes go over pm_*, anything else is
    // read combinationally by the state that receives it.  The address goes
    // through a variable so the bit-selects apply to a variable rather than
    // to a parenthesised expression, which is not IEEE 1800 syntax.
    `define ISSUE(a, nxt)                                        \
        fa = (a);                                                \
        fprog   <= fa[12];                                       \
        pm_req  <= fa[12];                                       \
        pm_addr <= fa[11:0];                                     \
        f_addr  <= fa;                                           \
        state   <= (nxt)

    logic [15:0] f_addr, fa;

    // ---------------------------------------------------------------------
    // The one internal read port.  Every state that reads something that is
    // not a program byte -- the fetch of a non-ROM byte, the operand load,
    // and each stack pop -- names its address here, and `rd_b` is the byte
    // for the whole cycle.  Only one of those is ever live in a cycle, so
    // one address mux replaces nine inlined copies of the region decode and
    // of the read ports on ram, shm, flg and the SFR file.  Side effects
    // stay where they were, in the access funnel at the bottom.
    logic [12:0] rd_a;
    logic [7:0]  rd_b;
    // The pushes are named here too, so this one address serves the access
    // funnel as well and the thirteen-line decode exists once rather than
    // twice.  Naming a push address in a cycle that does not push is
    // harmless: nothing reads the byte back.
    wire is_push = (state == S_IDLE) || (state == S_INT1) || (state == S_INT2)
                || (state == S_EXEC  && (cl == C_PHA || cl == C_JSR))
                || (state == S_MULTI &&  cl == C_JSR);
    always_comb begin
        if (is_push)
             rd_a = {5'h00, reg_s};              // the stack push
        else if (state == S_MULTI ||
            (state == S_EXEC && (cl == C_PLA || cl == C_RTS || cl == C_RTI)))
             rd_a = {5'h00, reg_s + 8'd1};       // the stack pop
        else if (state == S_EXEC)
             rd_a = ea[12:0];                    // the operand load
        else rd_a = f_addr[12:0];                // a byte outside the ROM
    end
    // One read port on the shared block.  The host window is served only at
    // an instruction boundary and the part's own access only inside an
    // instruction, so the two never want the array in the same cycle and one
    // address mux serves both.
    wire  [7:0] shm_ra = (state == S_IDLE) ? h_addr : 8'(rd_a[11:0] - 12'h200);
    // the thirteen-line decode (Q01, Q02), computed once for the read side
    // and the write side alike
    wire        ia_ram = !rd_a[12] && (rd_a[11:0] <= 12'h07F);
    wire        ia_sfr = !rd_a[12] && (rd_a[11:0] >= 12'h0E0) && (rd_a[11:0] <= 12'h0FF);
    wire        ia_shm = !rd_a[12] && (rd_a[11:0] >= 12'h200) && (rd_a[11:0] <= 12'h2BF);
    logic [7:0] shm_q;
    always_comb shm_q = shm[shm_ra];

    always_comb rd_b = int_rd(rd_a);

    // the byte the current access delivers
    wire [7:0] b = fprog ? pm_data : rd_b;

    // the opcode byte reaches the ROM in the cycle S_F0 takes it off the bus
    // The operand byte the instruction acts on: the loaded byte for the
    // modes that read memory, the immediate otherwise.
    wire [7:0] val_w = needs_ld ? (dprog ? pm_data : rd_b) : opr1;

    // ---------------------------------------------------------------------
    // The one result byte.
    //
    // Every arm of the execute case used to build its own value and hand it
    // to its own destination, which cost a multiplexer per destination per
    // arm.  Instead each class names a source and a function here, once, and
    // the register file, the status byte, the stack and the store path all
    // take `res`.  The arms downstream carry enables, not data.
    localparam logic [2:0] AF_PASS = 3'd0, AF_OR  = 3'd1, AF_AND = 3'd2,
                           AF_ANDN = 3'd3, AF_INC = 3'd4, AF_DEC = 3'd5;
    logic [7:0] ax, ay, res;
    logic [2:0] alu_f;
    // one shifter serves the bit-addressed forms and the flag instructions
    wire  [7:0] one_sh = 8'h01 << ((cl == C_FLAG) ? flagsel : bitn);
    wire  [7:0] acc_or_mem = (md == M_ACC) ? reg_a : val_w;

    always_comb begin
        ax = val_w; ay = val_w; alu_f = AF_PASS;
        unique case (state)
        S_IDLE:  ax = reg_pc[15:8];                  // the interrupt's push
        S_INT1:  ax = reg_pc[7:0];
        S_INT2:  begin ax = reg_ps; ay = 8'h04; alu_f = AF_OR; end  // PS[I] = 1
        S_MULTI: ax = (cl == C_JSR) ? reg_pc[7:0] : rd_b;
        default: unique case (cl)                    // S_EXEC and the rest
            C_ORA:        begin ax = reg_a; alu_f = AF_OR;  end
            C_AND:        begin ax = reg_a; alu_f = AF_AND; end
            C_INCA:       begin ax = reg_a; alu_f = AF_INC; end
            C_DECA:       begin ax = reg_a; alu_f = AF_DEC; end
            C_INX:        begin ax = reg_x; alu_f = AF_INC; end
            C_INY:        begin ax = reg_y; alu_f = AF_INC; end
            C_INC:        alu_f = AF_INC;
            C_DEC:        alu_f = AF_DEC;
            C_TAX, C_CMP, C_STA, C_PHA: ax = reg_a;
            C_TXA, C_TXS, C_CPX, C_STX: ax = reg_x;
            C_CPY, C_STY: ax = reg_y;
            C_JSR:        ax = reg_pc[15:8];
            C_PLA, C_RTS, C_RTI: ax = rd_b;
            C_SEB:        begin ax = acc_or_mem; ay = one_sh; alu_f = AF_OR;   end
            C_CLB:        begin ax = acc_or_mem; ay = one_sh; alu_f = AF_ANDN; end
            C_BBS, C_BBC: ax = acc_or_mem;
            C_FLAG:       begin ax = reg_ps; ay = one_sh;
                                alu_f = flagval ? AF_OR : AF_ANDN; end
            default: ;                               // ax = the operand
        endcase
        endcase
        unique case (alu_f)
            AF_OR:   res = ax |  ay;
            AF_AND:  res = ax &  ay;
            AF_ANDN: res = ax & ~ay;
            AF_INC:  res = ax + 8'd1;
            AF_DEC:  res = ax - 8'd1;
            default: res = ax;
        endcase
    end

    always_comb dec_ld = (state == S_F0) && (!fprog || pm_ack);
    always_ff @(posedge clk) if (dec_ld) dec_q <= decrom[b];

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            state     <= S_RST0;
            reg_a     <= 8'h00; reg_x <= 8'h00; reg_y <= 8'h00;
            reg_s     <= 8'h00; reg_ps <= 8'h00;    // PS[I] = 0 (Q21)
            reg_pc    <= 16'h0000;
            stopped   <= 1'b0;
            clk_count <= 64'd0;
            pm_req    <= 1'b0;  pm_addr <= 12'h000; f_addr <= 16'h0000;
            fprog     <= 1'b0;  dprog <= 1'b0;
            sw_valid  <= 1'b0;  sw_addr <= 8'h00; sw_data <= 8'h00;
            rx_take   <= 1'b0;
            h_ack     <= 1'b0;  h_rdata <= 8'h00; h_done <= 1'b0;
            exec_flag <= 1'b0;  mstep <= 3'd0;
            bitn <= 3'd0; opr1 <= 8'h00; opr2 <= 8'h00; ptr_lo <= 8'h00;
            ea <= 16'h0000;
            irq_src <= 4'd0;
        end else begin
            sw_valid = 1'b0;
            rx_take  = 1'b0;
            h_ack    <= 1'b0;
            h_done   <= 1'b0;
            w_req    = sfr[5'h1C];
            w_rxf    = rx_full;
            ia_rd    = 1'b0; ia_wr = 1'b0; ia_raw = 1'b0;
            fin      = 1'b0;
            a_en = 1'b0; x_en = 1'b0; y_en = 1'b0;
            s_sel = 2'd0;
            pc_en = 1'b0; pc_inc = 1'b0; pc_val = reg_pc;
            ps_sel = 2'd0;
            fg_en = 1'b0; fg_set = 1'b0; fg_idx = 5'd0; fg_bit = 3'd0;
            shm_we = 1'b0; shm_wa = 8'h00; shm_wd = 8'h00;

            // ---------------------------------------------------------
            // host window — served at an instruction boundary (S5).  The
            // host issues back-to-back accesses with no cycle where h_req is
            // low, so the re-arm is a one-cycle "just acknowledged" flag.
            // ---------------------------------------------------------
            if (h_req && !h_done && state == S_IDLE) begin
                h_done  <= 1'b1;
                h_ack   <= 1'b1;
                h_rdata <= h_rd_c;                 // pre-side-effect (S5)
                if (h_we) begin
                    if (hw_shm) begin
                        shm_we = 1'b1; shm_wa = h_addr; shm_wd = h_wdata;
                        fg_en = 1'b1; fg_set = 1'b1;
                        fg_idx = h_addr[7:3]; fg_bit = h_addr[2:0];
                    end
                    else if (h_addr == 8'hF5) p1_out <= h_wdata;
                    else if (h_addr == 8'hF6) p0_out <= h_wdata;
                    else if (h_addr == 8'hF7) p0_dir <= h_wdata;
                    else if (h_addr >= 8'hF8 && h_addr <= 8'hFB) begin
                        sfr[hw_mb] <= h_wdata;
                        if (h_addr == 8'hF8) begin
                            w_req = w_req | 8'h10;               // (Q11)
                            sfr[5'h19] <= sfr[5'h19] & 8'h7F;    // (Q12)
                        end
                    end
                    else if (h_addr == 8'hFF)                    // (Q13)
                        sfr[5'h19] <= {sfr[5'h19][7:5], h_wdata[4:0]};
                end else begin
                    if (hw_shm) begin
                        if (!sfr[5'h02][hw_blk]) begin           // (Q15)
                            fg_en = 1'b1; fg_set = 1'b0;
                            fg_idx = h_addr[7:3]; fg_bit = h_addr[2:0];
                        end
                    end
                    else if (h_addr >= 8'hF8 && h_addr <= 8'hFB) begin
                        sfr[hw_mbo] <= 8'h00;                    // destructive (Q10)
                        if (h_addr == 8'hF8) w_req = w_req | 8'h10;
                    end
                end
            end

            unique case (state)

            // ---- reset: PC from the vector at [0xFFFE]/[0xFFFF] (S3) ----
            S_RST0: begin `ISSUE(16'hFFFE, S_RST1); end
            S_RST1: if (!fprog || pm_ack) begin
                if (mstep == 3'd0) begin
                    ptr_lo <= b; mstep <= 3'd1;
                    `ISSUE(16'hFFFF, S_RST1);
                end else begin
                    pc_en = 1'b1; pc_val = {b, ptr_lo};
                    mstep  <= 3'd0;
                    pm_req <= 1'b0;
                    state  <= S_IDLE;
                end
            end

            // ---- the step edge: the interrupt poll folded in (S4 step 1) ----
            S_IDLE: if (step) begin
                exec_flag <= 1'b0;
                mstep     <= 3'd0;
                if (irq_any) begin
                    irq_src <= irq_pick;
                    ia_wr = 1'b1;   // res = PC high
                    s_sel = 2'd1;
                    state <= S_INT1;
                end else if (stopped) begin
                    fin = 1'b1;                     // nothing executes (S4)
                end else begin
                    exec_flag <= 1'b1;
                    pc_en = 1'b1; pc_inc = 1'b1;
                    `ISSUE(reg_pc, S_F0);
                end
            end

            // ---- interrupt entry (S7.2) ----
            S_INT1: begin
                ia_wr = 1'b1;       // res = PC low
                s_sel = 2'd1;
                state <= S_INT2;
            end
            S_INT2: begin
                ia_wr = 1'b1; ia_raw = 1'b1;   // push PS as it is
                s_sel = 2'd1;
                ps_sel = 2'd1;                      // res = PS with I set
                stopped     <= 1'b0;
                // clear only this source's request bit (S7.2 step 6)
                if (irq_src == 4'd6) sfr[5'h1A] <= sfr[5'h1A] & 8'h7F;  // (Q17)
                else                 w_req = w_req & ~irq_b;
                `ISSUE({4'hF, irq_v}, S_INT3);
            end
            S_INT3: if (!fprog || pm_ack) begin
                ptr_lo <= b;
                `ISSUE({4'hF, irq_v} | 16'd1, S_INT4);   // the vectors are even
            end
            S_INT4: if (!fprog || pm_ack) begin
                // the same slot executes the handler's first instruction (S4)
                exec_flag <= 1'b1;
                pc_en = 1'b1; pc_inc = 1'b1;
                pc_val = {b, ptr_lo};
                `ISSUE({b, ptr_lo}, S_F0);
            end

            // ---- instruction fetch, one cycle per byte ----
            S_F0: if (!fprog || pm_ack) begin
                bitn   <= b[7:5];         // and the ROM latches the decode
                pm_req <= 1'b0;
                state  <= S_F0B;
            end
            S_F0B: begin
                if (n_opr == 2'd0) begin
                    dprog <= 1'b0; state <= S_EXEC;
                end else begin
                    pc_en = 1'b1; pc_inc = 1'b1;
                    `ISSUE(reg_pc, S_F1);
                end
            end
            S_F1: if (!fprog || pm_ack) begin
                opr1 <= b;
                if (n_opr == 2'd2) begin
                    pc_en = 1'b1; pc_inc = 1'b1;
                    `ISSUE(reg_pc, S_F2);
                end else begin
                    e = ea_c;
                    ea <= e;
                    if (is_ptr) begin
                        `ISSUE(e, S_PTA);
                    end else if (needs_ld && e[12]) begin
                        dprog <= 1'b1;
                        `ISSUE(e, S_EXEC);
                    end else begin
                        pm_req <= 1'b0; dprog <= 1'b0; state <= S_EXEC;
                    end
                end
            end
            S_F2: if (!fprog || pm_ack) begin
                opr2 <= b;
                e = ea_c;
                ea <= e;
                if (is_ptr) begin
                    `ISSUE((md == M_IND) ? {b, opr1} : e, S_PTA);
                end else if (needs_ld && e[12]) begin
                    dprog <= 1'b1;
                    `ISSUE(e, S_EXEC);
                end else begin
                    pm_req <= 1'b0; dprog <= 1'b0; state <= S_EXEC;
                end
            end

            // ---- pointer fetch: published behaviour, unreachable (Q09) ----
            S_PTA: if (!fprog || pm_ack) begin
                ptr_lo <= b;
                `ISSUE((md == M_IND) ? (f_addr + 16'd1)
                                     : {8'h00, f_addr[7:0] + 8'd1}, S_PTB);
            end
            S_PTB: if (!fprog || pm_ack) begin
                e = ea_c;
                ea <= e;
                if (needs_ld && e[12]) begin
                    dprog <= 1'b1;
                    `ISSUE(e, S_EXEC);
                end else begin
                    pm_req <= 1'b0; dprog <= 1'b0; state <= S_EXEC;
                end
            end

            // ---- execute: the operand access happens here too ----
            S_EXEC: if (!dprog || pm_ack) begin
                pm_req <= 1'b0;
                if (needs_ld && !dprog) ia_rd = 1'b1;   // an internal operand
                fin = 1'b1;                          // most finish here
                unique case (cl)
                C_LDA: begin a_en = 1'b1; ps_sel = 2'd2; end
                C_LDX: begin x_en = 1'b1; ps_sel = 2'd2; end
                C_LDY: begin y_en = 1'b1; ps_sel = 2'd2; end
                C_ORA, C_AND, C_INCA, C_DECA, C_TXA:
                       begin a_en = 1'b1; ps_sel = 2'd2; end
                C_INX, C_TAX: begin x_en = 1'b1; ps_sel = 2'd2; end
                C_INY:        begin y_en = 1'b1; ps_sel = 2'd2; end
                C_CMP, C_CPX, C_CPY: ps_sel = 2'd3;
                C_TXS: s_sel = 2'd3;                     // writes no flag (Q29)
                C_FLAG: ps_sel = 2'd1;                   // res = PS, bit set
                C_STP: stopped <= 1'b1;                  // (S5.11, Q22)
                // ---- stores: no flag is written (Q29) ----
                C_STA, C_STX, C_STY, C_LDM: ia_wr = 1'b1;
                // ---- read-modify-write: both halves fire (Q16, Q30) ----
                C_INC, C_DEC: begin ps_sel = 2'd2; ia_wr = 1'b1; end
                C_SEB, C_CLB: begin
                    if (md == M_ACC) a_en  = 1'b1;
                    else             ia_wr = 1'b1;
                end
                // ---- bit test and branch: writes no flag (Q29) ----
                C_BBS, C_BBC:
                    if (res[bitn] == ((cl == C_BBS) ? 1'b1 : 1'b0)) begin
                        pc_en = 1'b1; pc_val = pc_br;
                    end
                C_BR:  if (br_taken) begin pc_en = 1'b1; pc_val = pc_br; end
                C_JMP: begin
                    pc_en = 1'b1;
                    pc_val = (md == M_ABS) ? {opr2, opr1} : ea;
                end
                // ---- the multi-cycle ones: stack traffic, one push or pop
                // ---- per cycle, all of it internal
                C_PHA: begin ia_wr = 1'b1; s_sel = 2'd1; end
                C_PLA: begin
                    ia_rd = 1'b1;
                    a_en = 1'b1; ps_sel = 2'd2;
                    s_sel = 2'd2;
                end
                C_JSR: begin
                    // quirks.md Q23 [P]: this part departs from the published
                    // family convention -- the address pushed is the following
                    // instruction, and RTS adds nothing
                    ia_wr = 1'b1;    // res = PC high
                    s_sel = 2'd1;
                    fin = 1'b0; mstep <= 3'd0; state <= S_MULTI;
                end
                C_RTS, C_RTI: begin
                    ia_rd = 1'b1;
                    ptr_lo <= res;
                    if (cl == C_RTI) ps_sel = 2'd1;
                    s_sel = 2'd2;
                    fin = 1'b0; mstep <= 3'd0; state <= S_MULTI;
                end
                default: ;                               // NOP and unresolved
                endcase
            end

            // ---- the tail of JSR / RTS / RTI ----
            S_MULTI: begin
                unique case (cl)
                C_JSR: begin
                    ia_wr = 1'b1;        // res = PC low
                    s_sel  = 2'd1;
                    pc_en = 1'b1; pc_val = (md == M_ABS) ? {opr2, opr1} : ea;
                    fin = 1'b1;
                end
                C_RTS: begin
                    ia_rd = 1'b1;
                    pc_en = 1'b1; pc_val = {res, ptr_lo};
                    s_sel  = 2'd2;            // no increment (Q23 [P])
                    fin = 1'b1;
                end
                default: begin                           // C_RTI, two more pops
                    ia_rd = 1'b1;
                    s_sel = 2'd2;
                    if (mstep == 3'd0) begin
                        ptr_lo <= res;
                        mstep  <= 3'd1;
                    end else begin
                        pc_en = 1'b1; pc_val = {res, ptr_lo};
                        fin = 1'b1;
                    end
                end
                endcase
            end

            // Two of the tail's three prescaler steps; the third rides the
            // retire cycle, which had nothing else to do.
            S_TICK: if (tick_n == 2'd1) state <= S_RET;
                    else                tick_n <= tick_n + 2'd1;

            S_RET: begin
                clk_count <= clk_count + 64'd48;         // (S4.2)
                // the serial line delivers at most one byte per 12000
                // internal clocks (S6.2), armed from channel 1's control
                // register whatever channel it lands on (Q18)
                n_rx = (rx_wait >= 16'd48) ? (rx_wait - 16'd48) : 16'd0;
                if (n_rx == 16'd0 && sfr[5'h06][2] && !w_rxf && rx_valid) begin
                    rx_take = 1'b1;
                    rx_hold <= rx_data;
                    w_rxf    = 1'b1;
                    w_req    = w_req | 8'h40;            // channel 2 request
                    n_rx     = 16'd12000;
                end
                rx_wait <= n_rx;
                state     <= S_IDLE;
            end

            default: state <= S_IDLE;
            endcase

            // =========================================================
            // internal access funnel — one read and one write per cycle,
            // each applied exactly once, so every side effect of S2.1 and
            // S8 lives in one place whichever state asked for it
            // =========================================================
            // the address is the one the read port already named
            ia_wdb = ia_raw ? reg_ps : res;
            sh_off = 8'(rd_a[11:0] - 12'h200);
            if (ia_rd && !rd_a[12]) begin
                // the part's read clears the flag on a block the direction
                // register gives to the part (Q15, Q16)
                if (ia_shm && sfr[5'h02][sh_off[7:5]]) begin
                    fg_en = 1'b1; fg_set = 1'b0;
                    fg_idx = sh_off[7:3]; fg_bit = sh_off[2:0];
                end
                // reading the serial data register consumes the byte (Q30)
                if (ia_sfr && rd_a[4:0] == 5'h08) w_rxf = 1'b0;
            end
            if (ia_wr && !rd_a[12]) begin
                if (ia_ram) ram[rd_a[6:0]] <= ia_wdb;
                else if (ia_shm) begin
                    shm_we = 1'b1; shm_wa = sh_off; shm_wd = ia_wdb;
                    // a write from either side sets the flag (Q15)
                    fg_en = 1'b1; fg_set = 1'b1;
                    fg_idx = sh_off[7:3]; fg_bit = sh_off[2:0];
                    sw_valid = 1'b1;                     // the part's write (S9)
                    sw_addr  <= sh_off;
                    sw_data  <= ia_wdb;
                end
                // the flag array is read-only from the part (Q14); an
                // undecoded write is discarded (Q26)
                else if (ia_sfr) begin
                    unique case (rd_a[4:0])
                        5'h00: p1_out <= ia_wdb;
                        5'h01: p1_dir <= ia_wdb;
                        // bit 7 is clear-only (Q17)
                        5'h1A: sfr[5'h1A] <= {sfr[5'h1A][7] & ia_wdb[7], ia_wdb[6:0]};
                        // a write ANDs into the request register (Q05)
                        5'h1C: w_req = w_req & ia_wdb;
                        default: sfr[rd_a[4:0]] <= ia_wdb;
                    endcase
                end
            end

            // =========================================================
            // the peripheral advance: 48 internal clocks' worth (S4), taken
            // in its own cycles after the instruction has retired its
            // writes.  One prescaler step per cycle, so the three steps a
            // slot is worth share one compare-and-decrement instead of
            // chaining three, and nothing needs forwarding: the ordering
            // S4 requires -- instruction first, then the advance -- is now
            // the ordering of the cycles themselves (Q03, Q05, Q22).
            // =========================================================
            if (fin) begin
                tick_n <= 2'd0;
                state  <= S_TICK;
            end

            // One prescaler step, taken in each of the three cycles the
            // peripheral tail spends.  The prescaler runs at one sixteenth
            // of the internal clock, so a 48-clock slot is exactly three
            // prescaler clocks, and one compare-and-decrement serves all
            // three instead of three chained together.
            if (state == S_TICK || state == S_RET) begin
                if (!(sfr[5'h1F][5] || stopped)) begin    // (S8.3, Q22, Q03)
                    if (tmr_pre == 8'h00) begin
                        tmr_pre <= sfr[5'h1D];           // reload (Q04)
                        if (tmr_cnt == 8'h00) begin
                            tmr_cnt <= sfr[5'h1E];
                            w_req = w_req | 8'h08;       // timer request
                        end else tmr_cnt <= tmr_cnt - 8'd1;
                    end else tmr_pre <= tmr_pre - 8'd1;
                end
            end

            // ---- the write funnels ------------------------------------
            if (shm_we) shm[shm_wa] <= shm_wd;
            if (fg_en) begin
                fg_m = 8'h01 << fg_bit;
                flg[fg_idx] <= fg_set ? (flg[fg_idx] |  fg_m)
                                      : (flg[fg_idx] & ~fg_m);
            end
            if (a_en) reg_a <= res;
            if (x_en) reg_x <= res;
            if (y_en) reg_y <= res;
            unique case (s_sel)
                2'd1:    reg_s <= reg_s - 8'd1;
                2'd2:    reg_s <= reg_s + 8'd1;
                2'd3:    reg_s <= res;
                default: ;
            endcase
            if (pc_en) begin
                reg_pc <= pc_inc ? (pc_val + 16'd1) : pc_val;
            end
            unique case (ps_sel)
                2'd1:    reg_ps <= res;
                2'd2:    reg_ps <= set_nz(reg_ps, res);
                2'd3:    reg_ps <= set_cmp(reg_ps, ax, val_w);
                default: ;
            endcase

            sfr[5'h1C] <= w_req;
            rx_full    <= w_rxf;
        end
    end

    // =================================================================
    // state read-back (S10) — combinational, side-effect free
    // =================================================================
`ifdef SYNTHESIS
    assign dbg_rdata = 8'h00;
`else
    always_comb begin
        unique case (dbg_sel)
            3'd0: dbg_rdata = (dbg_idx < 8'd128) ? ram[dbg_idx[6:0]] : 8'h00;
            3'd1: dbg_rdata = (dbg_idx < 8'd192) ? shm[dbg_idx]      : 8'h00;
            3'd2: dbg_rdata = (dbg_idx < 8'd24)  ? flg[dbg_idx[4:0]] : 8'h00;
            3'd3: dbg_rdata = (dbg_idx < 8'd32)  ? sfr[dbg_idx[4:0]] : 8'h00;
            3'd4: unique case (dbg_idx)
                      8'd0: dbg_rdata = reg_a;
                      8'd1: dbg_rdata = reg_x;
                      8'd2: dbg_rdata = reg_y;
                      8'd3: dbg_rdata = reg_s;
                      8'd4: dbg_rdata = reg_ps;
                      8'd5: dbg_rdata = reg_pc[7:0];
                      8'd6: dbg_rdata = reg_pc[15:8];
                      8'd7: dbg_rdata = {7'b0, stopped};
                      default: dbg_rdata = 8'h00;
                  endcase
            3'd5: unique case (dbg_idx)
                      8'd0: dbg_rdata = tmr_pre;
                      8'd1: dbg_rdata = tmr_cnt;
                      8'd2: dbg_rdata = p0_dir;
                      8'd3: dbg_rdata = p1_dir;
                      8'd4: dbg_rdata = p0_out;
                      8'd5: dbg_rdata = p1_out;
                      8'd6: dbg_rdata = rx_hold;
                      8'd7: dbg_rdata = {7'b0, rx_full};
                      default: dbg_rdata = 8'h00;
                  endcase
            default: dbg_rdata = 8'h00;
        endcase
    end
`endif

`ifdef PERF_COUNT
    // Measurement only: clk cycles per retired service slot.  Verilator
    // builds a fresh instance per case, so these start at zero each case.
    longint perf_cyc, perf_slot, perf_dur, perf_max;
    initial begin perf_cyc = 0; perf_slot = 0; perf_dur = 0; perf_max = 0; end
    always_ff @(posedge clk) begin
        perf_cyc <= perf_cyc + 1;
        // slot duration proper: the step edge through the retire edge
        if (state == S_IDLE && step)      perf_dur <= 1;
        else if (state != S_IDLE)         perf_dur <= perf_dur + 1;
        if (state == S_RET) begin
            perf_slot <= perf_slot + 1;
            if (perf_dur + 1 > perf_max) perf_max <= perf_dur + 1;
            if (((perf_slot + 1) % 1000) == 0)
                $display("PERF slots=%0d cycles=%0d avg_x100=%0d dur_max=%0d",
                         perf_slot + 1, perf_cyc + 1,
                         ((perf_cyc + 1) * 100) / (perf_slot + 1),
                         (perf_dur + 1 > perf_max) ? perf_dur + 1 : perf_max);
        end
    end
`endif

endmodule

`undef ISSUE
`default_nettype wire

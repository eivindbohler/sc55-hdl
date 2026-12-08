// SPDX-License-Identifier: GPL-2.0-or-later
//
// Copyright (C) 2026 Eivind Bøhler

// ===========================================================================
// h8532_cpu_stub.sv -- a placeholder design with the right ports
//
// It compiles against the port list of ../port-contract.md, honours every
// handshake, and executes NOTHING. Its purpose is to let the harness plumbing
// be validated before any real implementation exists: every case FAILS the
// comparisons, which exercises the report path, and `make selftest` PASSES the
// two cases a conforming design satisfies before executing anything -- the
// power-on state on each generation.
//
// Replace it with the implementation under test via `make DUT=<file.sv>`.
// ===========================================================================

module h8532_cpu (
    // ---- clock and reset ---------------------------------------------------
    input  wire         clk,
    input  wire         rst_n,

    // ---- generation strap --------------------------------------------------
    input  wire         mk2,

    // ---- external bus: everything outside the CPU+devices boundary ---------
    output logic        xb_req,
    output logic        xb_we,
    output logic [23:0] xb_addr,
    output logic [7:0]  xb_wdata,
    input  wire  [7:0]  xb_rdata,
    input  wire         xb_ack,

    // ---- quantum pacing ----------------------------------------------------
    input  wire         step,
    output logic        busy,
    output logic        retire,
    output logic        did_exec,

    // ---- serial receive line -----------------------------------------------
    input  wire         rx_valid,
    input  wire  [7:0]  rx_data,
    output logic        rx_take,
    output logic        rx_enabled,

    // ---- the sound-generation block's interrupt line ------------------------
    input  wire         irq0_wr,
    input  wire         irq0_st,

    // ---- the eight interrupt input lines ------------------------------------
    input  wire         ga_wr,
    input  wire  [2:0]  ga_line,
    input  wire         ga_st,

    // ---- the front panel ------------------------------------------------------
    input  wire  [31:0] btn,

    // ---- state preload and read-back (verification only) ----------------------
    input  wire         pre_we,
    input  wire  [15:0] pre_idx,
    input  wire  [7:0]  pre_data,
    input  wire  [15:0] dbg_idx,
    output logic [7:0]  dbg_rdata
);

    // The state image this design under test holds: the 1264 bytes from
    // 0x8000 to 0x84EF of the layout in ../vectors/README.md 5.1. The stub
    // stores what is preloaded and returns it, which is enough to satisfy the
    // power-on selftest and nothing else.
    localparam logic [15:0] IMG_BASE = 16'h8000;
    localparam logic [15:0] IMG_LEN  = 16'd1264;

    logic [7:0]  img [IMG_LEN];
    logic [10:0] pre_off, dbg_off;
    assign pre_off = 11'(pre_idx - IMG_BASE);
    assign dbg_off = 11'(dbg_idx - IMG_BASE);

    integer i;
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            for (i = 0; i < IMG_LEN; i = i + 1) img[i] <= 8'h00;
            // The device reset values of devices.md 2.1 and 11, so that a
            // conforming power-on read-back is what this stub returns.
            img[11'h400] <= 8'h03;  // P1DDR
            img[11'h401] <= 8'hE0;  // P2DDR
            img[11'h403] <= 8'hE0;  // P2DR
            img[11'h409] <= 8'hF0;  // P6DDR
            img[11'h40B] <= 8'hF0;  // P6DR
            img[11'h458] <= 8'h04;  // SMR
            img[11'h459] <= 8'hFF;  // BRR
            img[11'h45A] <= 8'h0C;  // SCR
            img[11'h45B] <= 8'hFF;  // TDR
            img[11'h45C] <= 8'h87;  // SSR
            img[11'h478] <= 8'hF3;  // WCR
            img[11'h479] <= 8'h80;  // RAMCR
            img[11'h47C] <= 8'h87;  // P1CR
            img[11'h492] <= 8'h07;  // SR high byte: interrupt mask 7
            // the three free-running timers: OCRA and OCRB at 0xFFFF
            img[11'h4A8] <= 8'hFF; img[11'h4A9] <= 8'hFF;
            img[11'h4AA] <= 8'hFF; img[11'h4AB] <= 8'hFF;
            img[11'h4B8] <= 8'hFF; img[11'h4B9] <= 8'hFF;
            img[11'h4BA] <= 8'hFF; img[11'h4BB] <= 8'hFF;
            img[11'h4C8] <= 8'hFF; img[11'h4C9] <= 8'hFF;
            img[11'h4CA] <= 8'hFF; img[11'h4CB] <= 8'hFF;
            // the interval timer: TCSR bit 4, TCORA and TCORB at 0xFF
            img[11'h4D5] <= 8'h10;
            img[11'h4D6] <= 8'hFF;
            img[11'h4D7] <= 8'hFF;
            // the first generation arms every interrupt input line at reset
            img[11'h4E9] <= mk2 ? 8'h00 : 8'hFF;
        end else if (pre_we) begin
            if (pre_idx >= IMG_BASE && pre_idx < IMG_BASE + IMG_LEN)
                img[pre_off] <= pre_data;
        end
    end

    always_comb begin
        dbg_rdata = 8'h00;
        if (dbg_idx >= IMG_BASE && dbg_idx < IMG_BASE + IMG_LEN)
            dbg_rdata = img[dbg_off];
    end

    // The stub never fetches, never writes and never takes a serial byte.
    assign xb_req   = 1'b0;
    assign xb_we    = 1'b0;
    assign xb_addr  = 24'h0;
    assign xb_wdata = 8'h0;
    assign rx_take  = 1'b0;
    assign rx_enabled = img[11'h45A][4];

    // Pacing: never busy, and every started quantum retires in the next cycle
    // having executed nothing.
    assign busy = 1'b0;

    logic started;
    always_ff @(posedge clk) begin
        if (!rst_n) started <= 1'b0;
        else        started <= step;
    end
    assign retire   = started;
    assign did_exec = 1'b0;

    // Inputs the stub does not use.
    wire _unused = &{1'b0, xb_rdata, xb_ack, rx_valid, rx_data, irq0_wr,
                     irq0_st, ga_wr, ga_line, ga_st, btn, 1'b0};

endmodule

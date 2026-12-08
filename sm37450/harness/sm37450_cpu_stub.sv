// SPDX-License-Identifier: GPL-2.0-or-later
//
// Copyright (C) 2026 Eivind Bøhler

// Stub design under test for the sub-MCU verification harness.
//
// It declares exactly the port list of `../port-contract.md` and honours the
// handshakes -- reset, the program-memory fetch, the step/retire pacing, the
// host window, the serial line -- so that the harness plumbing can be
// exercised end to end before any real implementation exists.  It executes
// nothing: it fetches the byte at the program counter, advances by one, and
// leaves every architectural register at zero.  Every case therefore FAILS
// its comparisons, which is the point.
//
// Replace it with the implementation under test:  make DUT=<your_file.sv>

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

    // ---- debug state port (verification only) --------------------------------
    input  wire  [2:0]  dbg_sel,
    input  wire  [7:0]  dbg_idx,
    output logic [7:0]  dbg_rdata
);

    // The stub fetches the reset vector like a conforming design: the
    // selftest's power-on case expects PC at the vector, and the stub's
    // documented job is to exercise the harness PASS path on that case.
    typedef enum logic [2:0] { S_VEC0, S_VEC1, S_IDLE, S_FETCH, S_DONE } state_e;
    state_e      st;
    logic [15:0] pc;

    assign busy       = (st != S_IDLE);
    assign rx_take    = 1'b0;
    assign rx_enabled = 1'b0;
    assign req_out    = 1'b0;
    assign p0_out     = 8'h00;
    assign p0_dir     = 8'h00;
    assign p1_out     = 8'h00;
    assign p1_dir     = 8'h00;
    assign sw_valid   = 1'b0;
    assign sw_addr    = 8'h00;
    assign sw_data    = 8'h00;
    always_comb begin
        dbg_rdata = 8'h00;
        if (dbg_sel == 3'd4 && dbg_idx == 8'd5) dbg_rdata = pc[7:0];
        if (dbg_sel == 3'd4 && dbg_idx == 8'd6) dbg_rdata = pc[15:8];
    end

    // the host window acknowledges and returns zero
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            h_ack   <= 1'b0;
            h_rdata <= 8'h00;
        end else begin
            h_ack   <= h_req && !h_ack && (st == S_IDLE);  // window waits out the vector fetch
            h_rdata <= 8'h00;
        end
    end

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            st        <= S_VEC0;
            pc        <= 16'h0000;
            pm_req    <= 1'b0;
            pm_addr   <= 12'h000;
            retire    <= 1'b0;
            did_exec  <= 1'b0;
            clk_count <= 64'd0;
        end else begin
            retire <= 1'b0;
            case (st)
                S_VEC0: begin
                    pm_req  <= 1'b1;
                    pm_addr <= 12'hFFE;
                    if (pm_req && pm_ack) begin
                        pc[7:0] <= pm_data;
                        pm_addr <= 12'hFFF;
                        st      <= S_VEC1;
                    end
                end
                S_VEC1:
                    if (pm_ack) begin
                        pc[15:8] <= pm_data;
                        pm_req   <= 1'b0;
                        st       <= S_IDLE;
                    end
                S_IDLE:
                    if (step) begin
                        pm_req  <= 1'b1;
                        pm_addr <= pc[11:0];
                        st      <= S_FETCH;
                    end
                S_FETCH:
                    if (pm_ack) begin
                        pm_req    <= 1'b0;
                        pc        <= pc + 16'd1;
                        st        <= S_DONE;
                    end
                S_DONE: begin
                    retire    <= 1'b1;
                    did_exec  <= 1'b1;
                    clk_count <= clk_count + 64'd48;
                    st        <= S_IDLE;
                end
                default: st <= S_IDLE;
            endcase
        end
    end

endmodule

`default_nettype wire

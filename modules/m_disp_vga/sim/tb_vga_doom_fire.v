// ============================================================================
//  modules/m_disp_vga/sim/tb_vga_doom_fire.v
//  Unit testbench for 128x32 Doom fire cellular automaton
// ============================================================================
`timescale 1ns/1ps
`default_nettype none

module tb_vga_doom_fire;

    reg         pix_clk = 1'b0;
    reg         pix_rst = 1'b1;
    reg  [10:0] x = 11'd0;
    reg  [9:0]  y = 10'd0;
    reg         frame_start = 1'b0;
    reg  [9:0]  g_bot = 10'd622;
    reg         fire_active = 1'b0;

    wire        fire_en_s3;
    wire [11:0] fire_rgb_s3;

    vga_render_doom_fire dut (
        .pix_clk     (pix_clk),
        .pix_rst     (pix_rst),
        .x           (x),
        .y           (y),
        .frame_start (frame_start),
        .g_bot       (g_bot),
        .fire_active (fire_active),
        .fire_en_s3  (fire_en_s3),
        .fire_rgb_s3 (fire_rgb_s3)
    );

    always #6.734 pix_clk = ~pix_clk;

    integer err_cnt = 0;
    integer hit_cnt = 0;
    integer out_cnt = 0;
    integer i, j;

    task check_cond;
        input        cond;
        input [255:0] msg;
        begin
            if (cond) $display("  [ ok ] %0s", msg);
            else begin
                $display("  [FAIL] %0s", msg);
                err_cnt = err_cnt + 1;
            end
        end
    endtask

    task run_blanking;
        input integer cycles;
        integer k;
        begin
            @(negedge pix_clk);
            y = 10'd720; x = 11'd0; frame_start = 1'b1;
            @(posedge pix_clk);
            @(negedge pix_clk);
            frame_start = 1'b0;
            for (k = 0; k < cycles; k = k + 1)
                @(posedge pix_clk);
        end
    endtask

    initial begin
        $display("=====================================================");
        $display(" tb_vga_doom_fire : 128x32 cellular automaton check");
        $display("=====================================================");

        repeat (10) @(posedge pix_clk);
        pix_rst = 1'b0;
        // Let initial ST_CLEAR complete (4096 cycles)
        repeat (4120) @(posedge pix_clk);

        // 1) Inactive check
        hit_cnt = 0;
        for (i = 540; i < 622; i = i + 4) begin
            for (j = 100; j < 1180; j = j + 16) begin
                @(negedge pix_clk); y = i[9:0]; x = j[10:0];
                @(posedge pix_clk);
                if (fire_en_s3) hit_cnt = hit_cnt + 1;
            end
        end
        check_cond(hit_cnt == 0, "inactive fire emits 0 pixels");

        // 2) Ignite fire (1 warm-seed + propagation pass in blanking = ~12500 cycles)
        fire_active = 1'b1;
        run_blanking(13000);
        // Second propagation pass
        run_blanking(9000);

        hit_cnt = 0;
        out_cnt = 0;
        for (i = 580; i < 622; i = i + 2) begin
            for (j = 80; j < 1200; j = j + 8) begin
                @(negedge pix_clk); y = i[9:0]; x = j[10:0];
                @(posedge pix_clk);
                if (fire_en_s3 && (fire_rgb_s3 !== 12'h000))
                    hit_cnt = hit_cnt + 1;
            end
        end
        // Outside fire region (y = 200)
        for (j = 80; j < 1200; j = j + 8) begin
            @(negedge pix_clk); y = 10'd200; x = j[10:0];
            @(posedge pix_clk);
            if (j >= 104 && fire_en_s3) out_cnt = out_cnt + 1;
        end
        check_cond(hit_cnt > 200, "active fire renders rich flames");
        check_cond(out_cnt == 0, "no fire pixels outside band");

        // 3) Extinguish fire
        fire_active = 1'b0;
        run_blanking(4500);
        hit_cnt = 0;
        for (i = 580; i < 622; i = i + 4) begin
            for (j = 80; j < 1200; j = j + 16) begin
                @(negedge pix_clk); y = i[9:0]; x = j[10:0];
                @(posedge pix_clk);
                if (fire_en_s3) hit_cnt = hit_cnt + 1;
            end
        end
        check_cond(hit_cnt == 0, "extinguished fire clears to 0");

        $display("=====================================================");
        if (err_cnt == 0)
            $display("==== VGA_DOOM_FIRE TEST PASSED ====");
        else
            $display("==== VGA_DOOM_FIRE TEST FAILED (%0d) ====", err_cnt);
        $display("=====================================================");
        $finish;
    end

endmodule

`default_nettype wire

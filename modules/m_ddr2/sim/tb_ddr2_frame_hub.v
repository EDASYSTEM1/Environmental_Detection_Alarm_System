// ============================================================================
//  modules/m_ddr2/sim/tb_ddr2_frame_hub.v
//  ddr2_frame_hub 独立功能与时序仿真测试：
//    1. 通过 100 MHz 异步写 FIFO 写入 slot 0 / slot 1 多行已知 RGB565 渐变像素
//    2. 模拟 74.25 MHz 1280x720 扫描（同时测试标准 HUD g_bot=622 与紧凑 HUD g_bot=672）
//    3. 逐像素核对 Stage 2 输出 vga_rd_pixel_s2，校验零误差且零 underrun
// ============================================================================
`timescale 1ns / 1ps
`default_nettype none

module tb_ddr2_frame_hub;

    reg         sys_clk = 1'b0;
    reg         sys_rst = 1'b1;
    reg         pix_clk = 1'b0;
    reg         pix_rst = 1'b1;

    always #5.0   sys_clk = ~sys_clk; // 100 MHz
    always #6.734 pix_clk = ~pix_clk; // 74.25 MHz

    wire clk_200m, clk_200m_locked;
    ddr2_clk_200m u_clk_200m (
        .clk             (sys_clk),
        .rst             (sys_rst),
        .clk_200m        (clk_200m),
        .clk_200m_locked (clk_200m_locked)
    );

    reg          wr_en    = 1'b0;
    reg  [26:0]  wr_addr  = 27'd0;
    reg  [127:0] wr_data  = 128'd0;
    wire         wr_full;
    wire         ddr_calib_done;

    reg          vga_rd_en      = 1'b0;
    reg  [6:0]   vga_frame_slot = 7'd0;
    reg  [10:0]  vga_x          = 11'd0;
    reg  [9:0]   vga_y          = 10'd0;
    reg  [9:0]   vga_g_bot      = 10'd672;
    reg signed [2:0] vga_ripple_dx = 3'sd0;
    wire [15:0]  vga_rd_pixel_s2;
    wire         vga_underrun;

    wire [12:0] ddr2_addr;
    wire [2:0]  ddr2_ba;
    wire        ddr2_cas_n;
    wire [0:0]  ddr2_ck_n, ddr2_ck_p, ddr2_cke, ddr2_cs_n, ddr2_odt;
    wire        ddr2_ras_n, ddr2_we_n;
    wire [15:0] ddr2_dq;
    wire [1:0]  ddr2_dqs_n, ddr2_dqs_p, ddr2_dm;

    ddr2_frame_hub u_dut (
        .sys_clk         (sys_clk),
        .sys_rst         (sys_rst),
        .clk_200m        (clk_200m),
        .clk_200m_locked (clk_200m_locked),
        .wr_en           (wr_en),
        .wr_addr         (wr_addr),
        .wr_data         (wr_data),
        .wr_full         (wr_full),
        .ddr_calib_done  (ddr_calib_done),
        .aud_rd_req      (1'b0),
        .aud_rd_addr     (27'd0),
        .aud_rd_ack      (),
        .aud_rd_data     (),
        .pix_clk         (pix_clk),
        .pix_rst         (pix_rst),
        .vga_rd_en       (vga_rd_en),
        .vga_frame_slot  (vga_frame_slot),
        .vga_x           (vga_x),
        .vga_y           (vga_y),
        .vga_g_bot       (vga_g_bot),
        .vga_ripple_dx   (vga_ripple_dx),
        .vga_rd_pixel_s2 (vga_rd_pixel_s2),
        .vga_underrun    (vga_underrun),
        .ddr2_addr       (ddr2_addr),
        .ddr2_ba         (ddr2_ba),
        .ddr2_cas_n      (ddr2_cas_n),
        .ddr2_ck_n       (ddr2_ck_n),
        .ddr2_ck_p       (ddr2_ck_p),
        .ddr2_cke        (ddr2_cke),
        .ddr2_ras_n      (ddr2_ras_n),
        .ddr2_we_n       (ddr2_we_n),
        .ddr2_dq         (ddr2_dq),
        .ddr2_dqs_n      (ddr2_dqs_n),
        .ddr2_dqs_p      (ddr2_dqs_p),
        .ddr2_cs_n       (ddr2_cs_n),
        .ddr2_dm         (ddr2_dm),
        .ddr2_odt        (ddr2_odt)
    );

    function [15:0] make_pix;
        input [6:0]  slot;
        input [9:0]  sy;
        input [10:0] sx;
        begin
            make_pix = {slot[1:0], sy[6:4], sx[5:0], sy[3:0], slot[0]};
        end
    endfunction

    task write_line;
        input [6:0] slot;
        input [9:0] sy;
        integer b, k;
        reg [26:0] base;
        reg [127:0] word;
        begin
            base = (slot * 27'h0A0000) + (sy * 27'd1128);
            for (b = 0; b < 141; b = b + 1) begin
                for (k = 0; k < 8; k = k + 1) begin
                    word[16*k +: 16] = make_pix(slot, sy, b * 8 + k);
                end
                @(negedge sys_clk);
                while (wr_full) @(negedge sys_clk);
                wr_en   <= 1'b1;
                wr_addr <= base + b * 8;
                wr_data <= word;
                @(posedge sys_clk);
            end
            @(negedge sys_clk);
            wr_en <= 1'b0;
        end
    endtask

    integer err_cnt = 0;
    integer checked_cnt = 0;

    task scan_and_check_lines;
        input [6:0]       slot;
        input [9:0]       g_bot;
        input [9:0]       y_start;
        input [9:0]       y_end;
        input signed [2:0] rip_dx;
        integer cy, cx, sx_rip;
        reg [10:0] x_s1, x_s2;
        reg [9:0]  y_s1, y_s2;
        reg [9:0]  exp_sy;
        reg [15:0] exp_pix;
        begin
            vga_frame_slot <= slot;
            vga_g_bot      <= g_bot;
            vga_ripple_dx  <= rip_dx;
            vga_rd_en      <= 1'b1;
            x_s1 = 11'd0; x_s2 = 11'd0;
            y_s1 = 10'd0; y_s2 = 10'd0;

            // 先扫描预取起始行 y_start-1，再扫描 y_start..y_end
            for (cy = y_start - 1; cy <= y_end; cy = cy + 1) begin
                for (cx = 0; cx < 1650; cx = cx + 1) begin
                    @(negedge pix_clk);
                    vga_x <= cx[10:0];
                    vga_y <= cy[9:0];
                    @(posedge pix_clk);
                    #1;
                    // 检查 2 拍前的坐标 (x_s1, y_s1)：
                    // Posedge T 锁存 rd_addr_s1(x=T)，Posedge T+1 读出 lane_q_s2(x=T)，
                    // 因此在 Posedge T+1 后 #1 时刻 vga_rd_pixel_s2 对应 x_s1 (即 Stage 2 对齐)
                    if ((y_s1 >= y_start) && (y_s1 <= y_end) &&
                        (x_s1 >= 11'd76) && (x_s1 < 11'd1204)) begin
                        exp_sy  = (g_bot == 10'd672) ? (y_s1 - 10'd104) : (y_s1 - 10'd54);
                        sx_rip  = $signed({1'b0, x_s1}) - 12'sd76 + $signed(rip_dx);
                        if (sx_rip < 0) sx_rip = 0;
                        else if (sx_rip > 1127) sx_rip = 1127;
                        exp_pix = make_pix(slot, exp_sy, sx_rip[10:0]);
                        checked_cnt = checked_cnt + 1;
                        if (vga_rd_pixel_s2 !== exp_pix) begin
                            if (err_cnt < 10) begin
                                $display("ERROR: slot=%0d g_bot=%0d rip=%0d (x=%0d,y=%0d,sy=%0d) got=0x%04h exp=0x%04h",
                                         slot, g_bot, rip_dx, x_s1, y_s1, exp_sy, vga_rd_pixel_s2, exp_pix);
                            end
                            err_cnt = err_cnt + 1;
                        end
                    end
                    x_s2 = x_s1;
                    y_s2 = y_s1;
                    x_s1 = cx[10:0];
                    y_s1 = cy[9:0];
                end
            end
            vga_rd_en     <= 1'b0;
            vga_ripple_dx <= 3'sd0;
        end
    endtask

    integer sy;
    initial begin
        #100;
        sys_rst = 1'b0;
        pix_rst = 1'b0;

        wait (ddr_calib_done === 1'b1);
        $display("INFO: ddr_calib_done asserted at t=%0t", $time);

        // 写 slot 0: src_y = 0..5 (用于紧凑 HUD g_bot=672 的 y=104..109)
        for (sy = 0; sy < 6; sy = sy + 1) begin
            write_line(7'd0, sy[9:0]);
        end
        // 写 slot 1: src_y = 50..55 (用于标准 HUD g_bot=622 的 y=104..109)
        for (sy = 50; sy < 56; sy = sy + 1) begin
            write_line(7'd1, sy[9:0]);
        end

        // 等写 FIFO 排空到 DDR2
        #5000;

        // 并发读写压力测试：一边 VGA 读 slot 0，一边后台写 slot 6
        fork
            scan_and_check_lines(7'd0, 10'd672, 10'd104, 10'd109, 3'sd0);
            begin
                #2000;
                write_line(7'd6, 10'd0);
                write_line(7'd6, 10'd1);
            end
        join

        // 切换 slot 1 + 标准 HUD (g_bot=622) 底部对齐校验
        scan_and_check_lines(7'd1, 10'd622, 10'd104, 10'd109, 3'sd0);

        // 等待后台写 FIFO 全部排空到 slot 6，再校验扫描线水波纹折射（+3 / -3 px 含边界钳位）
        #5000;
        scan_and_check_lines(7'd6, 10'd672, 10'd104, 10'd105, 3'sd3);
        scan_and_check_lines(7'd6, 10'd672, 10'd104, 10'd105, -3'sd3);

        if (vga_underrun) begin
            $display("ERROR: vga_underrun asserted!");
            err_cnt = err_cnt + 1;
        end

        $display("INFO: checked %0d pixels, err_cnt=%0d, underrun=%0d",
                 checked_cnt, err_cnt, vga_underrun);
        if (err_cnt == 0 && checked_cnt == (16 * 1128)) begin
            $display("PASS: tb_ddr2_frame_hub");
        end else begin
            $display("FAIL: tb_ddr2_frame_hub");
            $fatal(1);
        end
        $finish;
    end

endmodule

`default_nettype wire

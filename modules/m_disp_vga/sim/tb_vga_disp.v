// ============================================================================
//  modules/m_disp_vga/sim/tb_vga_disp.v
//  1280x720@60Hz 时序、CDC、界面 2 示波器 & 界面 3 看板自检仿真（支持 +DUMP_PPM）
// ============================================================================
`timescale 1ns / 1ps

module tb_vga_disp;

    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg               rst           = 1'b1;
    reg signed [15:0] temp_x10      = 16'sd253;
    reg        [15:0] humi_x10      = 16'd550;
    reg        [15:0] lux           = 16'd320;
    reg        [3:0]  alarm_level   = 4'd0;
    reg        [3:0]  alarm_src     = 4'd0;
    reg        [5:0]  alarm_detail  = 6'd0;
    reg        [7:0]  sensor_status = 8'b0000_0011;
    reg        [15:0] sw            = 16'h0400; // SW[10]=1 (BUZZ ON), SW[11]=0, SW[15]=0 (DARK)
    reg        [4:0]  btn             = 5'b00000;
    reg               ddr_scene_ready = 1'b0;
    reg        [3:0]  ddr_scene_id    = 4'd0;
    reg               ddr_loading     = 1'b0;
    reg               ddr_voice_ready = 1'b1;
    reg        [2:0]  eff_fault_detail = 3'b000;
    reg        [2:0]  test_conflict    = 3'b000;
    reg        [1:0]  audio_phase      = 2'd0;
    reg        [3:0]  buzz_pattern_id  = 4'd0;

    wire signed [15:0] t_min_x10, t_max_x10;
    wire        [15:0] h_min_x10, h_max_x10, l_min, l_max;
    wire               cfg_buzz_en, cfg_global_mute, cfg_lang_zh, cfg_test_mode, home_box_id_out;
    wire        [1:0]  cfg_audio_mode;
    wire [3:0]         vga_r, vga_g, vga_b;
    wire               vga_hs, vga_vs;

    wire               clk_200m, clk_200m_locked, ddr_calib_done, ddr_wr_full, ddr_underrun;
    wire               vga_pix_clk, vga_pix_rst, vga_ddr_rd_en;
    wire [6:0]         vga_ddr_slot;
    wire [10:0]        vga_x;
    wire [9:0]         vga_y, vga_g_bot;
    wire signed [2:0]  vga_ddr_ripple_dx;
    wire [15:0]        vga_ddr_pix_s2;

    wire [12:0] ddr2_addr;
    wire [2:0]  ddr2_ba;
    wire        ddr2_cas_n, ddr2_ras_n, ddr2_we_n;
    wire [0:0]  ddr2_ck_n, ddr2_ck_p, ddr2_cke, ddr2_cs_n, ddr2_odt;
    wire [15:0] ddr2_dq;
    wire [1:0]  ddr2_dqs_n, ddr2_dqs_p, ddr2_dm;

    ddr2_clk_200m u_ddr2_clk (
        .clk             (clk),
        .rst             (rst),
        .clk_200m        (clk_200m),
        .clk_200m_locked (clk_200m_locked)
    );

    ddr2_frame_hub u_ddr2_hub (
        .sys_clk         (clk),
        .sys_rst         (rst),
        .clk_200m        (clk_200m),
        .clk_200m_locked (clk_200m_locked),
        .wr_en           (1'b0),
        .wr_addr         (27'd0),
        .wr_data         (128'd0),
        .wr_full         (ddr_wr_full),
        .ddr_calib_done  (ddr_calib_done),
        .aud_rd_req      (1'b0),
        .aud_rd_addr     (27'd0),
        .aud_rd_ack      (),
        .aud_rd_data     (),
        .pix_clk         (vga_pix_clk),
        .pix_rst         (vga_pix_rst),
        .vga_rd_en       (vga_ddr_rd_en),
        .vga_frame_slot  (vga_ddr_slot),
        .vga_x           (vga_x),
        .vga_y           (vga_y),
        .vga_g_bot       (vga_g_bot),
        .vga_ripple_dx   (vga_ddr_ripple_dx),
        .vga_rd_pixel_s2 (vga_ddr_pix_s2),
        .vga_underrun    (ddr_underrun),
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

    wire strip_enable, strip_force_on;
    wire [7:0] strip_level;
    reg [11:0] strip_clock = 0;
    always @(posedge clk)
        strip_clock <= strip_clock + 1'b1;
    ws2812_drv #(.CLK_HZ(10_000_000), .N_LED(1)) u_strip (
        .clk(clk), .rst(rst), .tick(strip_clock == 0),
        .alarm_detail({alarm_detail[5:4], alarm_detail[3:2] & {2{!eff_fault_detail[1]}},
                       alarm_detail[1:0] & {2{!eff_fault_detail[0]}}}),
        .lux_valid(sensor_status[1] && !eff_fault_detail[2]),
        .enable_light(strip_enable), .force_on(strip_force_on),
        .applied_level(strip_level), .dout()
    );

    vga_disp #(
        .HIST_SAMPLE_FRAMES (1)
    ) dut (
        .clk             (clk),
        .rst             (rst),
        .temp_x10        (temp_x10),
        .humi_x10        (humi_x10),
        .lux             (lux),
        .alarm_level     (alarm_level),
        .alarm_src       (alarm_src),
        .alarm_detail    (alarm_detail),
        .sensor_status   (sensor_status),
        .strip_level     (strip_level),
        .strip_enable    (strip_enable),
        .strip_force_on  (strip_force_on),
        .sw              (sw),
        .btn             (btn),
        .ddr_scene_ready  (ddr_scene_ready),
        .ddr_scene_id     (ddr_scene_id),
        .ddr_loading      (ddr_loading),
        .ddr_voice_ready  (ddr_voice_ready),
        .eff_fault_detail (eff_fault_detail),
        .test_conflict    (test_conflict),
        .audio_phase      (audio_phase),
        .buzz_pattern_id  (buzz_pattern_id),
        .vga_pix_clk      (vga_pix_clk),
        .vga_pix_rst      (vga_pix_rst),
        .vga_ddr_rd_en    (vga_ddr_rd_en),
        .vga_ddr_slot     (vga_ddr_slot),
        .vga_x            (vga_x),
        .vga_y            (vga_y),
        .vga_g_bot        (vga_g_bot),
        .vga_ddr_ripple_dx (vga_ddr_ripple_dx),
        .vga_ddr_pix_s2   (vga_ddr_pix_s2),
        .t_min_x10        (t_min_x10),
        .t_max_x10        (t_max_x10),
        .h_min_x10        (h_min_x10),
        .h_max_x10        (h_max_x10),
        .l_min            (l_min),
        .l_max            (l_max),
        .cfg_buzz_en      (cfg_buzz_en),
        .cfg_global_mute  (cfg_global_mute),
        .cfg_lang_zh      (cfg_lang_zh),
        .cfg_test_mode    (cfg_test_mode),
        .cfg_audio_mode   (cfg_audio_mode),
        .home_box_id_out  (home_box_id_out),
        .vga_r           (vga_r),
        .vga_g           (vga_g),
        .vga_b           (vga_b),
        .vga_hs          (vga_hs),
        .vga_vs          (vga_vs)
    );

    reg de_out  = 1'b0;
    reg top_out = 1'b0;
    always @(posedge dut.pix_clk) begin
        if (dut.pix_rst) begin
            de_out  <= 1'b0;
            top_out <= 1'b0;
        end else begin
            de_out  <= dut.de_pipe[2];
            top_out <= dut.top_pipe[2];
        end
    end

    integer errors = 0;

    task check;
        input [255:0] name;
        input         cond;
        begin
            if (!cond) begin
                $display("  [FAIL] %0s", name);
                errors = errors + 1;
            end else begin
                $display("  [ ok ] %0s", name);
            end
        end
    endtask

    task press_btn;
        input integer bit_idx;
        begin
            @(negedge clk); btn[bit_idx] = 1'b1;
            repeat (3) @(negedge clk);
            btn[bit_idx] = 1'b0;
            repeat (3) @(negedge clk);
        end
    endtask

    integer hs_high_cnt, line_pix_cnt, vs_high_lines, frame_lines;
    integer blank_nonzero, topbar_nonzero, body_nonzero;

    task measure_one_line;
        output integer total_pix;
        output integer hs_pix;
        begin
            total_pix = 0; hs_pix = 0;
            @(negedge dut.pix_clk);
            while (vga_hs)  @(negedge dut.pix_clk);
            while (!vga_hs) @(negedge dut.pix_clk);
            while (vga_hs) begin
                hs_pix    = hs_pix + 1;
                total_pix = total_pix + 1;
                @(negedge dut.pix_clk);
            end
            while (!vga_hs) begin
                total_pix = total_pix + 1;
                @(negedge dut.pix_clk);
            end
        end
    endtask

    task scan_frame_and_optionally_dump;
        input [511:0] ppm_path;
        input         do_dump;
        output integer out_lines;
        output integer out_vs_lines;
        output integer out_blank_err;
        output integer out_top_nz;
        output integer out_body_nz;
        reg     prev_hs;
        integer pix_i, fd;
        begin
            out_lines     = 0;
            out_vs_lines  = 0;
            out_blank_err = 0;
            out_top_nz    = 0;
            out_body_nz   = 0;
            fd            = 0;

            wait (dut.frame_load == 1'b1);
            @(negedge dut.pix_clk);
            while (!((dut.u_timing.y == 10'd0) && (dut.u_timing.x == 11'd0)))
                @(negedge dut.pix_clk);

            if (do_dump) begin
                fd = $fopen(ppm_path, "wb");
                $fwrite(fd, "P6\n1280 720\n255\n");
            end

            prev_hs = vga_hs;
            for (pix_i = 0; pix_i < 1650 * 750; pix_i = pix_i + 1) begin
                @(negedge dut.pix_clk);
                if (!de_out) begin
                    if ({vga_r, vga_g, vga_b} !== 12'h000)
                        out_blank_err = out_blank_err + 1;
                end else begin
                    if (do_dump)
                        $fwrite(fd, "%c%c%c", {vga_r, vga_r}, {vga_g, vga_g}, {vga_b, vga_b});
                    if (top_out) begin
                        if ({vga_r, vga_g, vga_b} !== 12'h000)
                            out_top_nz = out_top_nz + 1;
                    end else begin
                        if ({vga_r, vga_g, vga_b} !== 12'h000)
                            out_body_nz = out_body_nz + 1;
                    end
                end
                if (vga_hs && !prev_hs) begin
                    out_lines = out_lines + 1;
                    if (vga_vs) out_vs_lines = out_vs_lines + 1;
                end
                prev_hs = vga_hs;
            end

            if (do_dump && (fd != 0))
                $fclose(fd);
        end
    endtask

    task load_bmp_to_slot;
        input [511:0] bmp_name;
        input [3:0]   slot_id;
        integer fbmp, ry, rb, rk, b_val, g_val, r_val, hdr_i, rc;
        reg [127:0] word128;
        reg [26:0]  hw_addr;
        begin
            fbmp = $fopen(bmp_name, "rb");
            check(bmp_name, fbmp != 0);
            if (fbmp != 0) begin
                for (hdr_i = 0; hdr_i < 54; hdr_i = hdr_i + 1) rc = $fgetc(fbmp);
                for (ry = 567; ry >= 0; ry = ry - 1) begin
                    for (rb = 0; rb < 141; rb = rb + 1) begin
                        for (rk = 0; rk < 8; rk = rk + 1) begin
                            b_val = $fgetc(fbmp);
                            g_val = $fgetc(fbmp);
                            r_val = $fgetc(fbmp);
                            word128[16*rk +: 16] = {r_val[7:3], g_val[7:2], b_val[7:3]};
                        end
                        hw_addr = ({23'd0, slot_id} * 27'h0A0000) + (ry * 27'd1128) + (rb * 27'd8);
                        u_ddr2_hub.sim_mem[hw_addr[23:3]] = word128;
                    end
                end
                $fclose(fbmp);
            end
        end
    endtask

    integer dump_ppm;

    initial begin
        dump_ppm = $test$plusargs("DUMP_PPM") ? 1 : 0;

        $display("=====================================================");
        $display(" tb_vga_disp : 720p60 timing, CDC, DATA & CONFIG UI");
        $display("=====================================================");

        repeat (10) @(posedge clk);
        rst = 1'b0;
        wait (dut.pix_rst == 1'b0);
        repeat (10) @(posedge dut.pix_clk);

        // 1) 精确 720p 水平时序
        measure_one_line(line_pix_cnt, hs_high_cnt);
        check("H_TOTAL == 1650", line_pix_cnt == 1650);
        check("HS width == 40",  hs_high_cnt  == 40);

        if (!$test$plusargs("FX_A") && !$test$plusargs("FX_B") && !$test$plusargs("FX_P") && !$test$plusargs("S8_VIS") && !$test$plusargs("STAGE10_VIS")) begin : std_ui_blk
        // 2) 切至界面 1 (DATA ALL · DARK) 并注入波形波动
        press_btn(4); // BTNR -> Page 1 (DATA ALL)
        // 先跑 2 帧完成首帧预填与波形推进
        wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk);
        temp_x10 = 16'sd285; humi_x10 = 16'd620; lux = 16'd410;
        wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk);
        temp_x10 = 16'sd253; humi_x10 = 16'd550; lux = 16'd320;

        scan_frame_and_optionally_dump("page1_data_all_dark.ppm", dump_ppm,
            frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
        check("V_TOTAL == 750",         frame_lines   == 750);
        check("VS width == 5 lines",    vs_high_lines == 5);
        check("DATA ALL blank zero",    blank_nonzero == 0);
        check("DATA ALL body rich",     body_nonzero  > 500000);

        // 3) 界面 1 (DATA TEMP DETAIL + EDIT LOCK · LIGHT + OVERHEAT)
        press_btn(2); // BTND -> data_view = 1 (TEMP)
        press_btn(0); // BTNC -> EDIT LOCK
        sw[15]       = 1'b1; // LIGHT
        temp_x10     = 16'sd365;
        alarm_level  = 4'd2;
        alarm_src    = 4'b0001;
        alarm_detail = 6'b000001;
        scan_frame_and_optionally_dump("page1_data_temp_edit_light.ppm", dump_ppm,
            frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
        check("DATA TEMP edit_mode=1",  dut.p_edit_mode == 1'b1);
        check("DATA TEMP blank zero",   blank_nonzero == 0);
        check("DATA TEMP body rich",    body_nonzero  > 500000);

        // 4) 界面 2 (CONFIG · DARK + LED/FAN/HUMID/BUZZ 全激活)
        press_btn(0); // exit edit
        press_btn(4); // BTNR -> Page 2 (CONFIG)
        sw[15]       = 1'b0; // DARK
        temp_x10     = 16'sd365;
        humi_x10     = 16'd220;
        lux          = 16'd25;
        alarm_level  = 4'd2;
        alarm_src    = 4'b0111;
        alarm_detail = 6'b101001; // l_low + h_low + t_high -> LED/FAN/HUMID 全启动！
        scan_frame_and_optionally_dump("page2_config_dark.ppm", dump_ppm,
            frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
        check("CONFIG DARK page=2",     dut.p_page_id == 2'd2);
        check("CONFIG DARK actuators",  dut.p_led_on && dut.p_fan_on && dut.p_humid_on);
        check("CONFIG DARK blank zero", blank_nonzero == 0);

        // 5) 界面 2 (CONFIG · LIGHT + 正常待机)
        sw[15]       = 1'b1; // LIGHT
        temp_x10     = 16'sd253;
        humi_x10     = 16'd550;
        lux          = 16'd320;
        alarm_level  = 4'd0;
        alarm_src    = 4'b0000;
        alarm_detail = 6'd0;
        scan_frame_and_optionally_dump("page2_config_light.ppm", dump_ppm,
            frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
        check("CONFIG LIGHT theme=1",   dut.p_theme_light == 1'b1);
        check("CONFIG LIGHT blank 0",   blank_nonzero == 0);

        // 6) 切回界面 0 (HOME · BOX-01 海岛箱 · DARK · 标准 98px 底座)
        press_btn(4); // BTNR -> Page 0 (HOME)
        sw[15]       = 1'b0; // DARK
        scan_frame_and_optionally_dump("page0_box01_normal_dark.ppm", dump_ppm,
            frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
        check("HOME BOX01 page=0",      dut.p_page_id == 2'd0);
        check("HOME BOX01 blank zero",  blank_nonzero == 0);
        check("HOME BOX01 body rich",   body_nonzero  > 500000);

        // 7) 界面 0 (HOME · BOX-01 过热 Doom 火焰 + 警戒横幅 + 风扇 · LIGHT 银色机壳)
        sw[15]       = 1'b1; // LIGHT
        temp_x10     = 16'sd365;
        humi_x10     = 16'd550;
        lux          = 16'd380;
        alarm_level  = 4'd2;
        alarm_src    = 4'b0001;
        alarm_detail = 6'b000001; // t_high -> Doom fire + cooling fan
        // 多走 1 帧让 Doom 火焰在消隐期完成预热与传播
        wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk);
        scan_frame_and_optionally_dump("page0_box01_overheat_light.ppm", dump_ppm,
            frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
        check("HOME OVERHEAT fan_on",   dut.p_fan_on == 1'b1);
        check("HOME OVERHEAT blank 0",  blank_nonzero == 0);

        // 8) 界面 0 (HOME · BOX-02 植物玻璃箱 · 干旱加湿喷雾 · 极简 48px 底座 · DARK)
        sw[15]       = 1'b0; // DARK
        press_btn(1); // BTNU -> BOX-02
        press_btn(0); // BTNC -> compact 48px HUD
        temp_x10     = 16'sd253;
        humi_x10     = 16'd240;
        lux          = 16'd340;
        alarm_level  = 4'd2;
        alarm_src    = 4'b0010;
        alarm_detail = 6'b001000; // h_low -> humid_on
        scan_frame_and_optionally_dump("page0_box02_normal_dark.ppm", dump_ppm,
            frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
        check("HOME BOX02 box=1",       dut.p_home_box_id == 1'b1);
        check("HOME BOX02 compact=1",   dut.p_home_hud_compact == 1'b1);
        check("HOME BOX02 humid_on",    dut.p_humid_on == 1'b1);
        check("HOME BOX02 blank 0",     blank_nonzero == 0);

        // 9) 界面 0 (HOME · BOX-02 暗夜低光 + LED 紫粉光锥 · 标准 98px 底座 · DARK)
        press_btn(0); // BTNC -> standard 98px HUD
        temp_x10     = 16'sd220;
        humi_x10     = 16'd580;
        lux          = 16'd30;
        alarm_level  = 4'd2;
        alarm_src    = 4'b0100;
        alarm_detail = 6'b100000; // l_low -> led_on
        scan_frame_and_optionally_dump("page0_box02_night_dark.ppm", dump_ppm,
            frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
        check("HOME BOX02 night led",   dut.p_led_on == 1'b1);
        check("HOME BOX02 night blank", blank_nonzero == 0);
        end // std_ui_blk

        // 10) DDR2 原生 1128x568 RGB565 + 60 fps 硬件 2D PPU 多帧对比测试
        if ($test$plusargs("TEST_DDR")) begin : ddr_test_blk
            integer fbmp, ry, rb, rk, b_val, g_val, r_val, hdr_i, rc, fi;
            reg [127:0] word128;
            reg [26:0]  hw_addr;

            wait (ddr_calib_done === 1'b1);

            // 切回 BOX-01 标准底座 + 舒适日间
            press_btn(1); // BTNU -> BOX-01
            temp_x10     = 16'sd253;
            humi_x10     = 16'd550;
            lux          = 16'd380;
            alarm_level  = 4'd0;
            alarm_src    = 4'b0000;
            alarm_detail = 6'd0;

            fbmp = $fopen("B1_DAY.BMP", "rb");
            check("DDR B1_DAY.BMP opened", fbmp != 0);
            if (fbmp != 0) begin
                for (hdr_i = 0; hdr_i < 54; hdr_i = hdr_i + 1) rc = $fgetc(fbmp);
                for (ry = 567; ry >= 0; ry = ry - 1) begin
                    for (rb = 0; rb < 141; rb = rb + 1) begin
                        for (rk = 0; rk < 8; rk = rk + 1) begin
                            b_val = $fgetc(fbmp);
                            g_val = $fgetc(fbmp);
                            r_val = $fgetc(fbmp);
                            word128[16*rk +: 16] = {r_val[7:3], g_val[7:2], b_val[7:3]};
                        end
                        hw_addr = (ry * 27'd1128) + (rb * 27'd8);
                        u_ddr2_hub.sim_mem[hw_addr[22:3]] = word128;
                    end
                end
                $fclose(fbmp);
                @(negedge clk);
                ddr_scene_ready = 1'b1;
                ddr_scene_id    = 4'd0;
                wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk);
                wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk);
                scan_frame_and_optionally_dump("page0_box01_ppu_f0.ppm", dump_ppm,
                    frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
                check("DDR BOX01 f0 active=1",  dut.u_home_scene.ddr_art_active == 1'b1);
                check("DDR BOX01 f0 blank 0",   blank_nonzero == 0);
                check("DDR BOX01 f0 no under",  ddr_underrun == 1'b0);

                // 推进 12 帧观察云/风车/小船/3 鱼/海鸥/炊烟/水波纹实时位移
                for (fi = 0; fi < 12; fi = fi + 1) begin
                    wait (dut.frame_start == 1'b1);
                    @(negedge dut.pix_clk);
                end
                scan_frame_and_optionally_dump("page0_box01_ppu_f12.ppm", dump_ppm,
                    frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
                check("DDR BOX01 f12 blank 0",  blank_nonzero == 0);
                check("DDR BOX01 f12 no under", ddr_underrun == 1'b0);
            end

            // 切换 BOX-02 极简底座 (g_bot=672) 并加载 B2_DAY.BMP 到 slot 6
            press_btn(1); // BTNU -> BOX-02
            press_btn(0); // BTNC -> compact 48px HUD
            fbmp = $fopen("B2_DAY.BMP", "rb");
            check("DDR B2_DAY.BMP opened", fbmp != 0);
            if (fbmp != 0) begin
                for (hdr_i = 0; hdr_i < 54; hdr_i = hdr_i + 1) rc = $fgetc(fbmp);
                for (ry = 567; ry >= 0; ry = ry - 1) begin
                    for (rb = 0; rb < 141; rb = rb + 1) begin
                        for (rk = 0; rk < 8; rk = rk + 1) begin
                            b_val = $fgetc(fbmp);
                            g_val = $fgetc(fbmp);
                            r_val = $fgetc(fbmp);
                            word128[16*rk +: 16] = {r_val[7:3], g_val[7:2], b_val[7:3]};
                        end
                        hw_addr = (27'd6 * 27'h0A0000) + (ry * 27'd1128) + (rb * 27'd8);
                        u_ddr2_hub.sim_mem[hw_addr[22:3]] = word128;
                    end
                end
                $fclose(fbmp);
                @(negedge clk);
                ddr_scene_ready = 1'b1;
                ddr_scene_id    = 4'd6;
                wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk);
                wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk);
                scan_frame_and_optionally_dump("page0_box02_ppu_f0.ppm", dump_ppm,
                    frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
                check("DDR BOX02 f0 active=1",  dut.u_home_scene.ddr_art_active == 1'b1);
                check("DDR BOX02 f0 blank 0",   blank_nonzero == 0);
                check("DDR BOX02 f0 no under",  ddr_underrun == 1'b0);

                // 推进 12 帧观察 BOX-02 荧光孢子/生态光蝶位移
                for (fi = 0; fi < 12; fi = fi + 1) begin
                    wait (dut.frame_start == 1'b1);
                    @(negedge dut.pix_clk);
                end
                scan_frame_and_optionally_dump("page0_box02_ppu_f12.ppm", dump_ppm,
                    frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
                check("DDR BOX02 f12 blank 0",  blank_nonzero == 0);
                check("DDR BOX02 f12 no under", ddr_underrun == 1'b0);
            end
        end

        // 11A) Stage 6B 专项视觉验证 Batch A：太阳移动 + 炊烟元胞机 + 夜间 LED/灯塔分离 (+FX_A)
        if ($test$plusargs("FX_A")) begin : fx_a_blk
            integer fi;
            wait (ddr_calib_done === 1'b1);
            load_bmp_to_slot("B1_DAY.BMP", 4'd0);
            load_bmp_to_slot("B1_NGT.BMP", 4'd1);

            // (a) BOX-01 DAY 低光太阳 (lux=130) + 炊烟元胞机真实推进 36 帧
            sw[15] = 1'b0;
            temp_x10 = 16'sd253; humi_x10 = 16'd550; lux = 16'd130;
            alarm_level = 4'd0; alarm_src = 4'd0; alarm_detail = 6'd0;
            @(negedge clk);
            ddr_scene_ready = 1'b1;
            ddr_scene_id    = 4'd0;
            for (fi = 0; fi < 36; fi = fi + 1) begin
                wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk);
            end
            scan_frame_and_optionally_dump("fx_01_sun_low_lux.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("FX01 sun low lux ok", blank_nonzero == 0 && ddr_underrun == 1'b0);

            // (b) BOX-01 DAY 强光太阳 (lux=880) — 太阳移至高弧 + 海面倒影跟随 + 炊烟继续演进
            lux = 16'd880;
            dut.u_home_scene.u_ppu.lux_smooth = 12'd860; // 快速逼近高光，留余量走真实 IIR
            for (fi = 0; fi < 6; fi = fi + 1) begin
                wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk);
            end
            scan_frame_and_optionally_dump("fx_02_sun_high_lux.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("FX02 sun high lux ok", blank_nonzero == 0 && ddr_underrun == 1'b0);

            // (c) BOX-01 NIGHT + 顶棚冷白 LED + 360° 暖金灯塔探照光（满幅左扫 + 正扫闪光）
            temp_x10 = 16'sd210; humi_x10 = 16'd550; lux = 16'd20;
            alarm_level = 4'd2; alarm_src = 4'b0100; alarm_detail = 6'b100000; // l_low -> LED ON
            @(negedge clk); ddr_scene_id = 4'd1;
            wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk);
            dut.u_home_scene.u_ppu.anim_frame = 12'd256; // lt_ph = 32 (满幅左扫 254px 穿过顶棚 LED 区域)
            wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk);
            scan_frame_and_optionally_dump("fx_03_night_led_lh_sweep.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("FX03 night lh sweep ok", blank_nonzero == 0 && dut.p_led_on == 1'b1);

            dut.u_home_scene.u_ppu.anim_frame = 12'd128; // lt_ph = 16 (正扫朝向观众：灯室亮闪)
            wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk);
            scan_frame_and_optionally_dump("fx_04_night_led_lh_flash.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("FX04 night lh flash ok", blank_nonzero == 0 && dut.p_led_on == 1'b1);
        end

        // 11B) Stage 6B 专项视觉验证 Batch B：暴雨 + 飘雪 + 风扇加湿 + BOX-02 光束 + 过热横幅 (+FX_B)
        if ($test$plusargs("FX_B")) begin : fx_b_blk
            integer fi;
            wait (ddr_calib_done === 1'b1);
            load_bmp_to_slot("B1_DAY.BMP", 4'd0);
            load_bmp_to_slot("B1_HOT.BMP", 4'd2);
            load_bmp_to_slot("B1_CLD.BMP", 4'd3);
            load_bmp_to_slot("B1_WET.BMP", 4'd4);
            load_bmp_to_slot("B2_DAY.BMP", 4'd6);

            // (d) BOX-01 STORM RAIN（三层视差斜雨 + 排风）
            sw[15] = 1'b0;
            temp_x10 = 16'sd240; humi_x10 = 16'd880; lux = 16'd220;
            alarm_level = 4'd2; alarm_src = 4'b0010; alarm_detail = 6'b000100; // h_high -> storm rain + fan
            @(negedge clk);
            ddr_scene_ready = 1'b1;
            ddr_scene_id    = 4'd4;
            for (fi = 0; fi < 3; fi = fi + 1) begin
                wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk);
            end
            scan_frame_and_optionally_dump("fx_05_storm_rain.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("FX05 storm rain ok", blank_nonzero == 0);

            // (e) BOX-01 FROST SNOW（三层摇曳圆片雪花）
            temp_x10 = 16'sd80; humi_x10 = 16'd520; lux = 16'd300;
            alarm_level = 4'd2; alarm_src = 4'b0001; alarm_detail = 6'b000010; // t_low -> snow
            @(negedge clk); ddr_scene_id = 4'd3;
            for (fi = 0; fi < 3; fi = fi + 1) begin
                wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk);
            end
            scan_frame_and_optionally_dump("fx_06_frost_snow.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("FX06 frost snow ok", blank_nonzero == 0);

            // (f) BOX-01 FAN 弯曲飘逸风带 + HUMIDIFIER 双喷嘴水雾
            press_btn(3); // BTNL -> Page 2 (CONFIG)
            press_btn(2); // cursor 0 -> 1
            press_btn(2); // cursor 1 -> 2 (COOLING FAN)
            press_btn(0); // BTNC -> fan_mode = 1 (FORCE ON)
            press_btn(4); // BTNR -> Page 0 (HOME)
            temp_x10 = 16'sd260; humi_x10 = 16'd180; lux = 16'd420;
            alarm_level = 4'd2; alarm_src = 4'b0010; alarm_detail = 6'b001000; // h_low -> humid ON
            @(negedge clk); ddr_scene_id = 4'd0;
            for (fi = 0; fi < 6; fi = fi + 1) begin
                wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk);
            end
            scan_frame_and_optionally_dump("fx_07_fan_humid.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("FX07 fan+humid ok", blank_nonzero == 0 && dut.p_fan_on == 1'b1 && dut.p_humid_on == 1'b1);

            // (g) BOX-02 DAY 光照联动柔和光束 + 漂浮尘埃微粒
            press_btn(3); // CONFIG
            press_btn(0); // ON -> OFF
            press_btn(0); // OFF -> AUTO
            press_btn(4); // HOME
            press_btn(1); // BOX-01 -> BOX-02
            temp_x10 = 16'sd250; humi_x10 = 16'd560; lux = 16'd760;
            alarm_level = 4'd0; alarm_src = 4'd0; alarm_detail = 6'd0;
            @(negedge clk); ddr_scene_id = 4'd6;
            dut.u_home_scene.u_ppu.lux_smooth = 12'd760;
            for (fi = 0; fi < 3; fi = fi + 1) begin
                wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk);
            end
            scan_frame_and_optionally_dump("fx_08_box02_sunbeam.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("FX08 box02 sunbeam ok", blank_nonzero == 0);

            // (h) BOX-01 OVERHEAT + LIGHT 主题（验证 2-bit AA 警戒横幅 + Doom 火焰）
            press_btn(1); // BOX-02 -> BOX-01
            sw[15] = 1'b1; // LIGHT
            temp_x10 = 16'sd365; humi_x10 = 16'd550; lux = 16'd480;
            alarm_level = 4'd2; alarm_src = 4'b0001; alarm_detail = 6'b000001;
            @(negedge clk); ddr_scene_id = 4'd2;
            for (fi = 0; fi < 3; fi = fi + 1) begin
                wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk);
            end
            scan_frame_and_optionally_dump("fx_09_overheat_light.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("FX09 overheat light ok", blank_nonzero == 0);
        end

        // 11C) 精修复测 (+FX_P)：雪花修复 + 弯曲风带/64x64水雾 + 夜间风电/LED平滑 + BOX-02平滑光束
        if ($test$plusargs("FX_P")) begin : fx_p_blk
            integer fi;
            wait (ddr_calib_done === 1'b1);
            load_bmp_to_slot("B1_DAY.BMP", 4'd0);
            load_bmp_to_slot("B1_NGT.BMP", 4'd1);
            load_bmp_to_slot("B1_CLD.BMP", 4'd3);
            load_bmp_to_slot("B2_DAY.BMP", 4'd6);

            // 1) 夜间 LED 平滑渐隐 + 360° 暖金灯塔左扫 + 风电叶轮清晰在前
            sw[15] = 1'b0;
            temp_x10 = 16'sd210; humi_x10 = 16'd550; lux = 16'd20;
            alarm_level = 4'd2; alarm_src = 4'b0100; alarm_detail = 6'b100000;
            @(negedge clk); ddr_scene_ready = 1'b1; ddr_scene_id = 4'd1;
            wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk);
            dut.u_home_scene.u_ppu.anim_frame = 12'd256;
            wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk);
            scan_frame_and_optionally_dump("fx_03_night_led_lh_sweep.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("FXP03 night lh sweep ok", blank_nonzero == 0);

            // 2) 霜寒飘雪（7-bit 求和零斜线回归验证）
            temp_x10 = 16'sd80; humi_x10 = 16'd520; lux = 16'd300;
            alarm_level = 4'd2; alarm_src = 4'b0001; alarm_detail = 6'b000010;
            @(negedge clk); ddr_scene_id = 4'd3;
            dut.u_home_scene.u_ppu.lux_smooth = 12'd300;
            for (fi = 0; fi < 2; fi = fi + 1) begin wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk); end
            scan_frame_and_optionally_dump("fx_06_frost_snow.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("FXP06 frost snow ok", blank_nonzero == 0);

            // 3) 风扇大弧度 S 型飘逸风带 + 加湿器双喷嘴 + 64x64 高斯水雾云
            press_btn(3); press_btn(2); press_btn(2); press_btn(0); press_btn(4); // FAN FORCE ON
            temp_x10 = 16'sd260; humi_x10 = 16'd180; lux = 16'd420;
            alarm_level = 4'd2; alarm_src = 4'b0010; alarm_detail = 6'b001000;
            @(negedge clk); ddr_scene_id = 4'd0;
            dut.u_home_scene.u_ppu.lux_smooth = 12'd420;
            for (fi = 0; fi < 4; fi = fi + 1) begin wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk); end
            scan_frame_and_optionally_dump("fx_07_fan_humid.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("FXP07 fan+humid ok", blank_nonzero == 0);

            // 4) BOX-02 平滑渐变日光束
            press_btn(3); press_btn(0); press_btn(0); press_btn(4); press_btn(1); // FAN AUTO + BOX-02
            temp_x10 = 16'sd250; humi_x10 = 16'd560; lux = 16'd760;
            alarm_level = 4'd0; alarm_src = 4'd0; alarm_detail = 6'd0;
            @(negedge clk); ddr_scene_id = 4'd6;
            dut.u_home_scene.u_ppu.lux_smooth = 12'd760;
            for (fi = 0; fi < 2; fi = fi + 1) begin wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk); end
            scan_frame_and_optionally_dump("fx_08_box02_sunbeam.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("FXP08 box02 sunbeam ok", blank_nonzero == 0);
        end

        // 11D) Stage 7 视觉验证 Batch A (+S7_A)：云遮太阳无方框 + 热日快转 + 强光白核 + 干+黑 + 干+冷 + 热+黑
        if ($test$plusargs("S7_A")) begin : s7_a_blk
            integer fi;
            wait (ddr_calib_done === 1'b1);
            if (dut.p_home_box_id) press_btn(1); // 确保从 BOX-01 开始
            load_bmp_to_slot("B1_DAY.BMP", 4'd0);
            load_bmp_to_slot("B1_HOT.BMP", 4'd2);
            load_bmp_to_slot("B1_DRY.BMP", 4'd5);
            load_bmp_to_slot("B1_CDR.BMP", 4'd12);

            // (1) BOX-01 DAY: 故意把云 cl0_x 对准 HTML 太阳，验证 Option A 蓬松遮挡、零方形色块！
            sw[15] = 1'b0;
            temp_x10 = 16'sd253; humi_x10 = 16'd550; lux = 16'd420;
            alarm_level = 4'd0; alarm_src = 4'd0; alarm_detail = 6'd0;
            @(negedge clk); ddr_scene_ready = 1'b1; ddr_scene_id = 4'd0;
            dut.u_home_scene.u_ppu.lux_smooth = 12'd420;
            wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk);
            // sun_x ~ 680, sun_y ~ 166; cl0 在 y=130..161, cl1 在 y=170..201 -> 让 cl0 与 cl1 同时压过太阳上下缘
            dut.u_home_scene.u_ppu.cl0_x = 11'd740;
            dut.u_home_scene.u_ppu.cl1_x = 11'd760;
            wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk);
            scan_frame_and_optionally_dump("s7_01_b1_day_sun_cloud.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("S7_01 sun+cloud ok", blank_nonzero == 0);

            // (2) BOX-01 HOT + HIGH LUX: 过热太阳高速旋转（两帧间隔验证旋转位移）+ Doom 火焰
            temp_x10 = 16'sd395; humi_x10 = 16'd460; lux = 16'd760;
            alarm_level = 4'd2; alarm_src = 4'b0101; alarm_detail = 6'b010001; // l_high + t_high
            @(negedge clk); ddr_scene_id = 4'd2;
            dut.u_home_scene.u_ppu.lux_smooth = 12'd760;
            dut.u_home_scene.u_ppu.cl0_x = 11'd240;
            dut.u_home_scene.u_ppu.cl1_x = 11'd420;
            for (fi = 0; fi < 3; fi = fi + 1) begin wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk); end
            scan_frame_and_optionally_dump("s7_02_b1_hot_glare_f1.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("S7_02 hot glare f1 ok", blank_nonzero == 0);
            for (fi = 0; fi < 6; fi = fi + 1) begin wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk); end
            scan_frame_and_optionally_dump("s7_03_b1_hot_glare_f2.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("S7_03 hot glare f2 ok", blank_nonzero == 0);

            // (3) BOX-01 DRY + DARK: 海干 + 天黑压暗 + 独立弯月 + 星空 + 灯塔！
            temp_x10 = 16'sd240; humi_x10 = 16'd160; lux = 16'd20;
            alarm_level = 4'd2; alarm_src = 4'b0110; alarm_detail = 6'b101000; // l_low + h_low
            @(negedge clk); ddr_scene_id = 4'd5;
            dut.u_home_scene.u_ppu.lux_smooth = 12'd20;
            for (fi = 0; fi < 2; fi = fi + 1) begin wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk); end
            scan_frame_and_optionally_dump("s7_04_b1_dry_dark.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("S7_04 dry+dark ok", blank_nonzero == 0);

            // (4) BOX-01 COLD + DRY: B1_CDR 零水位纯雪海床 + 连续顺滑大雪！
            temp_x10 = 16'sd50; humi_x10 = 16'd140; lux = 16'd300;
            alarm_level = 4'd2; alarm_src = 4'b0011; alarm_detail = 6'b001010; // h_low + t_low
            @(negedge clk); ddr_scene_id = 4'd12;
            dut.u_home_scene.u_ppu.lux_smooth = 12'd300;
            for (fi = 0; fi < 2; fi = fi + 1) begin wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk); end
            scan_frame_and_optionally_dump("s7_05_b1_cold_dry.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("S7_05 cold+dry ok", blank_nonzero == 0);

            // (5) BOX-01 HOT + DARK: 暗红夜空 + 独立弯月替代燃烧太阳 + Doom 火焰！
            temp_x10 = 16'sd395; humi_x10 = 16'd480; lux = 16'd15;
            alarm_level = 4'd2; alarm_src = 4'b0101; alarm_detail = 6'b100001; // l_low + t_high
            @(negedge clk); ddr_scene_id = 4'd2;
            dut.u_home_scene.u_ppu.lux_smooth = 12'd15;
            for (fi = 0; fi < 3; fi = fi + 1) begin wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk); end
            scan_frame_and_optionally_dump("s7_06_b1_hot_dark.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("S7_06 hot+dark ok", blank_nonzero == 0);
        end

        // 11E) Stage 7 视觉验证 Batch B (+S7_B)：冷+湿 + 风扇顺滑风带 + BOX-02 过湿水线暴雨 + BOX-02 连续大雪 + 清晰字体页
        if ($test$plusargs("S7_B")) begin : s7_b_blk
            integer fi;
            wait (ddr_calib_done === 1'b1);
            if (dut.p_home_box_id) press_btn(1); // 确保从 BOX-01 开始
            load_bmp_to_slot("B1_DAY.BMP", 4'd0);
            load_bmp_to_slot("B1_WET.BMP", 4'd4);
            load_bmp_to_slot("B2_CLD.BMP", 4'd9);
            load_bmp_to_slot("B2_WET.BMP", 4'd10);

            // (6) BOX-01 COLD + WET: 高水位冰层 + 连续大雪 + 暴雨共存
            sw[15] = 1'b0;
            temp_x10 = 16'sd60; humi_x10 = 16'd900; lux = 16'd220;
            alarm_level = 4'd2; alarm_src = 4'b0011; alarm_detail = 6'b000110; // h_high + t_low
            @(negedge clk); ddr_scene_ready = 1'b1; ddr_scene_id = 4'd4;
            for (fi = 0; fi < 2; fi = fi + 1) begin wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk); end
            scan_frame_and_optionally_dump("s7_07_b1_cold_wet.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("S7_07 cold+wet ok", blank_nonzero == 0);

            // (7) BOX-01 FAN 顺滑无撕裂风带
            press_btn(3); press_btn(2); press_btn(2); press_btn(0); press_btn(4); // CONFIG -> FAN ON -> HOME
            temp_x10 = 16'sd255; humi_x10 = 16'd520; lux = 16'd420;
            alarm_level = 4'd0; alarm_src = 4'd0; alarm_detail = 6'd0;
            @(negedge clk); ddr_scene_id = 4'd0;
            dut.u_home_scene.u_ppu.lux_smooth = 12'd420;
            for (fi = 0; fi < 5; fi = fi + 1) begin wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk); end
            scan_frame_and_optionally_dump("s7_08_b1_fan_wind.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("S7_08 fan wind ok", blank_nonzero == 0 && dut.p_fan_on == 1'b1);

            // (8) BOX-02 WET: 漫过苔藓高水线 + BOX-01 同款 3 层斜雨！
            press_btn(3); press_btn(0); press_btn(0); press_btn(4); press_btn(1); // FAN AUTO + BOX-02
            temp_x10 = 16'sd220; humi_x10 = 16'd910; lux = 16'd240;
            alarm_level = 4'd2; alarm_src = 4'b0010; alarm_detail = 6'b000100; // h_high
            @(negedge clk); ddr_scene_id = 4'd10;
            for (fi = 0; fi < 3; fi = fi + 1) begin wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk); end
            scan_frame_and_optionally_dump("s7_09_b2_wet_rain.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("S7_09 b2 wet+rain ok", blank_nonzero == 0);

            // (9) BOX-02 COLD: 与 BOX-01 共用新版连续顺滑大雪！
            temp_x10 = 16'sd60; humi_x10 = 16'd520; lux = 16'd260;
            alarm_level = 4'd2; alarm_src = 4'b0001; alarm_detail = 6'b000010; // t_low
            @(negedge clk); ddr_scene_id = 4'd9;
            for (fi = 0; fi < 2; fi = fi + 1) begin wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk); end
            scan_frame_and_optionally_dump("s7_10_b2_cold_snow.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("S7_10 b2 cold+snow ok", blank_nonzero == 0);

            // (10) Page 2 (DATA) 锐利 Terminus/Spleen 数字与界面验证
            press_btn(4); // HOME -> DATA
            temp_x10 = 16'sd253; humi_x10 = 16'd550; lux = 16'd380;
            alarm_level = 4'd0; alarm_src = 4'd0; alarm_detail = 6'd0;
            for (fi = 0; fi < 2; fi = fi + 1) begin wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk); end
            scan_frame_and_optionally_dump("s7_11_page1_data_font.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("S7_11 data font ok", blank_nonzero == 0);
        end

        // 11F) Stage 8 专项视觉验证 (+S8_VIS)：过热太阳/血月狂转抖动 + BOX-02 过热 + 界面 2 STEP 刻度卡
        if ($test$plusargs("S8_VIS")) begin : s8_vis_blk
            integer fi;
            wait (ddr_calib_done === 1'b1);
            if (dut.p_home_box_id) press_btn(1); // 确保从 BOX-01 开始
            load_bmp_to_slot("B1_HOT.BMP", 4'd2);
            load_bmp_to_slot("B2_HOT.BMP", 4'd8);

            // (1) BOX-01 过热白天：红温烈焰太阳 + 扩大芒刺 + 128px 旺火 + 四边红温暗角 + 上升火星 + 熔岩倒影
            sw[15] = 1'b0;
            temp_x10 = 16'sd395; humi_x10 = 16'd460; lux = 16'd520;
            alarm_level = 4'd2; alarm_src = 4'b0001; alarm_detail = 6'b000001; // t_high
            @(negedge clk); ddr_scene_ready = 1'b1; ddr_scene_id = 4'd2;
            dut.u_home_scene.u_ppu.lux_smooth = 12'd520;
            for (fi = 0; fi < 6; fi = fi + 1) begin wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk); end
            scan_frame_and_optionally_dump("s8_01_b1_hot_day.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("S8_01 b1 hot day ok", blank_nonzero == 0);

            // (2) BOX-01 过热暗夜（血月 + 12 道旋转芒刺 + 抖动两帧对比）
            temp_x10 = 16'sd395; humi_x10 = 16'd460; lux = 16'd15;
            alarm_level = 4'd2; alarm_src = 4'b0101; alarm_detail = 6'b100001; // l_low + t_high
            @(negedge clk); ddr_scene_id = 4'd2;
            dut.u_home_scene.u_ppu.lux_smooth = 12'd15;
            for (fi = 0; fi < 3; fi = fi + 1) begin wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk); end
            scan_frame_and_optionally_dump("s8_02_b1_hot_night_f1.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("S8_02 b1 blood moon f1 ok", blank_nonzero == 0);
            for (fi = 0; fi < 3; fi = fi + 1) begin wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk); end
            scan_frame_and_optionally_dump("s8_03_b1_hot_night_f2.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("S8_03 b1 blood moon f2 ok", blank_nonzero == 0);

            // (3) BOX-02 过热（128px 旺火 + 顶棚红警光幕 + 四边红温暗角 + 上升火星 + 暖红滤镜）
            press_btn(1); // BOX-01 -> BOX-02
            temp_x10 = 16'sd395; humi_x10 = 16'd460; lux = 16'd420;
            alarm_level = 4'd2; alarm_src = 4'b0001; alarm_detail = 6'b000001; // t_high
            @(negedge clk); ddr_scene_id = 4'd8;
            dut.u_home_scene.u_ppu.lux_smooth = 12'd420;
            for (fi = 0; fi < 5; fi = fi + 1) begin wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk); end
            scan_frame_and_optionally_dump("s8_04_b2_hot.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("S8_04 b2 hot ok", blank_nonzero == 0);

            // (4) 界面 2 ALL 视图：默认 STEP=1 + 进入编辑聚焦 SLOT_STEP 金框高亮
            press_btn(4); // HOME -> DATA (ALL)
            temp_x10 = 16'sd253; humi_x10 = 16'd550; lux = 16'd380;
            alarm_level = 4'd0; alarm_src = 4'd0; alarm_detail = 6'd0;
            for (fi = 0; fi < 2; fi = fi + 1) begin wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk); end
            scan_frame_and_optionally_dump("s8_05_data_all_default.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("S8_05 data all default ok", blank_nonzero == 0);

            press_btn(0); // enter edit (slot 0)
            press_btn(3); // BTNL -> SLOT_STEP (slot 6)
            for (fi = 0; fi < 2; fi = fi + 1) begin wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk); end
            scan_frame_and_optionally_dump("s8_06_data_all_step_edit.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("S8_06 data step edit ok", blank_nonzero == 0);
        end

        // ====================================================================
        // 阶段 9C 视觉验收导出 (+STAGE9_GALLERY +DUMP_PPM)
        // ====================================================================
        if ($test$plusargs("STAGE9_GALLERY")) begin : s9_gallery_blk
            integer fi;
            $display("  [info] Running +STAGE9_GALLERY (bilingual ZH/EN + 04 TEST + 2x bold conflict)...");

            // 1) 03 CONFIG 中文界面 (SW[14]=1, SW[13]=0)
            @(negedge clk);
            sw = 16'b0_1_0_0_0_1_111_000000_1; // SW[14]=1(ZH), SW[10]=1(BZ)
            eff_fault_detail = 3'b000; test_conflict = 3'b000;
            audio_phase = 2'd0; buzz_pattern_id = 4'd0; ddr_voice_ready = 1'b1;
            repeat (5) @(negedge clk);
            // 翻到 page 2 (03 CONFIG)
            while (dut.page_id_sys != 2'd2) press_btn(4);
            for (fi = 0; fi < 2; fi = fi + 1) begin wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk); end
            scan_frame_and_optionally_dump("s9_01_config_zh.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("S9_01 config ZH ok", blank_nonzero == 0 && body_nonzero > 5000);

            // 2) 04 TEST 中文正常态 (SW[13]=1 自动跳入 04 TEST, SW[0]=1 全屏蔽正常)
            @(negedge clk);
            sw = 16'b0_1_1_0_0_1_111_000000_1;
            temp_x10 = 16'sd240; humi_x10 = 16'd550; lux = 16'd365;
            alarm_level = 4'd0; alarm_src = 4'd0; alarm_detail = 6'd0;
            eff_fault_detail = 3'b000; test_conflict = 3'b000;
            audio_phase = 2'd0; buzz_pattern_id = 4'd0; ddr_voice_ready = 1'b1;
            for (fi = 0; fi < 2; fi = fi + 1) begin wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk); end
            scan_frame_and_optionally_dump("s9_02_test_zh_normal.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("S9_02 test ZH normal ok", blank_nonzero == 0 && dut.p_page_id == 2'd3);

            // 3) 04 TEST 中文同轴冲突 2x 大字加粗告警 (温度高低同开 + 湿度偏高 + 声学语音播报中)
            @(negedge clk);
            sw = 16'b0_1_1_0_0_1_111_00_01_11_0; // SW[0]=0, SW[1:2]=11(温冲突), SW[3]=1(湿高)
            temp_x10 = 16'sd355; humi_x10 = 16'd870; lux = 16'd365;
            alarm_level = 4'd2; alarm_src = 4'b0011; alarm_detail = 6'b000101;
            eff_fault_detail = 3'b000; test_conflict = 3'b001; // t_conflict
            audio_phase = 2'd2; buzz_pattern_id = 4'd5; ddr_voice_ready = 1'b1;
            for (fi = 0; fi < 2; fi = fi + 1) begin wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk); end
            scan_frame_and_optionally_dump("s9_03_test_zh_conflict.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("S9_03 test ZH conflict ok", blank_nonzero == 0);

            // 4) 04 TEST 英文同轴冲突 2x 大字加粗告警 + 无卡警笛兜底态
            @(negedge clk);
            sw = 16'b0_0_1_0_0_1_111_00_11_11_0; // SW[14]=0(EN), T+H 冲突
            test_conflict = 3'b011; audio_phase = 2'd1; buzz_pattern_id = 4'd5; ddr_voice_ready = 1'b0;
            for (fi = 0; fi < 2; fi = fi + 1) begin wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk); end
            scan_frame_and_optionally_dump("s9_04_test_en_conflict.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("S9_04 test EN conflict ok", blank_nonzero == 0);
        end

        // ====================================================================
        // 阶段 10 视觉验收导出 (+STAGE10_VIS +DUMP_PPM)
        //   覆盖：全四页中文 + 设置页 (SWxx) 提示 + 单路离线隔离 (3'b100 / 3'b001)
        // ====================================================================
        if ($test$plusargs("STAGE10_VIS")) begin : s10_vis_blk
            integer fi;
            $display("  [info] Running +STAGE10_VIS (full ZH 4-page + SW hints + per-channel fault isolation)...");

            // 预热 3 帧，让三路历史曲线完成首次预填并注入波动
            @(negedge clk);
            sw = 16'b0_1_0_0_0_1_0000000000; // SW[14]=1(ZH), SW[10]=1(BUZZ ON), SW[15]=0(DARK)
            temp_x10 = 16'sd253; humi_x10 = 16'd550; lux = 16'd320;
            alarm_level = 4'd0; alarm_src = 4'd0; alarm_detail = 6'd0;
            eff_fault_detail = 3'b000; test_conflict = 3'b000;
            audio_phase = 2'd0; buzz_pattern_id = 4'd0; ddr_voice_ready = 1'b1;
            for (fi = 0; fi < 3; fi = fi + 1) begin
                wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk);
                temp_x10 = temp_x10 + 16'sd12;
                humi_x10 = humi_x10 + 16'd20;
                lux      = lux + 16'd35;
            end

            // 1) 01 HOME 中文标准底座 + 过热横幅 + 风扇散热 (验证顶部双行铭牌/灯阵/执行器槽/侧壁/标准底座/过热横幅)
            @(negedge clk);
            while (dut.page_id_sys != 2'd0) press_btn(4);
            temp_x10 = 16'sd365; humi_x10 = 16'd550; lux = 16'd380;
            alarm_level = 4'd2; alarm_src = 4'b0001; alarm_detail = 6'b000001;
            eff_fault_detail = 3'b000;
            for (fi = 0; fi < 2; fi = fi + 1) begin wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk); end
            scan_frame_and_optionally_dump("s10_01_home_zh_std.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("S10_01 home ZH std overheat ok", blank_nonzero == 0 && dut.p_fan_on == 1'b1);

            // 2) 01 HOME 中文极简底座 + BOX-02 + 仅光照离线 (fault_detail = 3'b100)
            press_btn(1); // BOX-01 -> BOX-02
            press_btn(0); // std -> compact
            @(negedge clk);
            temp_x10 = 16'sd253; humi_x10 = 16'd550; lux = 16'd0;
            alarm_level = 4'd3; alarm_src = 4'b1000; alarm_detail = 6'd0;
            eff_fault_detail = 3'b100; // 仅光照离线
            for (fi = 0; fi < 2; fi = fi + 1) begin wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk); end
            scan_frame_and_optionally_dump("s10_02_home_zh_compact_lux_off.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("S10_02 home ZH compact lux-off ok", blank_nonzero == 0 && dut.p_home_hud_compact == 1'b1);
            press_btn(0); // compact -> std
            press_btn(1); // BOX-02 -> BOX-01

            // 3) 02 DATA 中文总览 + 仅温度离线 (fault_detail = 3'b001)，湿度与光照正常显示与绘图
            press_btn(4); // HOME -> DATA (ALL)
            @(negedge clk);
            temp_x10 = 16'sd0; humi_x10 = 16'd580; lux = 16'd390;
            alarm_level = 4'd3; alarm_src = 4'b1000; alarm_detail = 6'd0;
            eff_fault_detail = 3'b001; // 仅温度离线
            for (fi = 0; fi < 2; fi = fi + 1) begin wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk); end
            scan_frame_and_optionally_dump("s10_03_data_zh_all_temp_off.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("S10_03 data ZH all temp-off ok", blank_nonzero == 0 && dut.p_page_id == 2'd1);

            // 4) 02 DATA 中文单通道温度详图 + 编辑态 (edit_slot=0 温上限)
            @(negedge clk);
            temp_x10 = 16'sd268; humi_x10 = 16'd580; lux = 16'd390;
            alarm_level = 4'd0; alarm_src = 4'd0; alarm_detail = 6'd0;
            eff_fault_detail = 3'b000;
            press_btn(2); // BTND -> TEMP DETAIL (data_view=1)
            press_btn(0); // BTNC -> EDIT LOCK (slot=0)
            for (fi = 0; fi < 2; fi = fi + 1) begin wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk); end
            scan_frame_and_optionally_dump("s10_04_data_zh_detail_edit.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("S10_04 data ZH detail edit ok", blank_nonzero == 0 && dut.p_edit_mode == 1'b1);
            press_btn(0); // exit edit

            // 5) 03 CONFIG 中文 + 5 个 (SWxx) 提示 + 右侧全中文 + 仅光照离线 (3'b100) + 过热风扇/干旱加湿仍激活
            press_btn(4); // DATA -> CONFIG
            @(negedge clk);
            temp_x10 = 16'sd365; humi_x10 = 16'd220; lux = 16'd0;
            alarm_level = 4'd3; alarm_src = 4'b1011; alarm_detail = 6'b101001; // l_low + h_low + t_high
            eff_fault_detail = 3'b100; // 光照离线，灯带仍显示温湿度报警，风扇与加湿器继续联动。
            for (fi = 0; fi < 2; fi = fi + 1) begin wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk); end
            scan_frame_and_optionally_dump("s10_05_config_zh_lux_off.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("S10_05 config ZH lux-off ok", blank_nonzero == 0 && dut.p_led_on && dut.p_fan_on && dut.p_humid_on);

            // 6) 04 TEST 中文 (验证右侧声学面板报警等级 L2 越限 + 节拍#5 四急)
            @(negedge clk);
            sw = 16'b0_1_1_0_0_1_111_000101_0; // SW[14]=1(ZH), SW[13]=1(TEST), SW[10]=1(BZ)
            temp_x10 = 16'sd355; humi_x10 = 16'd870; lux = 16'd365;
            alarm_level = 4'd2; alarm_src = 4'b0011; alarm_detail = 6'b000101;
            eff_fault_detail = 3'b000; test_conflict = 3'b000;
            audio_phase = 2'd2; buzz_pattern_id = 4'd5; ddr_voice_ready = 1'b1;
            for (fi = 0; fi < 2; fi = fi + 1) begin wait (dut.frame_start == 1'b1); @(negedge dut.pix_clk); end
            scan_frame_and_optionally_dump("s10_06_test_zh.ppm", dump_ppm,
                frame_lines, vs_high_lines, blank_nonzero, topbar_nonzero, body_nonzero);
            check("S10_06 test ZH ok", blank_nonzero == 0 && dut.p_page_id == 2'd3);
        end

        $display("=====================================================");
        if (errors == 0)
            $display("==== VGA TEST PASSED ====");
        else
            $display("==== VGA TEST FAILED : %0d error(s) ====", errors);
        $display("=====================================================");
        $finish;
    end

    initial begin
        repeat (6) #1_000_000_000;
        $display("==== VGA TEST TIMEOUT ====");
        $finish;
    end

endmodule

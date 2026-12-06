// ============================================================================
//  top/sys_tb.v —— 系统级联调仿真（真实传感器 + 5 按键调区间 + 区间报警 + 720p VGA）
// ============================================================================
`timescale 1ns / 1ps

module sys_tb;

    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg         arst_n = 1'b0;
    reg  [15:0] sw     = 16'h0400; // 上电：SW[10]=1 (BUZZ ON), MUTE OFF, DARK（验证冷启动零误报）
    reg  [4:0]  btn    = 5'b00000; // {BTNR, BTNL, BTND, BTNU, BTNC}

    wire [15:0] led;
    wire [7:0]  an, seg;
    wire        oled_cs, oled_sdin, oled_sclk, oled_dc, oled_res;
    wire        hygro_scl, hygro_sda;
    wire        als_cs, als_sclk;
    wire [3:0]  vga_r, vga_g, vga_b;
    wire        vga_hs, vga_vs;
    wire        buzz;
    wire        aud_pwm, aud_sd;
    wire        uart_txd;
    reg         sd_cd   = 1'b1; // 无卡状态（高电平未插卡，验证无卡兜底与 LED[15:9]=0）
    reg         sd_miso = 1'b1;
    wire        sd_reset, sd_sck, sd_mosi, sd_cs_n;
    wire [12:0] ddr2_addr;
    wire [2:0]  ddr2_ba;
    wire        ddr2_cas_n, ddr2_ras_n, ddr2_we_n;
    wire [0:0]  ddr2_ck_n, ddr2_ck_p, ddr2_cke, ddr2_cs_n, ddr2_odt;
    wire [15:0] ddr2_dq;
    wire [1:0]  ddr2_dqs_n, ddr2_dqs_p, ddr2_dm;

    pullup(hygro_scl);
    pullup(hygro_sda);

    // HDC1080 I2C 从机模型：+25.3 C (25937) / 55.0 %RH (36045)
    hdc1080_model #(
        .BIT_NS        (80),
        .POWER_NS      (400),
        .CONVERSION_NS (400)
    ) u_hdc1080 (
        .scl                (hygro_scl),
        .sda                (hygro_sda),
        .temp_raw           (16'd25937),
        .humi_raw           (16'd36045),
        .nack_write_address (1'b0),
        .nack_humidity_read (1'b0)
    );

    // ADC081S021 SPI 从机模型：码值 124 -> 320 lux
    reg [15:0] als_shift = 16'd0;
    reg        als_miso  = 1'b0;

    always @(negedge als_cs) begin
        als_shift = {3'b000, 8'd124, 5'b00000};
        als_miso  = als_shift[15];
    end

    always @(negedge als_sclk) begin
        if (!als_cs) begin
            als_miso  <= als_shift[15];
            als_shift <= {als_shift[14:0], 1'b0};
        end
    end

    integer errors       = 0;
    integer uart_toggles = 0;
    integer hs_toggles   = 0;
    reg     uart_q       = 1'b1;
    reg     hs_q         = 1'b0;

    // 阶段 11A-2：冷启动全程监听（SW[10]=1 下零 L3 误报、零假 voice_play、零 was_high_alarm）
    reg     cold_monitor_en    = 1'b1;
    reg     cold_fault_seen    = 1'b0;
    reg     cold_voice_seen    = 1'b0;
    reg     cold_was_high_seen = 1'b0;

    always @(posedge clk) begin
        uart_q <= uart_txd;
        if (uart_txd != uart_q) uart_toggles = uart_toggles + 1;
        hs_q <= vga_hs;
        if (vga_hs != hs_q) hs_toggles = hs_toggles + 1;
        if (!dut.rst && cold_monitor_en) begin
            if (dut.alarm_level == 4'd3)
                cold_fault_seen <= 1'b1;
            if (dut.voice_play)
                cold_voice_seen <= 1'b1;
            if (dut.u_alarm_ctrl.u_audio_sched.was_high_alarm)
                cold_was_high_seen <= 1'b1;
        end
    end

    sys_top #(
        .CLK_HZ                  (10000),
        .TH_QUARTER_CYCLES       (2),
        .TH_POWERUP_QUARTERS     (20),
        .TH_CONVERSION_QUARTERS  (20),
        .TH_BUS_TIMEOUT_QUARTERS (20),
        .ALS_HALF_PERIOD_LAST    (2),
        .SD_POWERUP_CYCLES       (8),
        .SD_INIT_HALF_DIV        (4),
        .SD_DATA_HALF_DIV        (2),
        .SCENE_DEBOUNCE_CYCLES   (8)
    ) dut (
        .CLK100MHZ (clk),
        .CPU_RESETN(arst_n),
        .SW        (sw),
        .BTN       (btn),
        .LED       (led),
        .AN        (an),
        .SEG       (seg),
        .OLED_CS   (oled_cs),
        .OLED_SDIN (oled_sdin),
        .OLED_SCLK (oled_sclk),
        .OLED_DC   (oled_dc),
        .OLED_RES  (oled_res),
        .HYGRO_SCL (hygro_scl),
        .HYGRO_SDA (hygro_sda),
        .ALS_CS    (als_cs),
        .ALS_SCLK  (als_sclk),
        .ALS_MISO  (als_miso),
        .VGA_R     (vga_r),
        .VGA_G     (vga_g),
        .VGA_B     (vga_b),
        .VGA_HS    (vga_hs),
        .VGA_VS    (vga_vs),
        .BUZZ      (buzz),
        .AUD_PWM   (aud_pwm),
        .AUD_SD    (aud_sd),
        .UART_TXD  (uart_txd),
        .SD_CD     (sd_cd),
        .SD_RESET  (sd_reset),
        .SD_SCK    (sd_sck),
        .SD_MOSI   (sd_mosi),
        .SD_MISO   (sd_miso),
        .SD_CS_N   (sd_cs_n),
        .ddr2_addr (ddr2_addr),
        .ddr2_ba   (ddr2_ba),
        .ddr2_cas_n(ddr2_cas_n),
        .ddr2_ck_n (ddr2_ck_n),
        .ddr2_ck_p (ddr2_ck_p),
        .ddr2_cke  (ddr2_cke),
        .ddr2_ras_n(ddr2_ras_n),
        .ddr2_we_n (ddr2_we_n),
        .ddr2_dq   (ddr2_dq),
        .ddr2_dqs_n(ddr2_dqs_n),
        .ddr2_dqs_p(ddr2_dqs_p),
        .ddr2_cs_n (ddr2_cs_n),
        .ddr2_dm   (ddr2_dm),
        .ddr2_odt  (ddr2_odt)
    );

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

    // 按一次实体按键（过 2-FF 同步 + 100 拍消抖）
    task press_key;
        input integer idx;
        begin
            btn[idx] = 1'b1;
            repeat (140) @(posedge clk);
            btn[idx] = 1'b0;
            repeat (140) @(posedge clk);
        end
    endtask

    integer i;

    initial begin
        $display("=====================================================");
        $display(" sys_tb : end-to-end sensors + 5-btn interval alarm");
        $display("=====================================================");

        #200;
        arst_n = 1'b1;
        repeat (10) @(posedge clk);
        check("rst released",            dut.rst == 1'b0);

        // 0) 阶段 11A-2：首个 tick_1hz 到来前即已完成自动首采就绪
        @(posedge dut.tick_1hz);
        check("early ready before 1st tick_1hz", dut.data_ok == 1'b1);
        check("early temp 25.3C",                dut.temp_x10 == 16'sd253);
        check("early humi 55.0%",                dut.humi_x10 == 16'd550);
        check("early lux 320lx",                 dut.lux == 16'd320);
        repeat (10) @(posedge clk);

        for (i = 1; i < 4; i = i + 1) begin
            @(posedge dut.tick_1hz);
            repeat (10) @(posedge clk);
        end

        cold_monitor_en = 1'b0;
        check("cold boot zero L3 fault",       cold_fault_seen == 1'b0);
        check("cold boot zero voice_play",     cold_voice_seen == 1'b0);
        check("cold boot zero was_high_alarm", cold_was_high_seen == 1'b0);

        // 关闭 SW[10] 以延续既有静音/开蜂鸣对比测试
        sw[10] = 1'b0;
        repeat (10) @(posedge clk);

        // 1) 默认安全区间 [18~30C, 35~75%, 80~650lx] 下，25.3C/55.0%/320lx 应为正常
        check("temp snapshot 25.3C",     dut.temp_x10 == 16'sd253);
        check("humi snapshot 55.0%",     dut.humi_x10 == 16'd550);
        check("lux snapshot 320lx",      dut.lux == 16'd320);
        check("data_ok high",            dut.data_ok == 1'b1);
        check("default range -> lvl 0",  dut.alarm_level == 4'd0);
        check("uart line toggles",       uart_toggles > 0);
        check("seg7 scanning active",    an != 8'hFF);
        check("720p VGA HS toggles",     hs_toggles > 0);
        check("no-card SD LED[15:9]==0", led[15:9] == 7'd0);

        // 2) 通过实体 5 按键进入界面 2 并把 T_MAX 从 30.0C 下调 6 步至 24.0C
        press_key(4); // BTNR -> Page 1 (DATA)
        press_key(0); // BTNC -> EDIT LOCK on slot 0 (T_MAX)
        for (i = 0; i < 6; i = i + 1)
            press_key(2); // BTND x6: 300 -> 240
        press_key(0); // BTNC -> exit edit
        check("T_MAX edited to 24.0C",   dut.cfg_t_max_x10 == 16'sd240);

        // 3) 下一采样拍 25.3C > 24.0C -> 触发超温报警 level 2 + alarm_detail[0]
        repeat (2) @(posedge dut.tick_1hz);
        repeat (10) @(posedge clk);
        check("over T_MAX -> level 2",   dut.alarm_level == 4'd2);
        check("over T_MAX -> detail[0]", dut.alarm_detail == 6'b000001);
        check("buzz quiet when SW10=0",  buzz == 1'b0);

        // 4) 拨上 SW[10]=1 开启蜂鸣器 -> ACTIVE_BUZZER=1 输出高电平
        sw[10] = 1'b1;
        repeat (20) @(posedge clk);
        check("SW10=1 -> LED[8]=1",      led[8] == 1'b1);
        check("SW10=1 -> buzz high",     buzz == 1'b1);

        // 5) 拨上 SW[11]=1 强制静音 -> 蜂鸣关闭
        sw[11] = 1'b1;
        repeat (20) @(posedge clk);
        check("SW11=1 -> buzz muted",    buzz == 1'b0 && led[8] == 1'b0);

        $display("=====================================================");
        if (errors == 0)
            $display("==== SYS TEST PASSED ====");
        else
            $display("==== SYS TEST FAILED : %0d error(s) ====", errors);
        $display("=====================================================");
        $finish;
    end

    initial begin
        #15_000_000;
        $display("==== SYS TEST TIMEOUT ====");
        $finish;
    end

endmodule

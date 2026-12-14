// ============================================================================
//  top/sys_tb.v —— 系统级联调仿真（真实传感器 + 5 按键调区间 + 区间报警 + 720p VGA）
// ============================================================================
`timescale 1ns / 1ps

module sys_tb;

    localparam integer FAN_COAST_CYCLES = 4;
    localparam integer SIM_CLK_HZ = 10_000;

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
    wire [1:0]  fan_drive; // {FAN_IN1, FAN_IN2}
    wire        humid_relay_n;
    wire        ws2812_din;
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
    reg [15:0] model_temp_raw = 16'd25937;
    reg [15:0] model_humi_raw = 16'd36045;
    hdc1080_model #(
        .BIT_NS        (80),
        .POWER_NS      (400),
        .CONVERSION_NS (400)
    ) u_hdc1080 (
        .scl                (hygro_scl),
        .sda                (hygro_sda),
        .temp_raw           (model_temp_raw),
        .humi_raw           (model_humi_raw),
        .nack_write_address (1'b0),
        .nack_humidity_read (1'b0)
    );

    // ADC081S021 SPI 从机模型：初始码值 124 -> 320 lux
    reg [7:0]  model_light_adc = 8'd124;
    reg [15:0] als_shift = 16'd0;
    reg        als_miso  = 1'b0;

    always @(negedge als_cs) begin
        als_shift = {3'b000, model_light_adc, 5'b00000};
        als_miso  = als_shift[15];
    end

    always @(negedge als_sclk) begin
        if (!als_cs) begin
            als_miso  <= als_shift[15];
            als_shift <= {als_shift[14:0], 1'b0};
        end
    end

    integer errors       = 0;
    integer strip_rises = 0;
    integer frame_start;
    integer strip_frames = 0;
    integer frame_bits = 0;
    time pulse_start;
    reg [23:0] pixel_bits, first_pixel, received_grb;
    wire [7:0] full_level = dut.STRIP_MAX;
    wire [7:0] half_level = (dut.STRIP_MAX + 1) / 2;
    wire [23:0] red_grb = {8'd0, full_level, 8'd0};
    wire [23:0] blue_grb = {16'd0, full_level};
    wire [23:0] green_grb = {full_level, 16'd0};
    wire [23:0] yellow_grb = {full_level, full_level, 8'd0};

    // Decode the actual package output, including every LED in a frame.
    // At the accelerated clock setting zero and one are high for 1 and 2 clocks.
    always @(posedge ws2812_din) begin
        if (dut.rst === 1'b0) begin
            strip_rises = strip_rises + 1;
            pulse_start = $time;
            @(negedge ws2812_din);
            case ($time - pulse_start)
                10: pixel_bits = {pixel_bits[22:0], 1'b0};
                20: pixel_bits = {pixel_bits[22:0], 1'b1};
                default: $fatal(1, "Invalid DIN pulse at %0t", pulse_start);
            endcase
            frame_bits = frame_bits + 1;
            if (frame_bits == 24)
                first_pixel = pixel_bits;
            else if ((frame_bits % 24 == 0) && first_pixel !== pixel_bits)
                $fatal(1, "Mixed strip frame %0d, pixel %0d", strip_frames, frame_bits / 24);
            if (frame_bits == 25 * 24) begin
                received_grb = first_pixel;
                strip_frames = strip_frames + 1;
                frame_bits = 0;
            end
        end
    end
    integer uart_toggles = 0;
    integer hs_toggles   = 0;
    reg     uart_q       = 1'b1;
    reg     hs_q         = 1'b0;

    // 阶段 11A-2：冷启动全程监听（SW[10]=1 下零 L3 误报、零假 voice_play、零 was_high_alarm）
    reg     cold_monitor_en    = 1'b1;
    reg     cold_fault_seen    = 1'b0;
    reg     cold_voice_seen    = 1'b0;
    reg     cold_was_high_seen = 1'b0;

    // Sample halfway through each clock period, after the registered outputs settle.
    reg [1:0] last_fan_drive = 2'b00;
    integer fan_idle_cycles = 0;
    integer reverse_to_forward_idle = -1;
    reg invalid_fan_drive_seen = 1'b0;
    always @(negedge clk) begin
        if (!dut.rst) begin
            case (fan_drive)
                2'b00: fan_idle_cycles <= fan_idle_cycles + 1;
                2'b10, 2'b01: begin
                    if ((last_fan_drive == 2'b01) && (fan_drive == 2'b10))
                        reverse_to_forward_idle <= fan_idle_cycles;
                    last_fan_drive <= fan_drive;
                    fan_idle_cycles <= 0;
                end
                default: invalid_fan_drive_seen <= 1'b1;
            endcase
        end
    end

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
        .CLK_HZ                  (SIM_CLK_HZ),
        .FAN_COAST_CYCLES         (FAN_COAST_CYCLES),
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
        .FAN_IN1   (fan_drive[1]),
        .FAN_IN2   (fan_drive[0]),
        .HUMID_RELAY_N (humid_relay_n),
        .WS2812_DIN (ws2812_din),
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
        input [511:0] name;
        input         cond;
        begin
            if (cond !== 1'b1) begin
                $display("  [FAIL] %0s", name);
                errors = errors + 1;
            end else begin
                $display("  [ ok ] %0s", name);
            end
        end
    endtask

    // Only accept a newly received complete frame. Two seconds allow either
    // phase of a dual alarm; one more frame interval accommodates in-flight data.
    task expect_strip;
        input [511:0] name;
        input [23:0] expected_grb;
        integer initial_frames, waited;
        begin
            initial_frames = strip_frames;
            waited = 0;
            while ((strip_frames == initial_frames || received_grb !== expected_grb) &&
                   waited < 3 * SIM_CLK_HZ) begin
                @(negedge clk);
                waited = waited + 1;
            end
            check(name, strip_frames != initial_frames && received_grb === expected_grb);
            if (received_grb !== expected_grb)
                $display("    DIN GRB actual %06h expected %06h", received_grb, expected_grb);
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

    // Exercise the real I2C-to-alarm path with the model's raw humidity reading.
    task set_humidity;
        input [15:0] raw;
        begin
            model_humi_raw = raw;
            repeat (3) @(posedge dut.tick_1hz);
            repeat (10) @(posedge clk);
        end
    endtask

    task wait_strip_update;
        begin
            repeat (3) @(posedge dut.tick_1hz);
            repeat (10) @(posedge clk);
        end
    endtask

    task set_light;
        input [7:0] adc_code;
        begin
            model_light_adc = adc_code;
            wait_strip_update;
        end
    endtask

    integer i;

    initial begin
        $display("=====================================================");
        $display(" sys_tb : end-to-end sensors + 5-btn interval alarm");
        $display("=====================================================");

        #200;
        check("reset releases relay",    humid_relay_n === 1'b1);
        check("reset holds strip DIN low", ws2812_din === 1'b0);
        arst_n = 1'b1;
        repeat (10) @(posedge clk);
        check("rst released",            dut.rst == 1'b0);
        check("fan idle after reset",     fan_drive === 2'b00);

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
        check("normal: LD0..LD8 dark",   led[8:0] === 9'h000);
        check("320 lx: feedback at half brightness", dut.u_ws2812.applied_level === half_level);
        expect_strip("320 lx: half white on DIN", {3{half_level}});
        check("normal AUTO releases relay", humid_relay_n === 1'b1);
        check("uart line toggles",       uart_toggles > 0);
        check("seg7 scanning active",    an != 8'hFF);
        check("720p VGA HS toggles",     hs_toggles > 0);
        check("no-card SD LED[15:9]==0", led[15:9] == 7'd0);

        // Each data bit starts with a rising edge, including zero-valued bits.
        // Count on the package output across two consecutive 1 Hz frames.
        @(posedge dut.tick_1hz);
        repeat (2) begin
            frame_start = strip_rises;
            @(posedge dut.tick_1hz);
            check("DIN: 25 pixels x 24 bits", (strip_rises - frame_start) == 600);
        end

        // Near the lower humidity limit (35%): LD0 indicates attention without
        // a source bit or an actuator command. Then restore the baseline.
        set_humidity(16'd25559); // 39% RH
        check("near limit: only LD0 on", led[8:0] === 9'h001);
        set_humidity(16'd36045);
        check("normal clears attention LED", led[8:0] === 9'h000);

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
        check("hot AUTO drives forward", fan_drive === 2'b10);
        check("hot: LD4 and level 2", led[8:0] === 9'h012);
        check("buzz quiet when SW10=0",  buzz == 1'b0);

        // 4) 拨上 SW[10]=1 开启蜂鸣器 -> ACTIVE_BUZZER=1 输出高电平
        sw[10] = 1'b1;
        repeat (20) @(posedge clk);
        check("SW10=1 -> LED[8]=1",      led[8] == 1'b1);
        check("LD8 preserves hot alarm LEDs", led[8:0] === 9'h112);
        check("SW10=1 -> buzz high",     buzz == 1'b1);

        // The hot alarm alternates 100 ms on / 100 ms off. LD8 must stay
        // illuminated during the first silent gap while the alarm is enabled.
        repeat (120) @(posedge dut.tick_1khz);
        @(negedge clk);
        check("LD8 holds between beeps", (buzz === 1'b0) && (led[8:0] === 9'h112));

        // 5) 拨上 SW[11]=1 强制静音 -> 蜂鸣关闭
        sw[11] = 1'b1;
        repeat (20) @(posedge clk);
        check("SW11=1 -> buzz muted",    buzz == 1'b0 && led[8] == 1'b0);
        check("mute preserves hot alarm LEDs", led[8:0] === 9'h012);

        // Keep the high-temperature alarm active. Use the CONFIG menu to exercise
        // both manual directions with the automatic master off, then return to AUTO.
        press_key(4); // DATA -> CONFIG, cursor at the master switch
        press_key(0); // disable automatic control
        check("master off stops AUTO fan", fan_drive === 2'b00);
        press_key(2);
        press_key(2); // cursor at FAN
        press_key(0);
        check("manual fan forward", fan_drive === 2'b10);
        press_key(0);
        check("manual fan off", fan_drive === 2'b00);
        press_key(0);
        check("manual fan reverse", fan_drive === 2'b01);
        press_key(1);
        press_key(1); // cursor at the master switch
        press_key(0); // enable automatic control again
        check("manual reverse holds", fan_drive === 2'b01);
        press_key(2);
        press_key(2);
        press_key(0); // reverse -> AUTO, temperature still above T_MAX
        check("return to AUTO drives forward", fan_drive === 2'b10);
        check("full coast before reversal", reverse_to_forward_idle >= FAN_COAST_CYCLES);
        check("only valid H-bridge states", !invalid_fan_drive_seen);

        set_humidity(16'd16384); // 25% RH
        check("dry AUTO energizes relay", (dut.alarm_detail[3] === 1'b1) && (humid_relay_n === 1'b0));
        check("hot/dry: LD4, LD5 and loads", (led[8:0] === 9'h032) &&
              (fan_drive === 2'b10) && (humid_relay_n === 1'b0));
        set_humidity(16'd57344); // 87.5% RH
        check("wet AUTO releases relay", (dut.alarm_detail[2] === 1'b1) && (humid_relay_n === 1'b1));
        check("hot/wet: LD4, LD5 and fan", (led[8:0] === 9'h032) &&
              (fan_drive === 2'b10) && (humid_relay_n === 1'b1));
        set_humidity(16'd36045); // restore 55% RH
        check("normal AUTO stays released", (dut.alarm_detail[3:2] === 2'b00) && (humid_relay_n === 1'b1));
        press_key(2); // CONFIG: FAN -> HUMID
        press_key(0); // AUTO -> ON
        check("manual ON energizes relay", humid_relay_n === 1'b0);
        press_key(0); // ON -> OFF
        check("manual OFF releases relay", humid_relay_n === 1'b1);
        set_humidity(16'd16384);
        check("dry manual OFF stays released", (dut.alarm_detail[3] === 1'b1) && (humid_relay_n === 1'b1));
        press_key(0); // OFF -> AUTO
        check("dry AUTO resumes relay", humid_relay_n === 1'b0);

        // Change the card-detect pin while the hot/dry alarm is still active.
        // 100 simulated clocks debounce card insertion. No SPI card responds.
        sd_cd = 1'b0;
        repeat (120) @(posedge clk);
        check("card detect: LD9 + alarm LEDs", led === 16'h0232);
        sd_cd = 1'b1;
        repeat (10) @(posedge clk);
        check("card removed: alarm LEDs hold", led === 16'h0032);

        // The real SPI and I2C sensor models cross the programmed thresholds.
        set_light(8'd255);
        check("657 lx: high light with hot/dry alarms", dut.lux === 16'd657 &&
              dut.alarm_detail === 6'b011001);
        expect_strip("hot + dry + bright: red", red_grb);
        expect_strip("hot + dry + bright: yellow", yellow_grb);
        expect_strip("hot + dry + bright: red again", red_grb);
        check("alternation leaves fan/relay on", fan_drive === 2'b10 && humid_relay_n === 1'b0);
        press_key(1);
        press_key(1); // CONFIG: HUMID -> FAN -> LIGHT
        press_key(0); // AUTO -> ON despite the alarms
        expect_strip("manual ON overrides alarms with full white", {3{full_level}});
        press_key(0); // ON -> OFF
        set_light(8'd15);
        expect_strip("manual OFF overrides alarms in the dark", 24'd0);
        model_temp_raw = 16'd23744; // 19.8 C, below the edited T_MAX = 24.0 C
        set_humidity(16'd36045);
        press_key(0); // OFF -> AUTO; only low light is outside the limits
        check("39 lx: only low light is active", dut.lux === 16'd39 && dut.alarm_detail === 6'b100000);
        expect_strip("39 lx: full white", {3{full_level}});
        set_light(8'd222); // 572 lux is inside the menu range [80,650]
        expect_strip("572 lx: normal half white", {3{half_level}});
        set_light(8'd255);
        expect_strip("657 lx: bright, all pixels black", 24'd0);

        // Display, alarms and strip must use the same live VGA limit.
        press_key(3); // CONFIG -> DATA
        press_key(0); // edit T_MAX
        repeat (4) press_key(4); // T_MAX -> T_MIN -> H_MAX -> H_MIN -> L_MAX
        press_key(1); // L_MAX: 650 -> 660 lux
        check("edited high light limit is 660 lx", dut.cfg_l_max === 16'd660);
        expect_strip("same 657 lx: half white after limit edit", {3{half_level}});
        press_key(2); // L_MAX: 660 -> 650 lux
        expect_strip("same 657 lx: black after restoring limit", 24'd0);
        press_key(0); // leave edit mode

        // TEST switches inject one source at a time. SW11 remains muted.
        sw[9:0] = 10'd0;
        sw[9:7] = 3'b111; // all sensors online
        sw[6]   = 1'b1;   // low light
        sw[13]  = 1'b1;   // enter TEST
        repeat (2) @(posedge dut.tick_1hz);
        repeat (10) @(posedge clk);
        check("dark: LD6 and level 2", led[8:0] === 9'h042);
        check("dark alone: fan and relay idle", (fan_drive === 2'b00) && (humid_relay_n === 1'b1));
        expect_strip("TEST dark: full white", {3{full_level}});
        sw[2] = 1'b1;
        expect_strip("cold overrides dark: blue", blue_grb);
        sw[2] = 1'b0;
        sw[3] = 1'b1;
        expect_strip("wet overrides dark: green", green_grb);
        sw[3] = 1'b0;
        sw[4] = 1'b1;
        expect_strip("dry overrides dark: yellow", yellow_grb);
        sw[4] = 1'b0;
        sw[1] = 1'b1;
        expect_strip("hot overrides dark: red", red_grb);
        sw[9] = 1'b0; // light sensor offline, low-light stimulus still asserted
        repeat (2) @(posedge dut.tick_1hz);
        expect_strip("lux offline with hot alarm: red", red_grb);
        sw[1] = 1'b0;
        repeat (2) @(posedge dut.tick_1hz);
        repeat (10) @(posedge clk);
        check("offline: LD7 and level 3", led[8:0] === 9'h083);
        expect_strip("lux offline without alarms: black", 24'd0);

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

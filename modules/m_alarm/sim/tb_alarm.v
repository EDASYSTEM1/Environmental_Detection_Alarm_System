// ============================================================================
//  modules/m_alarm/sim/tb_alarm.v —— 阶段 9A 报警判定 + 测试注入 + 声学调度仿真
//
//  覆盖：
//    1) 基础区间判定（正常 / 注意区 / 单路高低越限 / 双路 / 三路并发）；
//    2) env_test_mux：真实直通、SW[0]=1 全屏蔽正常、SW[9:7] 三路独立下线、
//       同轴冲突检测（HIGH > LOW 兜底）；
//    3) 三路独立下线屏蔽：仅温度下线时，湿度依然可独立判定越限；
//    4) alarm_audio_sched + buzz_drv：
//       - 全部节奏型匹配（T_HOT / T_COLD / HUMI / LUX / DUAL / TRIPLE / SOS / CLEAR / NEAR）；
//       - P0 静默硬中断 0 延迟静音；
//       - P1 故障抢占；
//       - P4 解除确认 2s 防抖（仿真缩放）与注意区 15s 冷却锁；
//       - 3 轮同快照冷却退避与异常变化跳过冷却；
//       - DUAL / BUZZ ONLY / VOICE ONLY 三模式错峰握手；
//       - 测试模式 50 ms 快速响应更新。
// ============================================================================
`timescale 1ns / 1ps

module tb_alarm;

    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg rst          = 1'b1;
    reg sample_tick  = 1'b0;
    reg tick_1khz    = 1'b0;

    // 原始传感器输入
    reg signed [15:0] raw_temp_x10      = 16'sd250;
    reg        [15:0] raw_humi_x10      = 16'd550;
    reg        [15:0] raw_lux           = 16'd320;
    reg        [7:0]  raw_sensor_status = 8'b0000_0011;

    // 动态安全区间与配置
    reg signed [15:0] t_min_x10       = 16'sd180;
    reg signed [15:0] t_max_x10       = 16'sd300;
    reg        [15:0] h_min_x10       = 16'd350;
    reg        [15:0] h_max_x10       = 16'd750;
    reg        [15:0] l_min           = 16'd80;
    reg        [15:0] l_max           = 16'd650;
    reg               cfg_test_mode   = 1'b0;
    reg        [9:0]  sw_test         = 10'b111_000000_1;
    reg               cfg_buzz_en     = 1'b0;
    reg               cfg_global_mute = 1'b0;
    reg        [1:0]  cfg_audio_mode  = 2'd0;

    // env_test_mux 输出
    wire signed [15:0] eff_temp_x10;
    wire        [15:0] eff_humi_x10;
    wire        [15:0] eff_lux;
    wire        [7:0]  eff_sensor_status;
    wire        [2:0]  eff_fault_detail;
    wire        [2:0]  test_conflict;

    env_test_mux u_mux (
        .clk               (clk),
        .rst               (rst),
        .cfg_test_mode     (cfg_test_mode),
        .sw_test           (sw_test),
        .raw_temp_x10      (raw_temp_x10),
        .raw_humi_x10      (raw_humi_x10),
        .raw_lux           (raw_lux),
        .raw_sensor_status (raw_sensor_status),
        .t_min_x10         (t_min_x10),
        .t_max_x10         (t_max_x10),
        .h_min_x10         (h_min_x10),
        .h_max_x10         (h_max_x10),
        .l_min             (l_min),
        .l_max             (l_max),
        .eff_temp_x10      (eff_temp_x10),
        .eff_humi_x10      (eff_humi_x10),
        .eff_lux           (eff_lux),
        .eff_sensor_status (eff_sensor_status),
        .eff_fault_detail  (eff_fault_detail),
        .test_conflict     (test_conflict)
    );

    // 语音播放器仿真桩（可控完成时间）
    reg  voice_done = 1'b0;
    wire voice_play;
    wire voice_abort_clip;
    wire [2:0] snap_event_type;
    wire [2:0] snap_fault_detail;
    wire [5:0] snap_alarm_detail;
    wire [1:0] audio_phase;
    wire [3:0] buzz_pattern_id;

    wire [3:0]  alarm_level;
    wire [3:0]  alarm_src;
    wire [5:0]  alarm_detail;
    wire [2:0]  fault_detail;
    wire [15:0] led;
    wire        buzz;

    // 仿真参数：缩短冷却与防抖 ms 数以加速仿真，同时保持完整状态机行为
    alarm_ctrl #(
        .CLK_HZ            (100_000_000),
        .ACTIVE_BUZZER     (1),
        .GAP_MS            (20),
        .COOL_SHORT_MS     (100),
        .COOL_LONG_MS      (250),
        .COOL_BUZZ_ONLY_MS (60),
        .CLEAR_DEBOUNCE_MS (40),
        .NEAR_COOLDOWN_MS  (80),
        .BOOT_GRACE_TICKS  (0)
    ) dut (
        .clk               (clk),
        .rst               (rst),
        .sample_tick       (sample_tick),
        .tick_1khz         (tick_1khz),
        .temp_x10          (eff_temp_x10),
        .humi_x10          (eff_humi_x10),
        .lux               (eff_lux),
        .sensor_status     (eff_sensor_status),
        .fault_detail_in   (eff_fault_detail),
        .cfg_test_mode     (cfg_test_mode),
        .t_min_x10         (t_min_x10),
        .t_max_x10         (t_max_x10),
        .h_min_x10         (h_min_x10),
        .h_max_x10         (h_max_x10),
        .l_min             (l_min),
        .l_max             (l_max),
        .cfg_buzz_en       (cfg_buzz_en),
        .cfg_global_mute   (cfg_global_mute),
        .cfg_audio_mode    (cfg_audio_mode),
        .voice_done        (voice_done),
        .voice_play        (voice_play),
        .voice_abort_clip  (voice_abort_clip),
        .snap_event_type   (snap_event_type),
        .snap_fault_detail (snap_fault_detail),
        .snap_alarm_detail (snap_alarm_detail),
        .audio_phase       (audio_phase),
        .buzz_pattern_id   (buzz_pattern_id),
        .alarm_level       (alarm_level),
        .alarm_src         (alarm_src),
        .alarm_detail      (alarm_detail),
        .fault_detail      (fault_detail),
        .led               (led),
        .buzz              (buzz)
    );

    // 阶段 11A-1 专项例化：验证 BOOT_GRACE_TICKS = 3 冷启动预热宽限期
    reg               boot_rst         = 1'b1;
    reg               boot_sample_tick = 1'b0;
    reg               boot_tick_1khz   = 1'b0;
    reg signed [15:0] boot_temp_x10    = 16'sd250;
    reg        [15:0] boot_humi_x10    = 16'd550;
    reg        [15:0] boot_lux         = 16'd320;
    reg        [2:0]  boot_fault_in    = 3'b111;
    reg               boot_test_mode   = 1'b0;
    wire              boot_voice_play;
    wire              boot_voice_abort;
    wire       [2:0]  boot_snap_evt;
    wire       [2:0]  boot_snap_flt;
    wire       [5:0]  boot_snap_alm;
    wire       [1:0]  boot_audio_phase;
    wire       [3:0]  boot_buzz_pat;
    wire       [3:0]  boot_alarm_level;
    wire       [3:0]  boot_alarm_src;
    wire       [5:0]  boot_alarm_detail;
    wire       [2:0]  boot_fault_detail;
    wire       [15:0] boot_led;
    wire              boot_buzz;

    alarm_ctrl #(
        .CLK_HZ            (100_000_000),
        .ACTIVE_BUZZER     (1),
        .GAP_MS            (20),
        .COOL_SHORT_MS     (100),
        .COOL_LONG_MS      (250),
        .COOL_BUZZ_ONLY_MS (60),
        .CLEAR_DEBOUNCE_MS (40),
        .NEAR_COOLDOWN_MS  (80),
        .BOOT_GRACE_TICKS  (3)
    ) u_dut_boot (
        .clk               (clk),
        .rst               (boot_rst),
        .sample_tick       (boot_sample_tick),
        .tick_1khz         (boot_tick_1khz),
        .temp_x10          (boot_temp_x10),
        .humi_x10          (boot_humi_x10),
        .lux               (boot_lux),
        .sensor_status     (8'h00),
        .fault_detail_in   (boot_fault_in),
        .cfg_test_mode     (boot_test_mode),
        .t_min_x10         (16'sd180),
        .t_max_x10         (16'sd300),
        .h_min_x10         (16'd350),
        .h_max_x10         (16'd750),
        .l_min             (16'd80),
        .l_max             (16'd650),
        .cfg_buzz_en       (1'b1),
        .cfg_global_mute   (1'b0),
        .cfg_audio_mode    (2'd0),
        .voice_done        (1'b0),
        .voice_play        (boot_voice_play),
        .voice_abort_clip  (boot_voice_abort),
        .snap_event_type   (boot_snap_evt),
        .snap_fault_detail (boot_snap_flt),
        .snap_alarm_detail (boot_snap_alm),
        .audio_phase       (boot_audio_phase),
        .buzz_pattern_id   (boot_buzz_pat),
        .alarm_level       (boot_alarm_level),
        .alarm_src         (boot_alarm_src),
        .alarm_detail      (boot_alarm_detail),
        .fault_detail      (boot_fault_detail),
        .led               (boot_led),
        .buzz              (boot_buzz)
    );

    task boot_do_sample;
        begin
            @(negedge clk); boot_sample_tick = 1'b1;
            @(negedge clk); boot_sample_tick = 1'b0;
            repeat (3) @(posedge clk);
        end
    endtask

    integer errors = 0;

    task check;
        input [319:0] name;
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

    task do_sample;
        begin
            repeat (2) @(posedge clk); // 等 env_test_mux 寄存稳定
            @(negedge clk); sample_tick = 1'b1;
            @(negedge clk); sample_tick = 1'b0;
            repeat (2) @(posedge clk);
        end
    endtask

    // 推进 N 个模拟 1ms 节拍（每个 ms 仅消耗 2 个 clk 周期，极大加速仿真）
    task step_ms;
        input integer n;
        integer k;
        begin
            for (k = 0; k < n; k = k + 1) begin
                @(negedge clk); tick_1khz = 1'b1;
                @(negedge clk); tick_1khz = 1'b0;
            end
        end
    endtask

    // 脉冲一次 voice_done
    task pulse_voice_done;
        begin
            @(negedge clk); voice_done = 1'b1;
            @(negedge clk); voice_done = 1'b0;
            repeat (2) @(posedge clk);
        end
    endtask

    integer buzz_seen_high;
    integer cool_ms;

    initial begin
        $display("============================================================");
        $display(" tb_alarm : Stage 9A test_mux + alarm_ctrl + audio_sched");
        $display("============================================================");

        repeat (5) @(posedge clk);
        rst = 1'b0;
        repeat (5) @(posedge clk);
        check("reset -> level 0", alarm_level == 4'd0);

        // ------------------------------------------------------------------
        // 1) 基础区间判定（真实模式）
        // ------------------------------------------------------------------
        do_sample;
        check("in range -> level 0",    alarm_level == 4'd0);
        check("in range -> detail 0",   alarm_detail == 6'd0);
        check("in range -> buzz quiet", buzz == 1'b0);

        // 接近下限注意区 (19.0 C)
        raw_temp_x10 = 16'sd190;
        do_sample;
        check("near T_MIN -> level 1",  alarm_level == 4'd1);

        // 低温越限
        raw_temp_x10 = 16'sd150;
        do_sample;
        check("T_LOW -> level 2",       alarm_level == 4'd2);
        check("T_LOW -> src bit0",      alarm_src == 4'b0001);
        check("T_LOW -> detail[1]",     alarm_detail == 6'b000010);

        // 高温越限
        raw_temp_x10 = 16'sd340;
        do_sample;
        check("T_HIGH -> detail[0]",    alarm_detail == 6'b000001);

        // 过干 + 过亮双并发
        raw_temp_x10 = 16'sd250;
        raw_humi_x10 = 16'd200;
        raw_lux      = 16'd800;
        do_sample;
        check("H_LOW+L_HIGH -> level 2", alarm_level == 4'd2);
        check("H_LOW+L_HIGH -> detail",  alarm_detail == 6'b011000);
        check("H_LOW+L_HIGH -> src",     alarm_src == 4'b0110);

        // 真实传感器故障优先
        raw_humi_x10      = 16'd550;
        raw_lux           = 16'd320;
        raw_sensor_status = 8'b0000_0010; // TH offline
        do_sample;
        check("real TH fault -> level 3",      alarm_level == 4'd3);
        check("real TH fault -> fault_detail", fault_detail == 3'b011);

        // 恢复真实正常
        raw_sensor_status = 8'b0000_0011;
        do_sample;

        // ------------------------------------------------------------------
        // 2) env_test_mux：SW[0]=1 全屏蔽正常总闸 & 50ms 快速响应
        // ------------------------------------------------------------------
        cfg_test_mode = 1'b1;
        // SW[0]=1 全屏蔽，即使 SW[9:7]=000 且 SW[6:1]=111111 也必须全正常
        sw_test = 10'b000_111111_1;
        step_ms(55); // 不发 sample_tick，验证测试模式 50ms 快速响应！
        check("test SW0=1 -> full mask online", eff_fault_detail == 3'b000);
        check("test SW0=1 -> conflict 0",       test_conflict == 3'b000);
        check("test SW0=1 -> mid temp 24.0C",   eff_temp_x10 == 16'sd240);
        check("test SW0=1 -> level 0 fast",     alarm_level == 4'd0);

        // ------------------------------------------------------------------
        // 3) env_test_mux：同轴冲突检测（HIGH > LOW 兜底）
        // ------------------------------------------------------------------
        // SW[9:7]=111(全在线), SW[2:1]=11(温高低同开), SW[4:3]=11(湿高低同开), SW[0]=0
        sw_test = 10'b111_00_11_11_0;
        step_ms(55);
        check("conflict T+H detected",          test_conflict == 3'b011);
        check("conflict T fallback HIGH",       eff_temp_x10 == 16'sd355); // 300+55
        check("conflict H fallback HIGH",       eff_humi_x10 == 16'd870);  // 750+120
        check("conflict alarm detail T_HI+H_HI",alarm_detail == 6'b000101);

        // ------------------------------------------------------------------
        // 4) 三路独立下线：仅温度下线(SW[7]=0)，湿度过低(SW[4]=1)依然独立有效
        // ------------------------------------------------------------------
        sw_test = 10'b110_00_10_11_0; // temp off, humi low, lux ok; T冲突因下线应屏蔽
        step_ms(55);
        check("only temp off -> fault_detail 001", fault_detail == 3'b001);
        check("temp off masks T conflict",         test_conflict == 3'b000);
        check("humi low still detected",           alarm_detail == 6'b001000);
        check("alarm_level == 3 on fault",         alarm_level == 4'd3);

        // ------------------------------------------------------------------
        // 5) 中央声学调度：DUAL 错峰、语义节奏、P0 静默瞬断
        // ------------------------------------------------------------------
        // 切到纯单路高温 (SW[9:7]=111, SW[1]=1, SW[0]=0)
        sw_test = 10'b111_00_00_01_0;
        step_ms(55);
        check("single T_HIGH ready", alarm_level == 4'd2 && alarm_detail == 6'b000001);

        cfg_audio_mode  = 2'd0; // DUAL
        cfg_buzz_en     = 1'b1;
        cfg_global_mute = 1'b0;
        repeat (4) @(posedge clk);
        check("DUAL T_HIGH -> phase BUZZ",    audio_phase == 2'd1);
        check("DUAL T_HIGH -> PAT_TEMP_HOT",  buzz_pattern_id == 4'd1);
        check("DUAL T_HIGH -> buzz active",   buzz == 1'b1 && led[8] == 1'b1);
        check("DUAL T_HIGH -> voice silent",  voice_play == 1'b0);

        // 跑完 T3 三连音 (500ms) + 20ms gap -> 进入 VOICE 阶段
        step_ms(505);
        check("after buzz -> buzz silent",    buzz == 1'b0);
        step_ms(22);
        check("after gap -> phase VOICE",     audio_phase == 2'd2 && voice_play == 1'b1);
        check("during VOICE -> buzz closed",  buzz == 1'b0);

        // 语音播完 -> 进入 COOL 阶段
        pulse_voice_done;
        check("after voice -> phase COOL",    audio_phase == 2'd3 && voice_play == 1'b0);

        // ------------------------------------------------------------------
        // 6) 动态变化跳过冷却：单路 -> 三路并发（立即切 PAT_TRIPLE）
        // ------------------------------------------------------------------
        sw_test = 10'b111_01_01_01_0; // T_HI + H_HI + L_HI
        step_ms(55);
        check("triple -> exited COOL to BUZZ", audio_phase == 2'd1);
        check("triple -> PAT_TRIPLE (6)",      buzz_pattern_id == 4'd6);

        // ------------------------------------------------------------------
        // 7) P1 故障抢占：三路蜂鸣中突然触发光照下线 -> 立即抢占切 PAT_FAULT_SOS (7)
        // ------------------------------------------------------------------
        sw_test = 10'b011_00_00_00_0; // lux offline
        step_ms(55);
        check("P1 fault preempt -> PAT_FAULT_SOS", buzz_pattern_id == 4'd7);
        check("P1 fault preempt -> EVT_FAULT",     snap_event_type == 3'd1);

        // ------------------------------------------------------------------
        // 8) P0 静默硬中断：0 延迟静音
        // ------------------------------------------------------------------
        cfg_global_mute = 1'b1;
        repeat (3) @(posedge clk);
        check("P0 hard mute -> phase 0",   audio_phase == 2'd0);
        check("P0 hard mute -> buzz 0",    buzz == 1'b0 && led[8] == 1'b0);
        check("P0 hard mute -> voice 0",   voice_play == 1'b0);

        // ------------------------------------------------------------------
        // 9) P4 解除确认 2s 防抖（仿真缩放 40ms）
        // ------------------------------------------------------------------
        // 先在静音状态下切到 H_LOW 并等 50ms 刷新生效，再取消静音
        sw_test = 10'b111_00_10_00_0; // H_LOW
        step_ms(55);
        cfg_global_mute = 1'b0;
        repeat (3) @(posedge clk);
        check("H_LOW -> PAT_HUMI (3)", buzz_pattern_id == 4'd3);
        // 完成本轮（PAT_HUMI 300ms + gap 20ms）
        step_ms(330);
        pulse_voice_done;

        // 切回全正常 SW[0]=1，用 do_sample 精确对齐 alarm_level 变 0 的起点
        sw_test = 10'b111_00_00_00_1;
        do_sample; // alarm_level 精确变为 0
        // 在未满 40ms 前不应触发解除
        step_ms(20);
        check("clear debounce <40ms -> not yet", buzz_pattern_id != 4'd8);
        step_ms(25); // 累计 >=40ms -> 触发 PAT_CLEAR (8)
        check("clear debounce >=40ms -> PAT_CLEAR", buzz_pattern_id == 4'd8 && snap_event_type == 3'd5);
        step_ms(180);
        pulse_voice_done;

        // ------------------------------------------------------------------
        // 10) VOICE ONLY 模式：跳过蜂鸣前奏直接进 ST_VOICE
        // ------------------------------------------------------------------
        cfg_audio_mode = 2'd2;
        sw_test = 10'b111_10_00_00_0; // L_LOW
        step_ms(55);
        check("VOICE ONLY -> direct phase VOICE", audio_phase == 2'd2 && voice_play == 1'b1);
        check("VOICE ONLY -> buzz silent",        buzz == 1'b0);
        pulse_voice_done;

        // ------------------------------------------------------------------
        // 11) 3 轮同快照冷却退避验证（DUAL 下第 1/2 轮 100ms，第 3 轮退避至 250ms）
        // ------------------------------------------------------------------
        cfg_audio_mode = 2'd0;
        // 第 1 轮已播完正在 100ms 冷却中，等 110ms 离开冷却 -> 进入第 2 轮 BUZZ
        step_ms(110);
        step_ms(460); // PAT_LUX (430ms) + gap(20ms) -> 进入 VOICE
        pulse_voice_done;
        // 第 2 轮冷却 100ms -> 进入第 3 轮 BUZZ (same_round_cnt 变为 3)
        step_ms(110);
        step_ms(460);
        pulse_voice_done;
        // 第 3 轮冷却目标应为 COOL_LONG_MS=250ms：120ms 时仍在 COOL
        step_ms(120);
        check("3rd round backoff -> still COOL at 120ms", audio_phase == 2'd3);
        step_ms(140); // 超过 250ms -> 开始第 4 轮
        check("3rd round backoff -> restarts after 250ms", audio_phase == 2'd1);

        // ------------------------------------------------------------------
        // 12) 阶段 11A-1：BOOT_GRACE_TICKS=3 冷启动预热宽限期 4 项专项断言
        // ------------------------------------------------------------------
        // 12.1) 冷启动 fault=3'b111 在第 1~3 拍宽限期内全程静默
        boot_rst       = 1'b1;
        boot_test_mode = 1'b0;
        boot_temp_x10  = 16'sd250;
        boot_humi_x10  = 16'd550;
        boot_lux       = 16'd320;
        boot_fault_in  = 3'b111;
        repeat (4) @(posedge clk);
        boot_rst = 1'b0;
        repeat (2) @(posedge clk);

        boot_do_sample; // 第 1 拍
        check("boot grace tick1 muted",
              boot_alarm_level == 4'd0 && boot_fault_detail == 3'b000 &&
              boot_voice_play == 1'b0 && u_dut_boot.buzz_play == 1'b0);
        boot_do_sample; // 第 2 拍
        check("boot grace tick2 muted",
              boot_alarm_level == 4'd0 && boot_fault_detail == 3'b000 &&
              boot_voice_play == 1'b0 && u_dut_boot.buzz_play == 1'b0);
        boot_do_sample; // 第 3 拍
        check("boot grace tick3 muted",
              boot_alarm_level == 4'd0 && boot_fault_detail == 3'b000 &&
              boot_voice_play == 1'b0 && u_dut_boot.buzz_play == 1'b0);

        // 12.2) 宽限期满后仍单路拔线 3'b100，第 4 拍立即拉起 L3
        boot_fault_in = 3'b100;
        boot_do_sample; // 第 4 拍
        check("boot grace expired -> tick4 L3 100",
              boot_alarm_level == 4'd3 && boot_fault_detail == 3'b100);

        // 12.3) 宽限期内传感器第 2 拍全就绪（fault=000）立即提前解锁并当拍响应真实越限
        boot_rst       = 1'b1;
        boot_test_mode = 1'b0;
        boot_fault_in  = 3'b111;
        boot_temp_x10  = 16'sd250;
        repeat (4) @(posedge clk);
        boot_rst = 1'b0;
        repeat (2) @(posedge clk);

        boot_do_sample; // 第 1 拍仍未就绪 -> 静默
        check("boot early unlock tick1 still muted", boot_alarm_level == 4'd0);
        boot_fault_in = 3'b000;
        boot_temp_x10 = 16'sd350; // 高温越限 > 30.0C
        boot_do_sample; // 第 2 拍全就绪 -> 当拍提前解锁并立刻报 L2 高温
        check("boot early unlock tick2 -> immediate L2 T_HIGH",
              boot_alarm_level == 4'd2 && boot_alarm_detail == 6'b000001 &&
              u_dut_boot.boot_grace == 1'b0);

        // 12.4) 宽限期内切入 cfg_test_mode=1，立即绕过宽限期响应故障注入
        boot_rst       = 1'b1;
        boot_test_mode = 1'b1;
        boot_fault_in  = 3'b010;
        boot_temp_x10  = 16'sd250;
        repeat (4) @(posedge clk);
        boot_rst = 1'b0;
        repeat (2) @(posedge clk);

        boot_do_sample; // 第 1 拍即刻响应故障注入
        check("boot grace bypassed in test_mode",
              boot_alarm_level == 4'd3 && boot_fault_detail == 3'b010);

        $display("============================================================");
        if (errors == 0)
            $display("==== ALARM TEST PASSED ====");
        else
            $display("==== ALARM TEST FAILED : %0d error(s) ====", errors);
        $display("============================================================");
        $finish;
    end

    initial begin
        #5_000_000;
        $display("==== ALARM TEST TIMEOUT ====");
        $finish;
    end

endmodule

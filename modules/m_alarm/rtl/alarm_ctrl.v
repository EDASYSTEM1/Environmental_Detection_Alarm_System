// ============================================================================
//  modules/m_alarm/rtl/alarm_ctrl.v —— 区间报警判定 + 中央声学调度 + LED 驱动
//
//  阶段 9A 升级：
//    1) 清理闲置 sw[15:0] / btn[4:0] 旧端口；
//    2) 新增 fault_detail_in[2:0]（{ls_fault, humi_fault, temp_fault}）支持三路独立下线屏蔽；
//    3) 测试模式（cfg_test_mode=1）下 50 ms 快速响应更新，无需苦等 1 Hz sample_tick；
//    4) 例化 alarm_audio_sched + 语义节拍 buzz_drv，并输出语音握手与诊断态供 9B/9C 使用；
//    5) 保持 led[8] = buzz_active（兼容既有协议与 EQ 指示）。
// ============================================================================
`default_nettype none

module alarm_ctrl #(
    parameter integer CLK_HZ            = 100_000_000,
    parameter integer ACTIVE_BUZZER     = 0,
    parameter integer GAP_MS            = 200,
    parameter integer COOL_SHORT_MS     = 2500,
    parameter integer COOL_LONG_MS      = 5000,
    parameter integer COOL_BUZZ_ONLY_MS = 1200,
    parameter integer CLEAR_DEBOUNCE_MS = 2000,
    parameter integer NEAR_COOLDOWN_MS  = 15000,
    parameter integer BOOT_GRACE_TICKS  = 3     // 上电冷启动预热宽限拍数（1 Hz 节拍，默认 3 秒）
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               sample_tick,       // 1 Hz
    input  wire               tick_1khz,         // 1 kHz (1 ms)
    input  wire signed [15:0] temp_x10,
    input  wire        [15:0] humi_x10,
    input  wire        [15:0] lux,
    input  wire        [7:0]  sensor_status,     // 快照汇总状态（兼容参考）
    input  wire        [2:0]  fault_detail_in,   // {ls_fault, humi_fault, temp_fault}
    input  wire               cfg_test_mode,     // 1 = 测试模式 50 ms 快速更新
    // 动态安全区间与音频控制（来自 vga_ui_fsm）
    input  wire signed [15:0] t_min_x10,
    input  wire signed [15:0] t_max_x10,
    input  wire        [15:0] h_min_x10,
    input  wire        [15:0] h_max_x10,
    input  wire        [15:0] l_min,
    input  wire        [15:0] l_max,
    input  wire               cfg_buzz_en,
    input  wire               cfg_global_mute,
    input  wire        [1:0]  cfg_audio_mode,    // 0=DUAL, 1=BUZZ ONLY, 2=VOICE ONLY
    // 语音播放器握手（9B 接入）
    input  wire               voice_done,
    output wire               voice_play,
    output wire               voice_abort_clip,
    output wire        [2:0]  snap_event_type,
    output wire        [2:0]  snap_fault_detail,
    output wire        [5:0]  snap_alarm_detail,
    // 诊断输出（供 04 TEST 监控页）
    output wire        [1:0]  audio_phase,
    output wire        [3:0]  buzz_pattern_id,
    // 报警与执行输出
    output reg         [3:0]  alarm_level,       // 0 正常 / 1 注意 / 2 警告 / 3 严重
    output reg         [3:0]  alarm_src,         // {故障, 光照, 湿度, 温度}
    output reg         [5:0]  alarm_detail,      // {l_low, l_high, h_low, h_high, t_low, t_high}
    output reg         [2:0]  fault_detail,      // {ls_fault, humi_fault, temp_fault}
    output reg         [15:0] led,
    output wire               buzz               // 外部蜂鸣器（JD7 / H2）
);

    // ---------------- 三路独立传感器可用性 ----------------
    wire temp_fault = fault_detail_in[0];
    wire humi_fault = fault_detail_in[1];
    wire lux_fault  = fault_detail_in[2];
    wire fault      = temp_fault || humi_fault || lux_fault;

    // ---------------- 三路安全区间 [MIN, MAX] 越限判定（独立故障屏蔽）----------------
    wire t_high = !temp_fault && (temp_x10 > t_max_x10);
    wire t_low  = !temp_fault && (temp_x10 < t_min_x10);
    wire h_high = !humi_fault && (humi_x10 > h_max_x10);
    wire h_low  = !humi_fault && (humi_x10 < h_min_x10);
    wire l_high = !lux_fault  && (lux      > l_max);
    wire l_low  = !lux_fault  && (lux      < l_min);

    wire temp_bad = t_high || t_low;
    wire humi_bad = h_high || h_low;
    wire lux_bad  = l_high || l_low;

    // ---------------- 注意区（安全区间内距边界 2.0 C / 5.0 % / 20 lx，防无符号下溢）----------------
    wire t_near = !temp_fault &&
                  ((temp_x10 > (t_max_x10 - 16'sd20)) || (temp_x10 < (t_min_x10 + 16'sd20)));
    wire h_near = !humi_fault &&
                  (((humi_x10 + 16'd50) > h_max_x10) || (humi_x10 < (h_min_x10 + 16'd50)));
    wire l_near = !lux_fault &&
                  (((lux + 16'd20) > l_max) || (lux < (l_min + 16'd20)));
    wire near_limit = t_near || h_near || l_near;

    // ---------------- 测试模式 50 ms 快速更新节拍 ----------------
    reg [5:0] test_ms_cnt;
    reg       test_fast_tick;

    always @(posedge clk) begin
        if (rst || !cfg_test_mode) begin
            test_ms_cnt    <= 6'd0;
            test_fast_tick <= 1'b0;
        end else begin
            test_fast_tick <= 1'b0;
            if (tick_1khz) begin
                if (test_ms_cnt >= 6'd49) begin
                    test_ms_cnt    <= 6'd0;
                    test_fast_tick <= 1'b1;
                end else begin
                    test_ms_cnt <= test_ms_cnt + 6'd1;
                end
            end
        end
    end

    wire eval_tick = sample_tick || (cfg_test_mode && test_fast_tick);

    // ---------------- 上电冷启动预热宽限期（阶段 11A-1）----------------
    reg       boot_grace;
    reg [3:0] boot_cnt;

    // ---------------- 报警等级 / 来源 / 细分标志 ----------------
    always @(posedge clk) begin
        if (rst) begin
            boot_grace   <= (BOOT_GRACE_TICKS > 0) ? 1'b1 : 1'b0;
            boot_cnt     <= 4'd0;
            alarm_level  <= 4'd0;
            alarm_src    <= 4'd0;
            alarm_detail <= 6'd0;
            fault_detail <= 3'd0;
        end else if (eval_tick) begin
            if (boot_grace && !cfg_test_mode && fault) begin
                // 宽限期静默抑制：不置位故障等级与声学调度
                alarm_level  <= 4'd0;
                alarm_src    <= 4'd0;
                alarm_detail <= 6'd0;
                fault_detail <= 3'd0;
                if (sample_tick) begin
                    if (boot_cnt + 4'd1 >= BOOT_GRACE_TICKS[3:0])
                        boot_grace <= 1'b0;
                    else
                        boot_cnt <= boot_cnt + 4'd1;
                end
            end else begin
                // 全就绪提前解锁（非测试模式下全部传感器在线）
                if (boot_grace && !cfg_test_mode && !fault) begin
                    boot_grace <= 1'b0;
                    boot_cnt   <= 4'd0;
                end
                alarm_src    <= {fault, lux_bad, humi_bad, temp_bad};
                alarm_detail <= {l_low, l_high, h_low, h_high, t_low, t_high};
                fault_detail <= fault_detail_in;
                if (fault)
                    alarm_level <= 4'd3;
                else if (temp_bad || humi_bad || lux_bad)
                    alarm_level <= 4'd2;
                else if (near_limit)
                    alarm_level <= 4'd1;
                else
                    alarm_level <= 4'd0;
            end
        end
    end

    // ---------------- 中央多并发声学调度 + 语义节拍蜂鸣器 ----------------
    wire buzz_play;
    wire buzz_done;
    wire buzz_active;

    alarm_audio_sched #(
        .GAP_MS            (GAP_MS),
        .COOL_SHORT_MS     (COOL_SHORT_MS),
        .COOL_LONG_MS      (COOL_LONG_MS),
        .COOL_BUZZ_ONLY_MS (COOL_BUZZ_ONLY_MS),
        .CLEAR_DEBOUNCE_MS (CLEAR_DEBOUNCE_MS),
        .NEAR_COOLDOWN_MS  (NEAR_COOLDOWN_MS)
    ) u_audio_sched (
        .clk               (clk),
        .rst               (rst),
        .tick_1khz         (tick_1khz),
        .alarm_level       (alarm_level),
        .alarm_detail      (alarm_detail),
        .fault_detail      (fault_detail),
        .cfg_buzz_en       (cfg_buzz_en),
        .cfg_global_mute   (cfg_global_mute),
        .cfg_audio_mode    (cfg_audio_mode),
        .buzz_done         (buzz_done),
        .buzz_play         (buzz_play),
        .buzz_pattern_id   (buzz_pattern_id),
        .voice_done        (voice_done),
        .voice_play        (voice_play),
        .voice_abort_clip  (voice_abort_clip),
        .snap_event_type   (snap_event_type),
        .snap_fault_detail (snap_fault_detail),
        .snap_alarm_detail (snap_alarm_detail),
        .audio_phase       (audio_phase)
    );

    buzz_drv #(
        .CLK_HZ        (CLK_HZ),
        .TONE_HZ       (2000),
        .ACTIVE_BUZZER (ACTIVE_BUZZER)
    ) u_buzz_drv (
        .clk         (clk),
        .rst         (rst),
        .tick_1khz   (tick_1khz),
        .play_en     (buzz_play),
        .pattern_id  (buzz_pattern_id),
        .done        (buzz_done),
        .buzz_active (buzz_active),
        .buzz        (buzz)
    );

    // ---------------- LED（保持原位映射：LED[8] = buzz_active）----------------
    // sensor_status 端口保留以便外围接口一致
    wire unused_status = ^sensor_status;

    always @(*) begin
        led = {7'b0, buzz_active, alarm_src, alarm_level};
    end

endmodule

`default_nettype wire

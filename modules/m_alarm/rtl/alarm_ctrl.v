// ============================================================================
//  modules/m_alarm/rtl/alarm_ctrl.v —— 区间报警判定 + 蜂鸣/LED 驱动
//
//  阶段 2 升级：
//    1) 支持三路安全区间 [t_min_x10, t_max_x10] / [h_min_x10, h_max_x10] / [l_min, l_max]；
//    2) 对外保持 alarm_level[3:0] / alarm_src[3:0] / led[15:0] / buzz 语义 100% 兼容
//       OLED、数码管与串口上报，同时新增 alarm_detail[5:0] = {l_low,l_high,h_low,h_high,t_low,t_high}；
//    3) 蜂鸣门控采用最后操作生效的 cfg_buzz_en 与 cfg_global_mute（与 SW[10]/SW[11] 联动）。
// ============================================================================
`default_nettype none

module alarm_ctrl #(
    parameter integer CLK_HZ        = 100_000_000,
    parameter integer ACTIVE_BUZZER = 0        // 0 = 无源蜂鸣器(方波) / 1 = 有源(电平)
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               sample_tick,     // 1 Hz
    input  wire signed [15:0] temp_x10,
    input  wire        [15:0] humi_x10,
    input  wire        [15:0] lux,
    input  wire        [7:0]  sensor_status,   // 快照汇总状态
    input  wire        [15:0] sw,              // 保留端口（与原协议对齐）
    input  wire        [4:0]  btn,             // 保留端口（已消抖）
    // 动态安全区间与音频控制（来自 vga_ui_fsm）
    input  wire signed [15:0] t_min_x10,
    input  wire signed [15:0] t_max_x10,
    input  wire        [15:0] h_min_x10,
    input  wire        [15:0] h_max_x10,
    input  wire        [15:0] l_min,
    input  wire        [15:0] l_max,
    input  wire               cfg_buzz_en,
    input  wire               cfg_global_mute,

    output reg         [3:0]  alarm_level,     // 0 正常 / 1 注意 / 2 警告 / 3 严重
    output reg         [3:0]  alarm_src,       // {故障, 光照, 湿度, 温度}
    output reg         [5:0]  alarm_detail,    // {l_low, l_high, h_low, h_high, t_low, t_high}
    output reg         [15:0] led,
    output wire               buzz             // 到 Pmod JD（保持本工程引脚）
);

    // ---------------- 传感器可用性 ----------------
    wire th_fault = (sensor_status[0] == 1'b0) || (sensor_status[2] == 1'b1);
    wire ls_fault = (sensor_status[1] == 1'b0) || (sensor_status[3] == 1'b1);
    wire fault    = th_fault || ls_fault;

    // ---------------- 三路安全区间 [MIN, MAX] 越限判定 ----------------
    wire t_high = !th_fault && (temp_x10 > t_max_x10);
    wire t_low  = !th_fault && (temp_x10 < t_min_x10);
    wire h_high = !th_fault && (humi_x10 > h_max_x10);
    wire h_low  = !th_fault && (humi_x10 < h_min_x10);
    wire l_high = !ls_fault && (lux      > l_max);
    wire l_low  = !ls_fault && (lux      < l_min);

    wire temp_bad = t_high || t_low;
    wire humi_bad = h_high || h_low;
    wire lux_bad  = l_high || l_low;

    // ---------------- 注意区（安全区间内距边界 2.0 C / 5.0 % / 20 lx，防无符号下溢）----------------
    wire t_near = !th_fault &&
                  ((temp_x10 > (t_max_x10 - 16'sd20)) || (temp_x10 < (t_min_x10 + 16'sd20)));
    wire h_near = !th_fault &&
                  (((humi_x10 + 16'd50) > h_max_x10) || (humi_x10 < (h_min_x10 + 16'd50)));
    wire l_near = !ls_fault &&
                  (((lux + 16'd20) > l_max) || (lux < (l_min + 16'd20)));
    wire near_limit = t_near || h_near || l_near;

    // ---------------- 报警等级 / 来源 / 细分标志（1 Hz 更新）----------------
    always @(posedge clk) begin
        if (rst) begin
            alarm_level  <= 4'd0;
            alarm_src    <= 4'd0;
            alarm_detail <= 6'd0;
        end else if (sample_tick) begin
            alarm_src    <= {fault, lux_bad, humi_bad, temp_bad};
            alarm_detail <= fault ? 6'd0 : {l_low, l_high, h_low, h_high, t_low, t_high};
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

    // ---------------- 蜂鸣器门控（遵循最后操作生效的 cfg_buzz_en / cfg_global_mute）----------------
    wire buzz_gate = (alarm_level >= 4'd2) && cfg_buzz_en && !cfg_global_mute;

    buzz_drv #(
        .CLK_HZ        (CLK_HZ),
        .TONE_HZ       (2000),
        .ACTIVE_BUZZER (ACTIVE_BUZZER)
    ) u_buzz_drv (
        .clk  (clk),
        .rst  (rst),
        .req  (buzz_gate),
        .buzz (buzz)
    );

    // ---------------- LED（保持原位映射不变）----------------
    always @(*) begin
        led = {7'b0, buzz_gate, alarm_src, alarm_level};
    end

endmodule

`default_nettype wire

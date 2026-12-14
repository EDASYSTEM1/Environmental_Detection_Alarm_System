// ============================================================================
//  common/env_test_mux.v —— 全局硬拨码测试注入与同轴冲突检测
//
//  阶段 9A 新增：
//    - cfg_test_mode == 0：真实传感器直通；
//    - cfg_test_mode == 1 && sw_test[0] == 1：全屏蔽正常总闸（屏蔽 SW[9:1]，输出安全中点）；
//    - cfg_test_mode == 1 && sw_test[0] == 0：启用 SW[9:7] 三路独立下线与 SW[6:1] 越限注入，
//      并检测同通道高低同开冲突（冲突时采用 HIGH > LOW 兜底，拉起 test_conflict 供 04 TEST 告警）。
// ============================================================================
`default_nettype none

module env_test_mux (
    input  wire               clk,
    input  wire               rst,
    input  wire               cfg_test_mode,
    input  wire        [9:0]  sw_test,           // SW[9:0]
    // 真实传感器快照
    input  wire signed [15:0] raw_temp_x10,
    input  wire        [15:0] raw_humi_x10,
    input  wire        [15:0] raw_lux,
    input  wire        [7:0]  raw_sensor_status,
    // 当前动态安全区间
    input  wire signed [15:0] t_min_x10,
    input  wire signed [15:0] t_max_x10,
    input  wire        [15:0] h_min_x10,
    input  wire        [15:0] h_max_x10,
    input  wire        [15:0] l_min,
    input  wire        [15:0] l_max,
    // 生效输出（驱动全局下游模块）
    output reg  signed [15:0] eff_temp_x10,
    output reg         [15:0] eff_humi_x10,
    output reg         [15:0] eff_lux,
    output reg         [7:0]  eff_sensor_status,
    output reg         [2:0]  eff_fault_detail,  // {ls_fault, humi_fault, temp_fault}
    output reg         [2:0]  test_conflict      // {l_conflict, h_conflict, t_conflict}
);

    // 真实模式故障解包（HDC1080 温湿同片）
    wire th_fault_real = (raw_sensor_status[0] == 1'b0) || (raw_sensor_status[2] == 1'b1);
    wire ls_fault_real = (raw_sensor_status[1] == 1'b0) || (raw_sensor_status[3] == 1'b1);

    // 安全区间中点（扩展 1 位防加法溢出）
    wire signed [16:0] t_sum = {t_min_x10[15], t_min_x10} + {t_max_x10[15], t_max_x10};
    wire signed [15:0] t_mid = t_sum[16:1];

    wire        [16:0] h_sum = {1'b0, h_min_x10} + {1'b0, h_max_x10};
    wire        [15:0] h_mid = h_sum[16:1];

    wire        [16:0] l_sum = {1'b0, l_min} + {1'b0, l_max};
    wire        [15:0] l_mid = l_sum[16:1];

    // 越限合成值（自动适配当前可调安全区间并钳位）
    wire signed [16:0] t_hi_raw = {t_max_x10[15], t_max_x10} + 17'sd55;
    wire signed [15:0] t_hi_val = (t_hi_raw > 17'sd500) ? 16'sd500 : t_hi_raw[15:0];

    wire signed [16:0] t_lo_raw = {t_min_x10[15], t_min_x10} - 17'sd55;
    wire signed [15:0] t_lo_val = (t_lo_raw < -17'sd50) ? -16'sd50 : t_lo_raw[15:0];

    wire        [16:0] h_hi_raw = {1'b0, h_max_x10} + 17'd120;
    wire        [15:0] h_hi_val = (h_hi_raw > 17'd950) ? 16'd950 : h_hi_raw[15:0];
    wire        [15:0] h_lo_val = (h_min_x10 > 16'd220) ? (h_min_x10 - 16'd120) : 16'd100;

    wire        [16:0] l_hi_raw = {1'b0, l_max} + 17'd150;
    wire        [15:0] l_hi_val = (l_hi_raw > 17'd950) ? 16'd950 : l_hi_raw[15:0];
    wire        [15:0] l_lo_val = {1'b0, l_min[15:1]};

    // 测试模式下的独立下线与冲突判定（仅 sw_test[0] == 0 时生效）
    wire temp_off = !sw_test[7];
    wire humi_off = !sw_test[8];
    wire lux_off  = !sw_test[9];

    wire t_conflict_w = !temp_off && sw_test[1] && sw_test[2];
    wire h_conflict_w = !humi_off && sw_test[3] && sw_test[4];
    wire l_conflict_w = !lux_off  && sw_test[5] && sw_test[6];

    always @(posedge clk) begin
        if (rst) begin
            eff_temp_x10      <= 16'sd250;
            eff_humi_x10      <= 16'd500;
            eff_lux           <= 16'd300;
            eff_sensor_status <= 8'b0000_0011;
            eff_fault_detail  <= 3'b000;
            test_conflict     <= 3'b000;
        end else if (!cfg_test_mode) begin
            // 1. 真实模式：100% 直通
            eff_temp_x10      <= raw_temp_x10;
            eff_humi_x10      <= raw_humi_x10;
            eff_lux           <= raw_lux;
            eff_sensor_status <= raw_sensor_status;
            eff_fault_detail  <= {ls_fault_real, th_fault_real, th_fault_real};
            test_conflict     <= 3'b000;
        end else if (sw_test[0]) begin
            // 2. 测试模式 + 全屏蔽正常总闸（SW[0] == 1）
            eff_temp_x10      <= t_mid;
            eff_humi_x10      <= h_mid;
            eff_lux           <= l_mid;
            eff_sensor_status <= 8'b0000_0011;
            eff_fault_detail  <= 3'b000;
            test_conflict     <= 3'b000;
        end else begin
            // 3. 测试模式 + 特殊情况注入（SW[0] == 0）
            eff_fault_detail  <= {lux_off, humi_off, temp_off};
            eff_sensor_status <= {4'd0, lux_off, (temp_off || humi_off), !lux_off, !(temp_off || humi_off)};
            test_conflict     <= {l_conflict_w, h_conflict_w, t_conflict_w};

            // 温度（冲突时 HIGH > LOW）
            if (sw_test[1])
                eff_temp_x10 <= t_hi_val;
            else if (sw_test[2])
                eff_temp_x10 <= t_lo_val;
            else
                eff_temp_x10 <= t_mid;

            // 湿度（冲突时 HIGH > LOW）
            if (sw_test[3])
                eff_humi_x10 <= h_hi_val;
            else if (sw_test[4])
                eff_humi_x10 <= h_lo_val;
            else
                eff_humi_x10 <= h_mid;

            // 光照（冲突时 HIGH > LOW）
            if (sw_test[5])
                eff_lux <= l_hi_val;
            else if (sw_test[6])
                eff_lux <= l_lo_val;
            else
                eff_lux <= l_mid;
        end
    end

endmodule

`default_nettype wire

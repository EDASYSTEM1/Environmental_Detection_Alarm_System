// ============================================================================
//  modules/m_disp_vga/rtl/ctrl/vga_actuator_ctrl.v
//  片内执行器视觉联动状态机（LED 补光灯 / 散热风扇 / 加湿器，无外部 IO 引脚）
//
//  严格对齐定稿 HTML 的 evaluateSystem()，全部采用移位加减整数运算（零除法、零 DSP）。
//  reason 编码：
//    LED  : 0=STANDBY, 1=MANUAL_ON, 2=AUTO_LOW_LUX, 3=AUTO_OVER_LUX_OFF, 4=DISABLED
//    FAN  : 0=STANDBY, 1=MANUAL_ON, 2=AUTO_HOT_WET, 3=AUTO_COOLING, 4=AUTO_DEHUMIDIFY, 5=DISABLED
//    HUMID: 0=STANDBY, 1=MANUAL_ON, 2=AUTO_DRY_AIR, 3=AUTO_WET_LOCK, 4=DISABLED
// ============================================================================
`default_nettype none

module vga_actuator_ctrl (
    input  wire               clk,
    input  wire               rst,
    input  wire signed [15:0] temp_x10,
    input  wire        [15:0] humi_x10,
    input  wire        [15:0] lux,
    input  wire signed [15:0] t_max_x10,
    input  wire        [15:0] h_min_x10,
    input  wire        [15:0] l_min,
    input  wire        [5:0]  alarm_detail,      // {l_low, l_high, h_low, h_high, t_low, t_high}
    input  wire        [2:0]  fault_detail,      // {lux_fault, humi_fault, temp_fault}
    input  wire               auto_react_master,
    input  wire        [1:0]  led_mode,          // 0=AUTO, 1=ON, 2=OFF
    input  wire        [1:0]  fan_mode,          // 0=AUTO, 1=ON, 2=OFF
    input  wire        [1:0]  humid_mode,        // 0=AUTO, 1=ON, 2=OFF

    output reg                led_on,
    output reg         [6:0]  led_pct,           // 0..100
    output reg         [2:0]  led_reason,
    output reg                fan_on,
    output reg         [11:0] fan_rpm,           // 0..3200
    output reg         [2:0]  fan_reason,
    output reg                humid_on,
    output reg         [6:0]  humid_lvl,         // 0..100
    output reg         [2:0]  humid_reason
);

    localparam [1:0] MODE_AUTO = 2'd0,
                     MODE_ON   = 2'd1,
                     MODE_OFF  = 2'd2;

    wire t_high = !fault_detail[0] && alarm_detail[0];
    wire h_high = !fault_detail[1] && alarm_detail[2];
    wire h_low  = !fault_detail[1] && alarm_detail[3];
    wire l_high = !fault_detail[2] && alarm_detail[4];
    wire l_low  = !fault_detail[2] && alarm_detail[5];

    // ---- 比例联动无除法计算 ----
    // LED: 45 + (l_min - lux) * 11 / 16 (≈ 0.6875 ≈ 0.7)，钳位 [45, 100]
    wire [15:0] l_def   = (l_min > lux) ? (l_min - lux) : 16'd0;
    wire [19:0] l_mul11 = {1'b0, l_def, 3'b0} + {3'b0, l_def, 1'b0} + {4'b0, l_def};
    wire [15:0] led_calc = 16'd45 + l_mul11[19:4];
    wire [6:0]  led_auto_pct = (led_calc > 16'd100) ? 7'd100 : led_calc[6:0];

    // FAN: 1600 + (temp_x10 - t_max_x10) * 14，钳位 3200
    wire signed [15:0] t_over_s = (temp_x10 > t_max_x10) ? (temp_x10 - t_max_x10) : 16'sd0;
    wire        [15:0] t_over   = t_over_s[15:0];
    wire        [19:0] t_mul14  = {t_over, 4'b0} - {2'b0, t_over, 1'b0};
    wire        [19:0] fan_calc = 20'd1600 + t_mul14;
    wire        [11:0] fan_auto_rpm = (fan_calc > 20'd3200) ? 12'd3200 : fan_calc[11:0];

    // HUMID: 55 + (h_min_x10 - humi_x10) * 11 / 32 (≈ 0.34375 ≈ 0.35)，钳位 [55, 100]
    wire [15:0] h_def    = (h_min_x10 > humi_x10) ? (h_min_x10 - humi_x10) : 16'd0;
    wire [19:0] h_mul11  = {1'b0, h_def, 3'b0} + {3'b0, h_def, 1'b0} + {4'b0, h_def};
    wire [15:0] hum_calc = 16'd55 + {1'b0, h_mul11[19:5]};
    wire [6:0]  hum_auto_lvl = (hum_calc > 16'd100) ? 7'd100 : hum_calc[6:0];

    always @(posedge clk) begin
        if (rst) begin
            led_on       <= 1'b0;
            led_pct      <= 7'd0;
            led_reason   <= 3'd0;
            fan_on       <= 1'b0;
            fan_rpm      <= 12'd0;
            fan_reason   <= 3'd0;
            humid_on     <= 1'b0;
            humid_lvl    <= 7'd0;
            humid_reason <= 3'd0;
        end else begin
            // ---------------- LED 补光灯 ----------------
            case (led_mode)
                MODE_ON: begin
                    led_on     <= 1'b1;
                    led_pct    <= 7'd100;
                    led_reason <= 3'd1; // MANUAL FORCE ON
                end
                MODE_OFF: begin
                    led_on     <= 1'b0;
                    led_pct    <= 7'd0;
                    led_reason <= 3'd4; // DISABLED
                end
                default: begin // MODE_AUTO
                    if (auto_react_master && l_low) begin
                        led_on     <= 1'b1;
                        led_pct    <= led_auto_pct;
                        led_reason <= 3'd2; // AUTO LOW LUX
                    end else if (auto_react_master && l_high) begin
                        led_on     <= 1'b0;
                        led_pct    <= 7'd0;
                        led_reason <= 3'd3; // AUTO OVER-LUX OFF
                    end else begin
                        led_on     <= 1'b0;
                        led_pct    <= 7'd0;
                        led_reason <= 3'd0; // STANDBY
                    end
                end
            endcase

            // ---------------- 散热风扇 ----------------
            case (fan_mode)
                MODE_ON: begin
                    fan_on     <= 1'b1;
                    fan_rpm    <= 12'd2600;
                    fan_reason <= 3'd1; // MANUAL FORCE ON
                end
                MODE_OFF: begin
                    fan_on     <= 1'b0;
                    fan_rpm    <= 12'd0;
                    fan_reason <= 3'd5; // DISABLED
                end
                default: begin // MODE_AUTO
                    if (auto_react_master && t_high && h_high) begin
                        fan_on     <= 1'b1;
                        fan_rpm    <= 12'd3200;
                        fan_reason <= 3'd2; // AUTO HOT & WET
                    end else if (auto_react_master && t_high) begin
                        fan_on     <= 1'b1;
                        fan_rpm    <= fan_auto_rpm;
                        fan_reason <= 3'd3; // AUTO COOLING
                    end else if (auto_react_master && h_high) begin
                        fan_on     <= 1'b1;
                        fan_rpm    <= 12'd2000;
                        fan_reason <= 3'd4; // AUTO DEHUMIDIFY
                    end else begin
                        fan_on     <= 1'b0;
                        fan_rpm    <= 12'd0;
                        fan_reason <= 3'd0; // STANDBY
                    end
                end
            endcase

            // ---------------- 加湿器 ----------------
            case (humid_mode)
                MODE_ON: begin
                    humid_on     <= 1'b1;
                    humid_lvl    <= 7'd100;
                    humid_reason <= 3'd1; // MANUAL FORCE ON
                end
                MODE_OFF: begin
                    humid_on     <= 1'b0;
                    humid_lvl    <= 7'd0;
                    humid_reason <= 3'd4; // DISABLED
                end
                default: begin // MODE_AUTO
                    if (auto_react_master && h_low) begin
                        humid_on     <= 1'b1;
                        humid_lvl    <= hum_auto_lvl;
                        humid_reason <= 3'd2; // AUTO DRY AIR
                    end else if (auto_react_master && h_high) begin
                        humid_on     <= 1'b0;
                        humid_lvl    <= 7'd0;
                        humid_reason <= 3'd3; // AUTO WET LOCK
                    end else begin
                        humid_on     <= 1'b0;
                        humid_lvl    <= 7'd0;
                        humid_reason <= 3'd0; // STANDBY
                    end
                end
            endcase
        end
    end

endmodule

`default_nettype wire

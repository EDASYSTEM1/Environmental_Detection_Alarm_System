// ============================================================================
//  modules/m_disp_vga/sim/tb_vga_actuator_ctrl.v
//  片内执行器联动状态机（LED 补光 / 散热风扇 / 加湿器）单元测试
// ============================================================================
`timescale 1ns / 1ps

module tb_vga_actuator_ctrl;

    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg               rst               = 1'b1;
    reg signed [15:0] temp_x10          = 16'sd250;
    reg        [15:0] humi_x10          = 16'd550;
    reg         [7:0] strip_level       = 8'd0;
    reg signed [15:0] t_max_x10         = 16'sd300;
    reg        [15:0] h_min_x10         = 16'd350;
    reg        [5:0]  alarm_detail      = 6'd0;
    reg        [2:0]  fault_detail      = 3'b000;
    reg               auto_react_master = 1'b1;
    reg        [1:0]  led_mode          = 2'd0;
    reg        [1:0]  fan_mode          = 2'd0;
    reg        [1:0]  humid_mode        = 2'd0;

    wire        led_on;
    wire [6:0]  led_pct;
    wire [2:0]  led_reason;
    wire        fan_on;
    wire [11:0] fan_rpm;
    wire [2:0]  fan_reason;
    wire        humid_on;
    wire [6:0]  humid_lvl;
    wire [2:0]  humid_reason;

    vga_actuator_ctrl dut (
        .clk               (clk),
        .rst               (rst),
        .temp_x10          (temp_x10),
        .humi_x10          (humi_x10),
        .strip_level       (strip_level),
        .t_max_x10         (t_max_x10),
        .h_min_x10         (h_min_x10),
        .alarm_detail      (alarm_detail),
        .fault_detail      (fault_detail),
        .auto_react_master (auto_react_master),
        .led_mode          (led_mode),
        .fan_mode          (fan_mode),
        .humid_mode        (humid_mode),
        .led_on            (led_on),
        .led_pct           (led_pct),
        .led_reason        (led_reason),
        .fan_on            (fan_on),
        .fan_rpm           (fan_rpm),
        .fan_reason        (fan_reason),
        .humid_on          (humid_on),
        .humid_lvl         (humid_lvl),
        .humid_reason      (humid_reason)
    );

    integer errors = 0;
    integer level, pct_errors, expected_pct;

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

    initial begin
        $display("=====================================================");
        $display(" tb_vga_actuator_ctrl : LED / FAN / HUMID state logic");
        $display("=====================================================");

        repeat (4) @(posedge clk);
        rst = 1'b0;
        repeat (2) @(posedge clk);

        // 1) 舒适区间：全部待机
        check("normal all standby", !led_on && !fan_on && !humid_on);

        // 帧反馈为 48/96，界面应显示 50%。
        strip_level  = 8'd48;
        repeat (2) @(posedge clk);
        check("normal light displays half", led_on && (led_pct == 7'd50) && (led_reason == 3'd5));
        alarm_detail = 6'b100000;
        strip_level  = 8'd96;
        repeat (2) @(posedge clk);
        check("low light displays full", led_on && (led_pct == 7'd100) && (led_reason == 3'd2));
        alarm_detail = 6'b010000;
        strip_level  = 8'd0;
        repeat (2) @(posedge clk);
        check("high light displays off", !led_on && (led_pct == 7'd0) && (led_reason == 3'd3));

        pct_errors = 0;
        for (level = 0; level < 256; level = level + 1) begin
            @(negedge clk);
            strip_level = level[7:0];
            expected_pct = (level >= 96) ? 100 : (level * 100 + 48) / 96;
            @(posedge clk); #1;
            if (led_pct !== expected_pct[6:0]) pct_errors = pct_errors + 1;
        end
        check("all 256 brightness percentages", pct_errors == 0);

        // 3) 过热 (t_high=1, temp=35.0C, t_max=30.0C -> 1600 + 50*14 = 2300 RPM)
        temp_x10     = 16'sd350;
        alarm_detail = 6'b000001;
        repeat (2) @(posedge clk);
        check("hot -> FAN 2300 RPM",   fan_on && (fan_rpm == 12'd2300) && (fan_reason == 3'd3));

        // 4) 高温+高湿 -> 3200 RPM
        alarm_detail = 6'b000101;
        repeat (2) @(posedge clk);
        check("hot+wet -> FAN 3200",   fan_on && (fan_rpm == 12'd3200) && (fan_reason == 3'd2));

        // 5) 过干 (h_low=1, humi=15.0%, h_min=35.0% -> 55 + 200*11/32 = 100 clamped)
        humi_x10     = 16'd150;
        alarm_detail = 6'b001000;
        repeat (2) @(posedge clk);
        check("dry -> HUMID 100%",     humid_on && (humid_lvl == 7'd100) && (humid_reason == 3'd2));

        // 6) 三路全离线 -> AUTO 全部退回待机
        fault_detail = 3'b111;
        strip_level  = 8'd0;
        repeat (2) @(posedge clk);
        check("all fault -> AUTO standby", !led_on && !fan_on && !humid_on);

        // 6b) 仅光照离线时，温湿度报警仍驱动灯带和独立执行器。
        alarm_detail = 6'b101001; // l_low + h_low + t_high
        fault_detail = 3'b100;    // only lux offline
        strip_level  = 8'd96;
        repeat (2) @(posedge clk);
        check("lux fault: T/H alarm active", led_on && led_reason == 3'd6 && fan_on && humid_on);
        fault_detail = 3'b000;

        // 7) 总闸关闭 (MANUAL 模式)：AUTO 不动，但手动 ON 强制生效
        auto_react_master = 1'b0;
        alarm_detail      = 6'b101001;
        strip_level       = 8'd0;
        repeat (2) @(posedge clk);
        check("master off -> AUTO off", !led_on && !fan_on && !humid_on);

        led_mode   = 2'd1; // MANUAL ON
        strip_level = 8'd96;
        fan_mode   = 2'd1;
        humid_mode = 2'd2; // MANUAL OFF
        repeat (2) @(posedge clk);
        check("manual ON/OFF works",   led_on && (led_pct == 7'd100) &&
                                       fan_on && (fan_rpm == 12'd2600) &&
                                       !humid_on && (humid_reason == 3'd4));

        $display("=====================================================");
        if (errors == 0)
            $display("==== VGA_ACTUATOR TEST PASSED ====");
        else
            $display("==== VGA_ACTUATOR TEST FAILED : %0d error(s) ====", errors);
        $display("=====================================================");
        $finish;
    end

endmodule

// ============================================================================
//  modules/m_alarm/sim/tb_alarm.v —— 区间报警判定单元仿真
// ============================================================================
`timescale 1ns / 1ps

module tb_alarm;

    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg rst          = 1'b1;
    reg sample_tick  = 1'b0;

    reg signed [15:0] temp_x10        = 16'sd250;
    reg        [15:0] humi_x10        = 16'd550;
    reg        [15:0] lux             = 16'd320;
    reg        [7:0]  sensor_status   = 8'b0000_0011;
    reg        [15:0] sw              = 16'h0000;
    reg        [4:0]  btn             = 5'b00000;

    reg signed [15:0] t_min_x10       = 16'sd180;
    reg signed [15:0] t_max_x10       = 16'sd300;
    reg        [15:0] h_min_x10       = 16'd350;
    reg        [15:0] h_max_x10       = 16'd750;
    reg        [15:0] l_min           = 16'd80;
    reg        [15:0] l_max           = 16'd650;
    reg               cfg_buzz_en     = 1'b0;
    reg               cfg_global_mute = 1'b0;

    wire [3:0]  alarm_level;
    wire [3:0]  alarm_src;
    wire [5:0]  alarm_detail;
    wire [15:0] led;
    wire        buzz;

    alarm_ctrl dut (
        .clk             (clk),
        .rst             (rst),
        .sample_tick     (sample_tick),
        .temp_x10        (temp_x10),
        .humi_x10        (humi_x10),
        .lux             (lux),
        .sensor_status   (sensor_status),
        .sw              (sw),
        .btn             (btn),
        .t_min_x10       (t_min_x10),
        .t_max_x10       (t_max_x10),
        .h_min_x10       (h_min_x10),
        .h_max_x10       (h_max_x10),
        .l_min           (l_min),
        .l_max           (l_max),
        .cfg_buzz_en     (cfg_buzz_en),
        .cfg_global_mute (cfg_global_mute),
        .alarm_level     (alarm_level),
        .alarm_src       (alarm_src),
        .alarm_detail    (alarm_detail),
        .led             (led),
        .buzz            (buzz)
    );

    integer errors       = 0;
    integer buzz_toggles = 0;
    reg     buzz_q       = 1'b0;

    always @(posedge clk) begin
        buzz_q <= buzz;
        if (buzz != buzz_q) buzz_toggles = buzz_toggles + 1;
    end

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

    task do_tick;
        begin
            @(negedge clk); sample_tick = 1'b1;
            @(negedge clk); sample_tick = 1'b0;
            @(negedge clk);
        end
    endtask

    initial begin
        $display("=====================================================");
        $display(" tb_alarm : [MIN, MAX] interval alarm verification");
        $display("=====================================================");

        repeat (5) @(posedge clk);
        rst = 1'b0;
        repeat (5) @(posedge clk);
        check("reset -> level 0", alarm_level == 4'd0);

        // 1) 区间舒适 (25.0 C / 55.0 % / 320 lx)
        do_tick;
        check("in range -> level 0",      alarm_level == 4'd0);
        check("in range -> detail 0",     alarm_detail == 6'd0);
        check("in range -> buzz quiet",   buzz == 1'b0);

        // 2) 接近下限注意区 (19.0 C 距 18.0 C < 2.0 C)
        temp_x10 = 16'sd190;
        do_tick;
        check("near T_MIN -> level 1",    alarm_level == 4'd1);

        // 3) 低温越限 (15.0 C < 18.0 C -> t_low = detail[1])
        temp_x10 = 16'sd150;
        do_tick;
        check("T_LOW -> level 2",         alarm_level == 4'd2);
        check("T_LOW -> src bit0",        alarm_src == 4'b0001);
        check("T_LOW -> detail[1]",       alarm_detail == 6'b000010);

        // 4) 高温越限 (34.0 C > 30.0 C -> t_high = detail[0])
        temp_x10 = 16'sd340;
        do_tick;
        check("T_HIGH -> detail[0]",      alarm_detail == 6'b000001);

        // 5) 过干 + 过亮 (humi=20.0%, lux=800 -> h_low=detail[3], l_high=detail[4])
        temp_x10 = 16'sd250;
        humi_x10 = 16'd200;
        lux      = 16'd800;
        do_tick;
        check("H_LOW+L_HIGH -> level 2",  alarm_level == 4'd2);
        check("H_LOW+L_HIGH -> detail",   alarm_detail == 6'b011000);
        check("H_LOW+L_HIGH -> src",      alarm_src == 4'b0110);

        // 6) 传感器故障优先 (level 3, detail 归 0)
        humi_x10      = 16'd550;
        lux           = 16'd320;
        sensor_status = 8'b0000_0010;
        do_tick;
        check("fault -> level 3",         alarm_level == 4'd3);
        check("fault -> src bit3",        alarm_src == 4'b1000);
        check("fault -> detail 0",        alarm_detail == 6'd0);

        // 7) 蜂鸣器门控 (cfg_buzz_en / cfg_global_mute)
        sensor_status = 8'b0000_0011;
        temp_x10      = 16'sd340;
        humi_x10      = 16'd550;
        lux           = 16'd320;
        cfg_buzz_en   = 1'b1;
        do_tick;
        check("buzz enabled -> LED[8]=1", led[8] == 1'b1);
        repeat (60000) @(posedge clk);
        check("passive buzz toggling",    buzz_toggles > 0);

        cfg_global_mute = 1'b1;
        repeat (10) @(posedge clk);
        check("muted -> LED[8]=0",        led[8] == 1'b0);
        check("muted -> buzz low",        buzz == 1'b0);

        $display("=====================================================");
        if (errors == 0)
            $display("==== ALARM TEST PASSED ====");
        else
            $display("==== ALARM TEST FAILED : %0d error(s) ====", errors);
        $display("=====================================================");
        $finish;
    end

    initial begin
        #2_000_000;
        $display("==== ALARM TEST TIMEOUT ====");
        $finish;
    end

endmodule

// WS2812 DIN 接收器从脉宽解码帧，独立核对 GRB 顺序、位数与帧间低电平。
`timescale 1ns / 1ps

module ws2812_monitor #(parameter integer N_LED = 25) (
    input wire clk, input wire dout, input wire [7:0] applied_level
);
    integer pulse_count = 0;
    time last_cell_end = 0, frame_rise = 0;
    reg [7:0] previous_level = 0;
    always @(posedge dout) pulse_count = pulse_count + 1;

    task expect_frame;
        input [(N_LED*24)-1:0] words;
        input [7:0] new_level;
        integer i, old_count;
        time rise_time, previous_rise, high_width;
        begin
            old_count = pulse_count;
            for (i = N_LED * 24 - 1; i >= 0; i = i - 1) begin
                @(posedge dout);
                rise_time = $time;
                if (i == N_LED * 24 - 1) begin
                    frame_rise = rise_time;
                    if (rise_time - last_cell_end < 280000)
                        $fatal(1, "%m reset low shorter than 280 us");
                end else if (rise_time - previous_rise != 1250)
                    $fatal(1, "%m bit period %0t, expected 1250 ns", rise_time - previous_rise);
                if (applied_level !== previous_level)
                    $fatal(1, "%m feedback changed before latch");
                previous_rise = rise_time;
                @(negedge dout);
                high_width = $time - rise_time;
                if (high_width != (words[i] ? 800 : 400))
                    $fatal(1, "%m bit %0d high %0t, expected bit %0d", i, high_width, words[i]);
            end
            last_cell_end = rise_time + 1250;
            #(last_cell_end + 280000 - $time);
            @(negedge clk);
            if (pulse_count - old_count != N_LED * 24 || dout !== 1'b0)
                $fatal(1, "%m extra data in latch interval");
            if (applied_level !== new_level)
                $fatal(1, "%m latched %0d instead of %0d", applied_level, new_level);
            previous_level = new_level;
        end
    endtask
endmodule

module tb_ws2812_drv;
    reg clk = 0;
    always #5 clk = ~clk;
    reg rst = 1;
    initial begin repeat (5) @(negedge clk); rst = 0; end

    reg enable_light = 0, force_on = 0, tick = 0, lux_valid = 1;
    reg [5:0] alarms = 0;
    wire dout;
    wire [7:0] applied_level;
    ws2812_drv #(.N_LED(25), .BR_MAX(96)) dut (
        .clk(clk), .rst(rst), .tick(tick), .alarm_detail(alarms), .lux_valid(lux_valid),
        .enable_light(enable_light), .force_on(force_on), .dout(dout), .applied_level(applied_level)
    );
    ws2812_monitor #(.N_LED(25)) bus(clk, dout, applied_level);

    task expect_strip;
        input [23:0] grb;
        input [7:0] level;
        begin bus.expect_frame({25{grb}}, level); end
    endtask

    task set_alarm;
        input [5:0] bits;
        input [23:0] grb;
        input [7:0] level;
        begin
            @(negedge clk);
            alarms = bits;
            expect_strip(grb, level);
        end
    endtask

    reg main_done = 0;
    integer idle_count;
    initial begin
        @(negedge rst);
        expect_strip(24'h000000, 0);
        idle_count = bus.pulse_count;
        repeat (200) @(negedge clk);
        if (bus.pulse_count != idle_count) $fatal(1, "unexpected frame while idle");

        enable_light = 1;
        expect_strip(24'h303030, 48);             // 正常照度，半亮白。
        set_alarm(6'b100000, 24'h606060, 96);     // 暗时全亮白。
        set_alarm(6'b010000, 24'h000000, 0);      // 过亮熄灯。
        set_alarm(6'b010001, 24'h006000, 96);     // 强光也必须显示高温红。
        set_alarm(6'b100010, 24'h000060, 96);     // 低温蓝优先于暗时白。
        set_alarm(6'b000100, 24'h600000, 96);     // 高湿绿。
        set_alarm(6'b011000, 24'h606000, 96);     // 低湿黄。
        @(negedge clk); lux_valid = 0;
        set_alarm(6'b010001, 24'h006000, 96);     // 光照离线时温度报警仍然有效。
        set_alarm(6'b011000, 24'h606000, 96);     // 湿度报警同理。
        set_alarm(6'b100000, 24'h000000, 0);      // 无有效传感器可指示时熄灯。

        @(negedge clk); alarms = 6'b000101; force_on = 1;
        expect_strip(24'h606060, 96);
        @(negedge clk); enable_light = 0;
        expect_strip(24'h000000, 0);

        @(negedge clk); enable_light = 1; force_on = 0; alarms = 6'b000010;
        fork
            expect_strip(24'h000060, 96);
            begin
                repeat (10) @(posedge dout);
                @(negedge clk); alarms = 6'b010001;
                repeat (10) @(posedge dout);
                @(negedge clk); alarms = 6'b000100;
            end
        join
        expect_strip(24'h600000, 96);             // 蓝帧发送完整，再采用最新的绿帧。
        @(negedge clk); tick = 1;
        @(negedge clk); tick = 0;
        expect_strip(24'h600000, 96);             // 相同颜色可按节拍重发。
        main_done = 1;
    end

    // 保留真实 800 kHz 波形，仅缩短报警停留周期以实测 4 种颜色组合和边界。
    localparam integer ALT_PERIOD = 70000;
    reg [5:0] pair_alarms = 0;
    reg pair_tick = 0;
    wire pair_dout;
    wire [7:0] pair_level;
    ws2812_drv #(.N_LED(1), .BR_MAX(255), .ALT_CYCLES(ALT_PERIOD)) pair_dut (
        .clk(clk), .rst(rst), .tick(pair_tick), .alarm_detail(pair_alarms),
        .lux_valid(1'b1), .enable_light(1'b1), .force_on(1'b0),
        .dout(pair_dout), .applied_level(pair_level)
    );
    ws2812_monitor #(.N_LED(1)) pair_bus(clk, pair_dout, pair_level);

    task check_pair;
        input [5:0] bits;
        input [23:0] temp_grb, humi_grb;
        time start_time, humidity_time;
        begin
            @(negedge clk); pair_alarms = bits;
            fork
                pair_bus.expect_frame(temp_grb, 255);
                begin
                    repeat (5) @(posedge pair_dout);  // 与双报警起点错开的一次外部刷新。
                    @(negedge clk); pair_tick = 1;
                    @(negedge clk); pair_tick = 0;
                end
            join
            start_time = pair_bus.frame_rise;
            pair_bus.expect_frame(temp_grb, 255);
            pair_bus.expect_frame(humi_grb, 255);
            humidity_time = pair_bus.frame_rise;
            if (humidity_time - start_time != ALT_PERIOD * 10)
                $fatal(1, "first dual color lasted %0t", humidity_time - start_time);
            pair_bus.expect_frame(temp_grb, 255);
            if (pair_bus.frame_rise - humidity_time != ALT_PERIOD * 10)
                $fatal(1, "second dual color lasted %0t", pair_bus.frame_rise - humidity_time);
            pair_bus.expect_frame(humi_grb, 255);
            @(negedge clk); pair_alarms = 0;
            pair_bus.expect_frame(24'h808080, 128);  // 退出后再次进入须重新从温度色开始。
        end
    endtask

    reg pair_done = 0;
    initial begin
        @(negedge rst);
        pair_bus.expect_frame(24'h000000, 0);
        pair_bus.expect_frame(24'h808080, 128);
        check_pair(6'b010101, 24'h00ff00, 24'hff0000); // 高温、高湿
        check_pair(6'b011001, 24'h00ff00, 24'hffff00); // 高温、低湿
        check_pair(6'b100110, 24'h0000ff, 24'hff0000); // 低温、高湿
        check_pair(6'b101010, 24'h0000ff, 24'hffff00); // 低温、低湿
        pair_done = 1;
    end

    reg demo_tick = 0;
    wire demo_dout;
    wire [7:0] demo_level;
    ws2812_drv #(.N_LED(2), .DEMO_RAINBOW(1)) rainbow (
        .clk(clk), .rst(rst), .tick(demo_tick), .alarm_detail(6'd0), .lux_valid(1'b1),
        .enable_light(1'b1), .force_on(1'b0), .dout(demo_dout), .applied_level(demo_level)
    );
    ws2812_monitor #(.N_LED(2)) demo_bus(clk, demo_dout, demo_level);
    reg demo_done = 0;
    initial begin
        @(negedge rst);
        demo_bus.expect_frame(48'h000000_000000, 0);
        fork
            demo_bus.expect_frame(48'h00ff00_80ff00, 255);
            begin
                repeat (5) @(posedge demo_dout);
                @(negedge clk); demo_tick = 1;
                @(negedge clk); demo_tick = 0;
            end
        join
        demo_bus.expect_frame(48'h80ff00_ffff00, 255);
        demo_done = 1;
    end

    initial begin
        wait (main_done && pair_done && demo_done);
        $display("==== WS2812 TEST PASSED ====");
        $finish;
    end
    initial begin
        #30_000_000;
        $fatal(1, "WS2812 TEST TIMEOUT");
    end
endmodule

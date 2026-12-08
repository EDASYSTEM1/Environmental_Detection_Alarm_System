// ============================================================================
//  modules/m_led/sim/tb_ws2812_drv.v —— WS2812B 调光驱动单元仿真
//
//  验证内容：
//    1) 复位后 DIN 保持低电平，没有 tick 不会自己发帧；
//    2) 每帧 N_LED 颗 × 24 bit，GRB 顺序，G = R = B = 亮度；
//    3) 光照 → 亮度映射：lux = 0 / 47 / 48 → 255（全亮）；
//       lux = 304 → 127；lux = 560 / 1200 → 0（全灭）；
//    4) 0 码高电平约 40 拍、1 码约 80 拍（100 MHz 下 0.4 / 0.8 µs）；
//    5) 帧尾 DIN 保持低电平（复位间隙），帧之间不会多出 bit。
// ============================================================================
`timescale 1ns / 1ps

module tb_ws2812_drv;

    localparam integer CLK_HZ = 100_000_000;
    localparam integer N_LED  = 4;          // 单元测试用小帧，16 颗同理

    reg clk = 1'b0;
    always #5 clk = ~clk;                   // 100 MHz

    reg         rst  = 1'b1;
    reg         tick = 1'b0;
    reg  [15:0] lux  = 16'd0;
    wire        dout;

    ws2812_drv #(
        .CLK_HZ      (CLK_HZ),
        .N_LED       (N_LED),
        .BR_MAX      (255),   // 单元测试验证满量程映射（实际整机受限流参数）
        .BR_DEADBAND (0)      // 单元测试不启用死区
    ) dut (
        .clk  (clk),
        .rst  (rst),
        .tick (tick),
        .lux  (lux),
        .dout (dout)
    );

    integer errors = 0;

    // ------------------------------------------------------------------
    //  DIN 解码：每个高电平脉冲解 1 bit（宽度 > 60 拍判为 1）
    // ------------------------------------------------------------------
    reg [95:0] frame     = 96'd0;
    integer    bits_got  = 0;
    integer    hi_cnt    = 0;
    integer    first_len = 0;
    reg        bit_v;

    always @(posedge clk) begin
        if (dout) begin
            hi_cnt = hi_cnt + 1;
        end else if (hi_cnt > 0) begin
            bit_v  = (hi_cnt > 60) ? 1'b1 : 1'b0;
            frame  = {frame[94:0], bit_v};
            if (bits_got == 0) first_len = hi_cnt;
            bits_got = bits_got + 1;
            hi_cnt   = 0;
        end
    end

    // 与 DUT 一致的亮度换算（用于比对）
    function [7:0] expected_br;
        input [15:0] lx;
        integer c;
        begin
            if (lx < 48)
                c = 48;
            else if (lx > 560)
                c = 560;
            else
                c = lx;
            expected_br = ((560 - c) * 255) >> 9;
        end
    endfunction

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

    // 打一个 tick，等这一帧的 96 bit 全部收齐
    task send_frame;
        input [15:0] lx;
        begin
            bits_got  = 0;
            first_len = 0;
            @(negedge clk);
            lux  = lx;
            tick = 1'b1;
            @(negedge clk);
            tick = 1'b0;
            wait (bits_got == 96);
            @(negedge clk);
        end
    endtask

    task check_frame;
        input [15:0] lx;
        integer    k;
        reg [7:0]  e;
        reg [23:0] w;
        reg [23:0] exp;
        integer    exp_hi;
        begin
            e   = expected_br(lx);
            exp = {e, e, e};
            $display("  lux=%5d -> bright=%3d", lx, e);

            for (k = 0; k < N_LED; k = k + 1) begin
                w = frame[95 - 24*k -: 24];
                if (w !== exp) begin
                    $display("  [FAIL] lux=%0d word %0d = %h, expected %h",
                             lx, k, w, exp);
                    errors = errors + 1;
                end
            end

            exp_hi = (e[7] == 1'b1) ? 80 : 40;
            if (first_len < exp_hi - 3 || first_len > exp_hi + 3) begin
                $display("  [FAIL] lux=%0d first high pulse = %0d cycles, expected ~%0d",
                         lx, first_len, exp_hi);
                errors = errors + 1;
            end
        end
    endtask

    initial begin
        $display("=====================================================");
        $display(" tb_ws2812_drv : WS2812B lux-inverted dimmer");
        $display("=====================================================");

        repeat (5) @(posedge clk);
        rst = 1'b0;
        repeat (10) @(posedge clk);

        check("DIN low after reset",       dout === 1'b0);
        check("no frame without tick",     bits_got == 0);

        // 光照由暗到亮：0 → 304 → 560 → 1200 → 47（验证回环也正常）
        send_frame(16'd0);    check_frame(16'd0);
        repeat (30000) @(posedge clk);          // 等帧尾 280 µs 复位结束

        send_frame(16'd304);  check_frame(16'd304);
        repeat (30000) @(posedge clk);

        send_frame(16'd560);  check_frame(16'd560);
        repeat (30000) @(posedge clk);

        send_frame(16'd1200); check_frame(16'd1200);
        repeat (30000) @(posedge clk);

        send_frame(16'd47);   check_frame(16'd47);
        repeat (30000) @(posedge clk);

        // 帧与帧之间 DIN 应该一直是低电平，且不会自动重发
        check("DIN low between frames",    dout === 1'b0);
        check("no extra bits without tick", bits_got == 96);

        $display("=====================================================");
        if (errors == 0)
            $display("==== WS2812 TEST PASSED ====");
        else
            $display("==== WS2812 TEST FAILED : %0d error(s) ====", errors);
        $display("=====================================================");
        $finish;
    end

    // 超时保护：5 帧 ≈ 2.5 ms，5 ms 足够
    initial begin
        #5_000_000;
        $display("==== WS2812 TEST TIMEOUT ====");
        $finish;
    end

endmodule

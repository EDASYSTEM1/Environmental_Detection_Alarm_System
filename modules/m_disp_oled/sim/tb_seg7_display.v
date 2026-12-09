`timescale 1ns/1ps
module tb_seg7_display;
    reg clk = 0, rst = 1, refresh_tick = 0, scan_tick = 0;
    reg signed [15:0] temp_x10 = 0;
    reg [15:0] humi_x10 = 0;
    reg [7:0] sensor_status = 0;
    wire [7:0] an, seg;
    always #5 clk = ~clk;

    seg7_display dut (
        .clk(clk), .rst(rst), .refresh_tick(refresh_tick), .scan_tick(scan_tick),
        .temp_x10(temp_x10), .humi_x10(humi_x10), .sensor_status(sensor_status),
        .an(an), .seg(seg)
    );

    task convert;
        input signed [15:0] temperature;
        input [15:0] humidity;
        input [7:0] status;
        begin
            @(negedge clk);
            temp_x10 = temperature;
            humi_x10 = humidity;
            sensor_status = status;
            refresh_tick = 1;
            @(negedge clk);
            refresh_tick = 0;
            repeat (20) @(negedge clk);
        end
    endtask

    // Compare the external pins, including physical digit order and both DPs.
    task check_digit;
        input integer slot;
        input [63:0] expected;
        begin
            @(negedge clk);
            scan_tick = 1;
            @(negedge clk);
            scan_tick = 0;
            if (an !== ~(8'h01 << slot) || seg !== expected[slot*8 +: 8])
                $fatal(1, "slot %0d: AN=%h SEG=%h expected SEG=%h",
                       slot, an, seg, expected[slot*8 +: 8]);
        end
    endtask

    task check_frame;
        input [63:0] expected;
        integer slot;
        begin
            for (slot = 0; slot < 8; slot = slot + 1)
                check_digit(slot, expected);
        end
    endtask

    localparam [63:0] OFFLINE = {8{8'hbf}};
    localparam [63:0] COLD = 64'hbff924b0_f9c040c0;    // -12.3 | 100.0
    localparam [63:0] ZERO = 64'hffff40c0_ffff40f9;    //   0.0 |   0.1
    localparam [63:0] HOT = 64'hf9a412c0_ff901090;     // 125.0 |  99.9
    localparam [63:0] SUBZERO = 64'hffbf40f9_ffff1282; //  -0.1 |   5.6
    integer index;
    initial begin
        repeat (2) @(negedge clk);
        if (an !== 8'hff || seg !== 8'hff)
            $fatal(1, "Display must be off in reset");
        rst = 0;
        convert(-123, 1000, 8'h03);
        check_frame(OFFLINE);
        check_digit(0, COLD);

        // An update halfway through a scan cannot mix samples within a frame.
        convert(0, 1, 8'h09); // Temperature valid; light alone stale/offline.
        for (index = 1; index < 8; index = index + 1)
            check_digit(index, COLD);
        convert(1250, 999, 8'h03);
        check_frame(ZERO);
        convert(-1, 56, 8'h03);
        check_frame(HOT);
        convert(251, 999, 8'h07);  // Temperature stale despite its OK bit.
        check_frame(SUBZERO);
        convert(251, 999, 8'h02);  // Temperature offline, light valid.
        check_frame(OFFLINE);
        convert(0, 1, 8'h03);
        check_frame(OFFLINE);
        check_frame(ZERO);
        $display("==== SEG7 TEST PASSED ====");
        $finish;
    end
endmodule

// ============================================================================
//  modules/m_storage/sim/tb_bmp_loader.v
//  1128x568 24-bit BMP -> 128-bit (8x RGB565) DDR2 流式解码器单元测试
//  覆盖：bottom-up(+568) slot 0、top-down(-568) V5 124B 头+尾部填充 slot 16、
//        截断 BMP 与 32-bit 格式拒收
// ============================================================================
`timescale 1ns/1ps

module tb_bmp_loader;
    reg         clk = 0, rst = 1, start = 0, valid = 0, last = 0;
    reg [6:0]   target_slot = 7'd0;
    reg [7:0]   data = 0;
    wire        ddr_wr_en, frame_done_pulse, loading, error;
    wire [26:0] ddr_wr_addr;
    wire [127:0] ddr_wr_data;

    bmp_loader dut (
        .clk              (clk),
        .rst              (rst),
        .bmp_start        (start),
        .target_slot      (target_slot),
        .bmp_valid        (valid),
        .bmp_data         (data),
        .bmp_end          (last),
        .ddr_wr_en        (ddr_wr_en),
        .ddr_wr_addr      (ddr_wr_addr),
        .ddr_wr_data      (ddr_wr_data),
        .frame_done_pulse (frame_done_pulse),
        .bg_loading       (loading),
        .bmp_error        (error)
    );

    always #5 clk = ~clk;

    localparam integer W         = 1128;
    localparam integer H         = 568;
    localparam integer BURSTS_R  = 141; // 1128 / 8
    localparam integer BURSTS    = BURSTS_R * H; // 80088
    localparam integer PIX_BYTES = W * H * 3;    // 1922112

    reg         top_down, checking;
    reg [6:0]   chk_slot;
    integer     writes, done_cnt, row, b_idx, k, px;
    reg [7:0]   red, green, blue;
    reg [127:0] exp_word;
    reg [26:0]  exp_addr;

    always @(posedge clk) begin
        if (frame_done_pulse)
            done_cnt = done_cnt + 1;
        if (ddr_wr_en) begin
            if (!checking) $fatal(1, "write on unsupported BMP");
            row   = writes / BURSTS_R;
            b_idx = writes % BURSTS_R;
            exp_addr = (chk_slot * 27'h0A0000) + ((top_down ? row : (H - 1 - row)) * W) + (b_idx * 8);
            for (k = 0; k < 8; k = k + 1) begin
                px    = b_idx * 8 + k;
                blue  = px[7:0];
                green = row[7:0];
                red   = px[7:0] ^ row[7:0];
                exp_word[16*k +: 16] = {red[7:3], green[7:2], blue[7:3]};
            end
            if (ddr_wr_addr !== exp_addr || ddr_wr_data !== exp_word) begin
                $fatal(1, "mismatch burst %0d addr=0x%07x (exp 0x%07x) data=0x%032x (exp 0x%032x)",
                       writes, ddr_wr_addr, exp_addr, ddr_wr_data, exp_word);
            end
            writes = writes + 1;
        end
    end

    task send_bmp;
        input [6:0]   slot_in;
        input         orientation;
        input integer dib_sz;
        input integer pix_off;
        input integer depth;
        input integer cutoff;
        input         simultaneous_eof;
        integer p, total, ip, x, y, h, value;
        begin
            total       = pix_off + PIX_BYTES;
            h           = orientation ? -H : H;
            top_down    = orientation;
            chk_slot    = slot_in;
            target_slot = slot_in;
            checking    = (depth == 24);
            writes      = 0;
            done_cnt    = 0;
            for (p = 0; p < cutoff; p = p + 1) begin
                @(negedge clk);
                start = (p == 0);
                valid = 1;
                last  = simultaneous_eof && (p == cutoff - 1);
                value = 0;
                case (p)
                    0: value = "B";
                    1: value = "M";
                    2, 3, 4, 5:     value = total   >> (8 * (p - 2));
                    10, 11, 12, 13: value = pix_off >> (8 * (p - 10));
                    14, 15, 16, 17: value = dib_sz  >> (8 * (p - 14));
                    18, 19, 20, 21: value = W       >> (8 * (p - 18));
                    22, 23, 24, 25: value = h       >> (8 * (p - 22));
                    26: value = 1;
                    28: value = depth;
                    default: value = 0;
                endcase
                if (p >= pix_off && p < pix_off + PIX_BYTES) begin
                    ip = (p - pix_off) / 3;
                    x  = ip % W;
                    y  = ip / W;
                    case ((p - pix_off) % 3)
                        0: value = x & 255;
                        1: value = y & 255;
                        2: value = (x ^ y) & 255;
                    endcase
                end else if (p >= pix_off + PIX_BYTES) begin
                    value = 8'hA5;
                end
                data = value;
            end
            @(negedge clk);
            start = 0;
            valid = 0;
            last  = !simultaneous_eof;
            @(negedge clk);
            last = 0;
            repeat (2) @(posedge clk);
        end
    endtask

    initial begin
        repeat (3) @(negedge clk);
        rst = 0;

        // 1) bottom-up (+568) 40B 头，写 slot 0
        send_bmp(7'd0, 0, 40, 54, 24, 54 + PIX_BYTES, 1);
        if (done_cnt != 1 || loading || error || writes != BURSTS)
            $fatal(1, "bottom-up 40B failed: done=%0d err=%b writes=%0d", done_cnt, error, writes);

        // 2) top-down (-568) 124B V5 头 + 尾部填充，写 slot 16
        send_bmp(7'd16, 1, 124, 150, 24, 150 + PIX_BYTES + 4, 0);
        if (done_cnt != 1 || loading || error || writes != BURSTS)
            $fatal(1, "top-down V5 failed: done=%0d err=%b writes=%0d", done_cnt, error, writes);

        // 3) 截断 BMP 报错
        send_bmp(7'd1, 1, 40, 54, 24, 1000, 1);
        if (done_cnt != 0 || !error)
            $fatal(1, "truncated BMP check failed: done=%0d err=%b", done_cnt, error);

        // 4) 32-bit 格式拒收（零写 DDR2）
        send_bmp(7'd2, 0, 40, 54, 32, 1000, 1);
        if (done_cnt != 0 || !error || writes != 0)
            $fatal(1, "32-bit reject failed: done=%0d err=%b writes=%0d", done_cnt, error, writes);

        $display("==== BMP LOADER TEST PASSED ====");
        $finish;
    end
endmodule

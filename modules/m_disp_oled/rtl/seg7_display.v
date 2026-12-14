// ============================================================================
//  modules/m_disp_oled/rtl/seg7_display.v
//  Nexys A7 8 位共阳极数码管驱动：AN7..4 显示温度 (0.1 C)，AN3..0 显示湿度 (0.1 %RH)
//  采用 16 拍串行 Double-Dabble 转 BCD（零组合除法器），帧边界原子刷新防撕裂。
// ============================================================================
`default_nettype none

module seg7_display (
    input  wire               clk,
    input  wire               rst,
    input  wire               refresh_tick,
    input  wire               scan_tick,
    input  wire signed [15:0] temp_x10,
    input  wire        [15:0] humi_x10,
    input  wire        [7:0]  sensor_status,
    output reg         [7:0]  an,
    output reg         [7:0]  seg
);

    localparam [3:0] DASH  = 4'hA,
                     BLANK = 4'hB;

    function [15:0] shift_bcd;
        input [15:0] digits;
        input        next_bit;
        integer idx;
        reg [15:0] adjusted;
        begin
            adjusted = digits;
            for (idx = 0; idx < 4; idx = idx + 1) begin
                if (digits[idx*4 +: 4] >= 4'd5)
                    adjusted[idx*4 +: 4] = digits[idx*4 +: 4] + 4'd3;
            end
            shift_bcd = {adjusted[14:0], next_bit};
        end
    endfunction

    function [15:0] format_field;
        input [15:0] digits;
        input        negative;
        input        valid;
        begin
            format_field = digits;
            if (!valid) begin
                format_field = {4{DASH}};
            end else if (digits[15:12] == 4'd0) begin
                if (digits[11:8] == 4'd0) begin
                    format_field[15:12] = BLANK;
                    format_field[11:8]  = negative ? DASH : BLANK;
                end else begin
                    format_field[15:12] = negative ? DASH : BLANK;
                end
            end
        end
    endfunction

    reg [15:0] temp_bits, humi_bits, temp_bcd, humi_bcd;
    reg [4:0]  bits_left;
    reg        negative, temp_valid, humi_valid;
    wire       th_ok = sensor_status[0] && !sensor_status[2];
    reg [31:0] ready_digits;
    reg        publish;

    always @(posedge clk) begin
        if (rst) begin
            bits_left    <= 5'd0;
            publish      <= 1'b0;
            ready_digits <= {8{DASH}};
            temp_bits    <= 16'd0;
            humi_bits    <= 16'd0;
            temp_bcd     <= 16'd0;
            humi_bcd     <= 16'd0;
            negative     <= 1'b0;
            temp_valid   <= 1'b0;
            humi_valid   <= 1'b0;
        end else begin
            publish <= (bits_left == 5'd1);
            if (publish) begin
                ready_digits <= {
                    format_field(temp_bcd, negative, temp_valid),
                    format_field(humi_bcd, 1'b0, humi_valid)
                };
            end

            if (refresh_tick && (bits_left == 5'd0)) begin
                temp_bits  <= temp_x10[15] ? (~temp_x10 + 16'd1) : temp_x10;
                humi_bits  <= humi_x10;
                temp_bcd   <= 16'd0;
                humi_bcd   <= 16'd0;
                bits_left  <= 5'd16;
                negative   <= temp_x10[15];
                temp_valid <= th_ok && (temp_x10 >= -16'sd999) && (temp_x10 <= 16'sd9999);
                humi_valid <= th_ok && (humi_x10 <= 16'd1000);
            end else if (bits_left != 5'd0) begin
                temp_bcd  <= shift_bcd(temp_bcd, temp_bits[15]);
                humi_bcd  <= shift_bcd(humi_bcd, humi_bits[15]);
                temp_bits <= {temp_bits[14:0], 1'b0};
                humi_bits <= {humi_bits[14:0], 1'b0};
                bits_left <= bits_left - 5'd1;
            end
        end
    end

    // 共阳极低有效：{CG, CF, CE, CD, CC, CB, CA}
    function [6:0] cathodes;
        input [3:0] glyph;
        begin
            case (glyph)
                4'd0:    cathodes = 7'h40;
                4'd1:    cathodes = 7'h79;
                4'd2:    cathodes = 7'h24;
                4'd3:    cathodes = 7'h30;
                4'd4:    cathodes = 7'h19;
                4'd5:    cathodes = 7'h12;
                4'd6:    cathodes = 7'h02;
                4'd7:    cathodes = 7'h78;
                4'd8:    cathodes = 7'h00;
                4'd9:    cathodes = 7'h10;
                DASH:    cathodes = 7'h3F;
                default: cathodes = 7'h7F;
            endcase
        end
    endfunction

    reg  [2:0]  position;
    reg  [31:0] frame_digits;
    wire [3:0]  glyph = frame_digits[position*4 +: 4];
    wire        point = (position[1:0] == 2'd1) && (glyph != DASH);

    always @(posedge clk) begin
        if (rst) begin
            position     <= 3'd0;
            frame_digits <= {8{DASH}};
            an           <= 8'hFF;
            seg          <= 8'hFF;
        end else if (scan_tick) begin
            an       <= ~(8'h01 << position);
            seg      <= {!point, cathodes(glyph)};
            position <= position + 3'd1;
            if (position == 3'd7)
                frame_digits <= ready_digits;
        end
    end

endmodule

`default_nettype wire

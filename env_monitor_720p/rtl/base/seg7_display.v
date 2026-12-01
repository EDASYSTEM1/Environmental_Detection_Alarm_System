// Nexys A7 common-anode display. AN7..4 = temperature, AN3..0 = humidity.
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
    localparam [3:0] DASH = 4'ha, BLANK = 4'hb;

    // One double-dabble step per system clock avoids a combinational divider.
    function [15:0] shift_bcd;
        input [15:0] digits;
        input        next_bit;
        integer i;
        reg [15:0] adjusted;
        begin
            adjusted = digits;
            for (i = 0; i < 4; i = i + 1)
                if (digits[i*4 +: 4] >= 4'd5)
                    adjusted[i*4 +: 4] = digits[i*4 +: 4] + 4'd3;
            shift_bcd = {adjusted[14:0], next_bit};
        end
    endfunction

    function [15:0] format_field;
        input [15:0] digits;
        input negative, valid;
        begin
            format_field = digits;
            if (!valid)
                format_field = {4{DASH}};
            else if (digits[15:12] == 4'd0) begin
                if (digits[11:8] == 4'd0) begin
                    format_field[15:12] = BLANK;
                    format_field[11:8] = negative ? DASH : BLANK;
                end else
                    format_field[15:12] = negative ? DASH : BLANK;
            end
        end
    endfunction

    reg [15:0] temp_bits, humi_bits, temp_bcd, humi_bcd;
    reg [4:0] bits_left;
    reg negative, temp_valid, humi_valid;
    wire th_ok = sensor_status[0] && !sensor_status[2];
    reg [31:0] ready_digits;
    // Publish both fields together, one clock after the final BCD shift.
    reg publish;
    always @(posedge clk) begin
        if (rst) begin
            bits_left <= 0;
            publish <= 0;
            ready_digits <= {8{DASH}};
            temp_bits <= 0;
            humi_bits <= 0;
            temp_bcd <= 0;
            humi_bcd <= 0;
            negative <= 0;
            temp_valid <= 0;
            humi_valid <= 0;
        end else begin
            publish <= (bits_left == 1);
            if (publish)
                ready_digits <= {format_field(temp_bcd, negative, temp_valid),
                                 format_field(humi_bcd, 1'b0, humi_valid)};
            if (refresh_tick && bits_left == 0) begin
                temp_bits <= temp_x10[15] ? -temp_x10 : temp_x10;
                humi_bits <= humi_x10;
                temp_bcd <= 0;
                humi_bcd <= 0;
                bits_left <= 16;
                negative <= temp_x10[15];
                temp_valid <= th_ok && temp_x10 >= -16'sd999 && temp_x10 <= 16'sd9999;
                humi_valid <= th_ok && humi_x10 <= 16'd1000;
            end else if (bits_left != 0) begin
                temp_bcd <= shift_bcd(temp_bcd, temp_bits[15]);
                humi_bcd <= shift_bcd(humi_bcd, humi_bits[15]);
                temp_bits <= {temp_bits[14:0],1'b0};
                humi_bits <= {humi_bits[14:0],1'b0};
                bits_left <= bits_left - 1'b1;
            end
        end
    end

    // Active-low G..A pin order matches nexys_a7.xdc.
    function [6:0] cathodes;
        input [3:0] glyph;
        begin
            case (glyph)
                4'd0: cathodes = 7'h40;
                4'd1: cathodes = 7'h79;
                4'd2: cathodes = 7'h24;
                4'd3: cathodes = 7'h30;
                4'd4: cathodes = 7'h19;
                4'd5: cathodes = 7'h12;
                4'd6: cathodes = 7'h02;
                4'd7: cathodes = 7'h78;
                4'd8: cathodes = 7'h00;
                4'd9: cathodes = 7'h10;
                DASH: cathodes = 7'h3f;
                default: cathodes = 7'h7f;
            endcase
        end
    endfunction

    reg [2:0] position;
    reg [31:0] frame_digits;
    wire [3:0] glyph = frame_digits[position*4 +: 4];
    wire point = (position[1:0] == 2'd1) && (glyph != DASH);
    always @(posedge clk) begin
        if (rst) begin
            position <= 0;
            frame_digits <= {8{DASH}};
            an <= 8'hff;
            seg <= 8'hff;
        end else if (scan_tick) begin
            an <= ~(8'b1 << position);
            seg <= {!point, cathodes(glyph)};
            position <= position + 1'b1;
            if (position == 3'd7)
                frame_digits <= ready_digits;
        end
    end
endmodule

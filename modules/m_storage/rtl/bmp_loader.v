// ============================================================================
//  modules/m_storage/rtl/bmp_loader.v
//  流式 1128x568 24-bit 无压缩 Windows BMP -> 128-bit (8x RGB565) DDR2 写流解码器
//
//  特性：
//    - 1128 像素/行 = 141 个精确 128-bit DDR2 突发（每行 3384 字节，4 字节对齐无填充）
//    - 零乘法器地址累加：slot_base = (slot<<19) + (slot<<17)，row_addr +/- 1128
//    - 兼容 Windows 画图/PS 保存的 bottom-up (+568) 与 top-down (-568)、
//      BITMAPINFOHEADER(40B) / BITMAPV4(108B) / BITMAPV5(124B) 与尾部填充字节
//    - 整帧无误解码完毕在 bmp_end 次拍输出 1 周期 frame_done_pulse
// ============================================================================
`default_nettype none

module bmp_loader (
    input  wire         clk,
    input  wire         rst,
    input  wire         bmp_start,
    input  wire [6:0]   target_slot,
    input  wire         bmp_valid,
    input  wire [7:0]   bmp_data,
    input  wire         bmp_end,
    output reg          ddr_wr_en,
    output reg  [26:0]  ddr_wr_addr,
    output reg  [127:0] ddr_wr_data,
    output reg          frame_done_pulse,
    output wire         bg_loading,
    output reg          bmp_error
);
    localparam integer IMG_W = 1128;
    localparam integer IMG_H = 568;
    localparam [31:0]  PIXEL_BYTES  = 32'd1922112; // 1128 * 568 * 3
    localparam [26:0]  LAST_ROW_OFF = 27'd639576;  // 567 * 1128 (halfwords)
    localparam [7:0]   BURSTS_LAST  = 8'd140;      // 141 bursts/row (0..140)

    reg         active, header_ok, input_bad, image_complete;
    reg [6:0]   slot_reg;
    reg [31:0]  position, file_size, pixel_offset, dib_size, width, height, compression;
    reg [15:0]  planes, bpp;
    reg [9:0]   image_y;
    reg [26:0]  row_addr;
    reg [7:0]   burst_idx;
    reg [2:0]   pix_in_burst;
    reg [1:0]   channel;
    reg [4:0]   blue5;
    reg [5:0]   green6;
    reg [111:0] pack_buf;

    assign bg_loading = active;

    wire [26:0] slot_base = {1'b0, slot_reg, 19'd0} + {3'b0, slot_reg, 17'd0};
    wire        top_down  = (height == -32'sd568);
    wire        supported = !input_bad
                         && (dib_size >= 32'd40)
                         && (pixel_offset >= 32'd54)
                         && (dib_size <= (pixel_offset - 32'd14))
                         && (file_size >= pixel_offset)
                         && ((file_size - pixel_offset) >= PIXEL_BYTES)
                         && (width == 32'd1128)
                         && ((height == 32'd568) || top_down)
                         && (planes == 16'd1)
                         && (bpp == 16'd24)
                         && (compression == 32'd0);

    wire        pixel_byte   = bmp_valid && header_ok && (position >= pixel_offset) && !image_complete;
    wire        last_row     = top_down ? (image_y == 10'd567) : (image_y == 10'd0);
    wire        last_pix_row = (burst_idx == BURSTS_LAST) && (pix_in_burst == 3'd7);
    wire        last_now     = pixel_byte && last_row && last_pix_row && (channel == 2'd2);
    wire [32:0] bytes_at_end = {1'b0, position} + (bmp_valid ? 33'd1 : 33'd0);
    wire [15:0] rgb565_cur   = {bmp_data[7:3], green6, blue5};

    always @(posedge clk) begin
        ddr_wr_en        <= 1'b0;
        frame_done_pulse <= 1'b0;

        if (rst) begin
            active         <= 1'b0;
            header_ok      <= 1'b0;
            input_bad      <= 1'b0;
            image_complete <= 1'b0;
            slot_reg       <= 7'd0;
            position       <= 32'd0;
            file_size      <= 32'd0;
            pixel_offset   <= 32'd0;
            dib_size       <= 32'd0;
            width          <= 32'd0;
            height         <= 32'd0;
            planes         <= 16'd0;
            bpp            <= 16'd0;
            compression    <= 32'd0;
            image_y        <= 10'd0;
            row_addr       <= 27'd0;
            burst_idx      <= 8'd0;
            pix_in_burst   <= 3'd0;
            channel        <= 2'd0;
            blue5          <= 5'd0;
            green6         <= 6'd0;
            pack_buf       <= 112'd0;
            bmp_error      <= 1'b0;
            ddr_wr_addr    <= 27'd0;
            ddr_wr_data    <= 128'd0;
        end else if (bmp_start) begin
            active         <= !bmp_end;
            header_ok      <= 1'b0;
            input_bad      <= bmp_valid && (bmp_data != "B");
            image_complete <= 1'b0;
            slot_reg       <= target_slot;
            position       <= bmp_valid ? 32'd1 : 32'd0;
            file_size      <= 32'd0;
            pixel_offset   <= 32'd0;
            dib_size       <= 32'd0;
            width          <= 32'd0;
            height         <= 32'd0;
            planes         <= 16'd0;
            bpp            <= 16'd0;
            compression    <= 32'd0;
            image_y        <= 10'd0;
            row_addr       <= 27'd0;
            burst_idx      <= 8'd0;
            pix_in_burst   <= 3'd0;
            channel        <= 2'd0;
            blue5          <= 5'd0;
            green6         <= 6'd0;
            pack_buf       <= 112'd0;
            bmp_error      <= bmp_end;
        end else if (active) begin
            if (bmp_valid) begin
                if (position != 32'hffffffff)
                    position <= position + 32'd1;
                case (position)
                    32'd0: if (bmp_data != "B") input_bad <= 1'b1;
                    32'd1: if (bmp_data != "M") input_bad <= 1'b1;
                    32'd2, 32'd3, 32'd4, 32'd5:     file_size    <= {bmp_data, file_size[31:8]};
                    32'd10, 32'd11, 32'd12, 32'd13: pixel_offset <= {bmp_data, pixel_offset[31:8]};
                    32'd14, 32'd15, 32'd16, 32'd17: dib_size     <= {bmp_data, dib_size[31:8]};
                    32'd18, 32'd19, 32'd20, 32'd21: width        <= {bmp_data, width[31:8]};
                    32'd22, 32'd23, 32'd24, 32'd25: height       <= {bmp_data, height[31:8]};
                    32'd26, 32'd27:                 planes       <= {bmp_data, planes[15:8]};
                    32'd28, 32'd29:                 bpp          <= {bmp_data, bpp[15:8]};
                    32'd30, 32'd31, 32'd32, 32'd33: compression  <= {bmp_data, compression[31:8]};
                    32'd53: begin
                        header_ok <= supported;
                        if (!supported)
                            bmp_error <= 1'b1;
                        image_y  <= top_down ? 10'd0 : 10'd567;
                        row_addr <= top_down ? slot_base : (slot_base + LAST_ROW_OFF);
                    end
                    default: ;
                endcase

                if (pixel_byte) begin
                    case (channel)
                        2'd0: begin
                            blue5   <= bmp_data[7:3];
                            channel <= 2'd1;
                        end
                        2'd1: begin
                            green6  <= bmp_data[7:2];
                            channel <= 2'd2;
                        end
                        default: begin
                            channel <= 2'd0;
                            if (pix_in_burst == 3'd7) begin
                                ddr_wr_en    <= 1'b1;
                                ddr_wr_addr  <= row_addr + {16'd0, burst_idx, 3'd0};
                                ddr_wr_data  <= {rgb565_cur, pack_buf};
                                pix_in_burst <= 3'd0;
                                if (burst_idx == BURSTS_LAST) begin
                                    burst_idx <= 8'd0;
                                    image_y   <= top_down ? (image_y + 10'd1) : (image_y - 10'd1);
                                    row_addr  <= top_down ? (row_addr + 27'd1128) : (row_addr - 27'd1128);
                                    if (last_row)
                                        image_complete <= 1'b1;
                                end else begin
                                    burst_idx <= burst_idx + 8'd1;
                                end
                            end else begin
                                case (pix_in_burst)
                                    3'd0: pack_buf[15:0]   <= rgb565_cur;
                                    3'd1: pack_buf[31:16]  <= rgb565_cur;
                                    3'd2: pack_buf[47:32]  <= rgb565_cur;
                                    3'd3: pack_buf[63:48]  <= rgb565_cur;
                                    3'd4: pack_buf[79:64]  <= rgb565_cur;
                                    3'd5: pack_buf[95:80]  <= rgb565_cur;
                                    default: pack_buf[111:96] <= rgb565_cur;
                                endcase
                                pix_in_burst <= pix_in_burst + 3'd1;
                            end
                        end
                    endcase
                end
            end

            if (bmp_end) begin
                active <= 1'b0;
                if (header_ok && (image_complete || last_now) && (bytes_at_end >= file_size)) begin
                    frame_done_pulse <= 1'b1;
                    bmp_error        <= 1'b0;
                end else begin
                    bmp_error <= 1'b1;
                end
            end
        end
    end
endmodule

`default_nettype wire

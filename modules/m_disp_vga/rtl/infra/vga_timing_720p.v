// ============================================================================
//  modules/m_disp_vga/rtl/infra/vga_timing_720p.v
//  CTA-861 标准 1280x720@60Hz 行场同步时序发生器 (74.25 MHz 像素域)
//
//  水平：有效 1280 + 前肩 110 + 同步 40 + 后肩 220 = 1650 (HS 正极性)
//  垂直：有效  720 + 前肩   5 + 同步  5 + 后肩  20 =  750 (VS 正极性)
// ============================================================================
`default_nettype none

module vga_timing_720p (
    input  wire        pix_clk,
    input  wire        pix_rst,
    output reg  [10:0] x,
    output reg  [9:0]  y,
    output wire        hs,
    output wire        vs,
    output wire        visible,
    output wire        frame_load,   // 场消隐前首拍：锁存 CDC 邮箱整帧快照
    output wire        frame_start   // 场消隐首行首拍：驱动帧计数/波形/BCD 更新
);

    localparam [10:0] H_ACTIVE     = 11'd1280;
    localparam [10:0] H_SYNC_START = 11'd1390;
    localparam [10:0] H_SYNC_END   = 11'd1430;
    localparam [10:0] H_LAST       = 11'd1649;

    localparam [9:0]  V_ACTIVE     = 10'd720;
    localparam [9:0]  V_SYNC_START = 10'd725;
    localparam [9:0]  V_SYNC_END   = 10'd730;
    localparam [9:0]  V_LAST       = 10'd749;

    always @(posedge pix_clk) begin
        if (pix_rst) begin
            x <= 11'd0;
            y <= 10'd0;
        end else if (x == H_LAST) begin
            x <= 11'd0;
            y <= (y == V_LAST) ? 10'd0 : (y + 10'd1);
        end else begin
            x <= x + 11'd1;
        end
    end

    assign visible     = (x < H_ACTIVE) && (y < V_ACTIVE);
    assign hs          = (x >= H_SYNC_START) && (x < H_SYNC_END);
    assign vs          = (y >= V_SYNC_START) && (y < V_SYNC_END);
    assign frame_load  = (x == H_ACTIVE) && (y == (V_ACTIVE - 10'd1));
    assign frame_start = (x == 11'd0) && (y == V_ACTIVE);

endmodule

`default_nettype wire

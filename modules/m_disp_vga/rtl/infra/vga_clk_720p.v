// ============================================================================
//  modules/m_disp_vga/rtl/infra/vga_clk_720p.v
//  100 MHz -> 74.25 MHz 像素时钟生成 (MMCME2_BASE 原语 + BUFG + 同步复位)
//
//  频率计算：100 MHz * 37.125 / 5 / 10 = 74.250 MHz (VCO = 742.5 MHz)
//  自带非综合分支行为时钟，无需 .xci IP 核，同时兼容 Vivado xsim 与 Icarus。
// ============================================================================
`timescale 1ns / 1ps
`default_nettype none

module vga_clk_720p (
    input  wire clk,      // 100 MHz 系统时钟
    input  wire rst,      // 高有效系统复位
    output wire pix_clk,  // 74.25 MHz 像素时钟
    output wire pix_rst   // 高有效像素域同步复位
);

    wire locked;

`ifdef SYNTHESIS
    wire feedback_raw;
    wire feedback;
    wire pixel_raw;

    MMCME2_BASE #(
        .CLKIN1_PERIOD   (10.0),
        .DIVCLK_DIVIDE   (5),
        .CLKFBOUT_MULT_F (37.125),
        .CLKOUT0_DIVIDE_F(10.0)
    ) u_mmcm (
        .CLKIN1   (clk),
        .CLKFBIN  (feedback),
        .RST      (rst),
        .PWRDWN   (1'b0),
        .CLKFBOUT (feedback_raw),
        .CLKOUT0  (pixel_raw),
        .LOCKED   (locked)
    );

    BUFG u_fb_buf (
        .I (feedback_raw),
        .O (feedback)
    );

    BUFG u_pix_buf (
        .I (pixel_raw),
        .O (pix_clk)
    );
`else
    reg       pixel_sim = 1'b0;
    reg [3:0] lock_sim  = 4'd0;

    // 74.25 MHz -> 半周期 6.734 ns
    always #6.734 pixel_sim = ~pixel_sim;

    always @(posedge clk or posedge rst) begin
        if (rst)
            lock_sim <= 4'd0;
        else
            lock_sim <= {lock_sim[2:0], 1'b1};
    end

    assign pix_clk = pixel_sim;
    assign locked  = lock_sim[3];
`endif

    // MMCM 失锁时异步置位像素域复位，锁定后同步释放
    rst_sync u_pixel_reset (
        .clk    (pix_clk),
        .arst_n (locked),
        .rst    (pix_rst)
    );

endmodule

`default_nettype wire

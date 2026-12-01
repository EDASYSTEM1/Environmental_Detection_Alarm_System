`timescale 1ns/1fs
// 100 MHz * 37.125 / 5 / 10 = 74.25 MHz (742.5 MHz VCO).
module video_clock_720p (
    input wire clk, rst,
    output wire pix_clk, pix_rst
);
    wire locked;
`ifdef SYNTHESIS
    wire feedback_raw, feedback, pixel_raw;
    MMCME2_BASE #(
        .CLKIN1_PERIOD(10.0), .DIVCLK_DIVIDE(5),
        .CLKFBOUT_MULT_F(37.125), .CLKOUT0_DIVIDE_F(10.0)
    ) mmcm (
        .CLKIN1(clk), .CLKFBIN(feedback), .RST(rst), .PWRDWN(1'b0),
        .CLKFBOUT(feedback_raw), .CLKOUT0(pixel_raw), .LOCKED(locked)
    );
    BUFG fb_buf (.I(feedback_raw), .O(feedback));
    BUFG pix_buf (.I(pixel_raw), .O(pix_clk));
`else
    reg pixel_sim = 0;
    reg [3:0] lock_sim = 0;
    always #6.734006734 pixel_sim = !pixel_sim;
    always @(posedge clk or posedge rst)
        if (rst) lock_sim <= 0;
        else lock_sim <= {lock_sim[2:0],1'b1};
    assign pix_clk = pixel_sim;
    assign locked = lock_sim[3];
`endif
    // MMCM reset already drops LOCKED. A single reset source at the pixel
    // synchronizer avoids a combinational gate on its asynchronous preset.
    rst_sync u_pixel_reset (.clk(pix_clk), .arst_n(locked), .rst(pix_rst));
endmodule

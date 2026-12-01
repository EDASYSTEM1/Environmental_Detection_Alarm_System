// CTA 720p60. x and y refer to the pixel entering the renderer.
module video_timing_720p (
    input wire clk, rst,
    output reg [10:0] x,
    output reg [9:0] y,
    output wire hs, vs, visible, frame_load, frame_start
);
    always @(posedge clk) begin
        if (rst) begin
            x <= 0;
            y <= 0;
        end else if (x == 1649) begin
            x <= 0;
            y <= (y == 749) ? 0 : y + 1'b1;
        end else begin
            x <= x + 1'b1;
        end
    end
    assign visible = x < 1280 && y < 720;
    assign hs = x >= 1390 && x < 1430;
    assign vs = y >= 725 && y < 730;
    assign frame_load = x == 1280 && y == 719;
    assign frame_start = x == 0 && y == 720;
endmodule

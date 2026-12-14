// ============================================================================
//  modules/m_disp_vga/rtl/infra/vga_cdc_mailbox.v
//  100 MHz -> 74.25 MHz 握手捆绑数据邮箱 (Bundled-Data Req/Ack CDC)
//
//  机制：
//    1) 100 MHz 侧在收到同步后的 ack 后更新 hold_data 并翻转 request；
//    2) 74.25 MHz 侧检测到 req_sync 变化后安全捕获 hold_data 到 arrived_data，
//       并翻转 acknowledge；
//    3) 在场消隐边界 frame_load 那拍原子提交至 frame_data，保证整帧零撕裂。
// ============================================================================
`default_nettype none

(* KEEP_HIERARCHY = "yes" *)
module vga_cdc_mailbox #(
    parameter integer WIDTH = 64
) (
    input  wire             clk,
    input  wire             rst,
    input  wire             pix_clk,
    input  wire             pix_rst,
    input  wire             frame_load,
    input  wire [WIDTH-1:0] live_data,
    output reg  [WIDTH-1:0] frame_data
);

    (* KEEP = "TRUE" *) reg [WIDTH-1:0] hold_data;
    (* KEEP = "TRUE" *) reg [WIDTH-1:0] arrived_data;

    reg request;
    reg acknowledge;

    (* ASYNC_REG = "TRUE" *) reg [1:0] ack_sync;
    (* ASYNC_REG = "TRUE" *) reg [1:0] req_sync;

    always @(posedge clk) begin
        if (rst) begin
            ack_sync  <= 2'b00;
            hold_data <= {WIDTH{1'b0}};
            request   <= 1'b0;
        end else begin
            ack_sync <= {ack_sync[0], acknowledge};
            if (request == ack_sync[1]) begin
                hold_data <= live_data;
                request   <= ~request;
            end
        end
    end

    always @(posedge pix_clk) begin
        if (pix_rst) begin
            req_sync     <= 2'b00;
            acknowledge  <= 1'b0;
            arrived_data <= {WIDTH{1'b0}};
            frame_data   <= {WIDTH{1'b0}};
        end else begin
            req_sync <= {req_sync[0], request};
            if (acknowledge != req_sync[1]) begin
                arrived_data <= hold_data;
                acknowledge  <= req_sync[1];
            end
            if (frame_load)
                frame_data <= arrived_data;
        end
    end

endmodule

`default_nettype wire

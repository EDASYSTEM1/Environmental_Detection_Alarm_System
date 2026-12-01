// A bundled-data mailbox. The system never overwrites hold_data until
// the pixel side acknowledges its capture. Display state commits in blanking.
(* KEEP_HIERARCHY = "yes" *)
module video_mailbox #(parameter WIDTH = 1) (
    input wire clk, rst, pix_clk, pix_rst, frame_load,
    input wire [WIDTH-1:0] live_data,
    output reg [WIDTH-1:0] frame_data
);
    (* KEEP = "TRUE" *) reg [WIDTH-1:0] hold_data;
    (* KEEP = "TRUE" *) reg [WIDTH-1:0] arrived_data;
    reg request, acknowledge;
    (* ASYNC_REG = "TRUE" *) reg [1:0] ack_sync, req_sync;
    always @(posedge clk) begin
        if (rst) begin
            ack_sync <= 0;
            hold_data <= 0;
            request <= 0;
        end else begin
            ack_sync <= {ack_sync[0],acknowledge};
            if (request == ack_sync[1]) begin
                hold_data <= live_data;
                request <= !request;
            end
        end
    end
    always @(posedge pix_clk) begin
        if (pix_rst) begin
            req_sync <= 0;
            acknowledge <= 0;
            arrived_data <= 0;
            frame_data <= 0;
        end else begin
            req_sync <= {req_sync[0],request};
            if (acknowledge != req_sync[1]) begin
                arrived_data <= hold_data;
                acknowledge <= req_sync[1];
            end
            if (frame_load) frame_data <= arrived_data;
        end
    end
endmodule

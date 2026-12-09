// ============================================================================
//  modules/m_storage/rtl/env_log_queue.v
//  32 条环境日志 FIFO（每秒采样打包 128-bit 记录，供 fat32_store 写入 LOGS/ENVLOG.BIN）
//  挑拣自 origin/wjl (env_monitor_720p/rtl/env_log_queue.v)
// ============================================================================
`default_nettype none

module env_log_queue (
    input  wire               clk,
    input  wire               rst,
    input  wire               active,
    input  wire               sample_tick,
    input  wire        [31:0] uptime_s,
    input  wire signed [15:0] temp_x10,
    input  wire        [15:0] humi_x10,
    input  wire        [15:0] lux,
    input  wire        [11:0] adc_raw,
    input  wire        [7:0]  sensor_status,
    input  wire               data_ok,
    input  wire        [3:0]  alarm_level,
    input  wire        [3:0]  alarm_src,
    input  wire               pop,
    output wire               valid,
    output wire       [127:0] data,
    output reg                overflow
);
    reg        pending;
    reg [31:0] seconds_q;
    reg [15:0] temp_q, humi_q, lux_q;
    reg [11:0] adc_q;
    reg [7:0]  status_q;
    reg        ok_q;
    reg [127:0] entries [0:31];
    reg [4:0]  rd, wr;
    reg [5:0]  count;

    wire take = pop && valid;
    wire put  = pending && ((count != 6'd32) || take);

    assign valid = (count != 6'd0);
    assign data  = entries[rd];

    always @(posedge clk) begin
        if (rst || !active) begin
            pending  <= 1'b0;
            rd       <= 5'd0;
            wr       <= 5'd0;
            count    <= 6'd0;
            overflow <= 1'b0;
        end else begin
            pending <= sample_tick;
            if (sample_tick) begin
                seconds_q <= uptime_s;
                temp_q    <= temp_x10;
                humi_q    <= humi_x10;
                lux_q     <= lux;
                adc_q     <= adc_raw;
                status_q  <= sensor_status;
                ok_q      <= data_ok;
            end
            if (put) begin
                entries[wr] <= {4'b0, adc_q, 7'b0, ok_q, 4'b0, alarm_src,
                                4'b0, alarm_level, status_q, lux_q, humi_q, temp_q, seconds_q};
                wr <= wr + 5'd1;
            end else if (pending) begin
                overflow <= 1'b1;
            end
            if (take)
                rd <= rd + 5'd1;
            case ({put, take})
                2'b10:   count <= count + 6'd1;
                2'b01:   count <= count - 6'd1;
                default: count <= count;
            endcase
        end
    end
endmodule

`default_nettype wire

// ============================================================================
//  modules/m_sensor_th/rtl/th_sensor.v
//  Pmod HYGRO rev. A (TI HDC1080, I2C 0x40), Nexys A7 JB3=SCL / JB4=SDA
//
//  单 100 MHz 时钟域驱动，开漏三态总线（需确保 Pmod HYGRO JP1 上拉跳线已插）。
//  相对 origin/wjl 原版的 2 处工程加固：
//    1) CONVERSION_QUARTERS 默认由 2800 (7 ms) 放宽至 5600 (14 ms)，
//       为 HDC1080 14-bit 转换留足余量；
//    2) 对 temp_scaled / humi_scaled 乘法缩放结果打一拍寄存，消除 Vivado
//       DSP48E1 未流水线输出警告 (DPOP-1/2)，并钳位 humi_x10 <= 1000。
// ============================================================================
`default_nettype none

module th_sensor #(
    parameter integer QUARTER_CYCLES       = 250,   // 100 MHz / (4 * 100 kHz)
    parameter integer POWERUP_QUARTERS     = 40000, // 100 ms
    parameter integer CONVERSION_QUARTERS  = 5600,  // 14 ms per channel
    parameter integer BUS_TIMEOUT_QUARTERS = 400,   // 1 ms for SDA to be released
    parameter integer AUTO_INIT_SAMPLE     = 0      // 1 = 上电配置完成后自动发起首帧采集
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               sample_tick,
    output wire               scl,
    inout  wire               sda,
    output reg  signed [15:0] temp_x10,
    output reg         [15:0] humi_x10,
    output reg         [7:0]  status,
    output reg                valid
);

    localparam [1:0] CONFIGURE   = 2'd0,
                     TRIGGER     = 2'd1,
                     READ_RESULT = 2'd2;

    localparam [3:0] POWER_UP     = 4'd0,
                     IDLE         = 4'd1,
                     START_WAIT   = 4'd2,
                     START_HOLD   = 4'd3,
                     START_LOW    = 4'd4,
                     BIT_SETUP    = 4'd5,
                     BIT_RISE     = 4'd6,
                     BIT_SAMPLE   = 4'd7,
                     BIT_FALL     = 4'd8,
                     STOP_SETUP   = 4'd9,
                     STOP_RISE    = 4'd10,
                     STOP_HOLD    = 4'd11,
                     STOP_RELEASE = 4'd12,
                     STOP_WAIT    = 4'd13,
                     CONVERT      = 4'd14;

    reg scl_low;
    reg sda_low;
    assign scl = scl_low ? 1'b0 : 1'bz;
    assign sda = sda_low ? 1'b0 : 1'bz;

    (* ASYNC_REG = "TRUE" *) reg [1:0] sda_sync;

    localparam integer DIV_WIDTH = (QUARTER_CYCLES > 1) ? $clog2(QUARTER_CYCLES) : 1;
    reg [DIV_WIDTH-1:0] divider;
    wire quarter_tick = (divider == QUARTER_CYCLES - 1);

    always @(posedge clk) begin
        if (rst) begin
            divider  <= {DIV_WIDTH{1'b0}};
            sda_sync <= 2'b11;
        end else begin
            divider  <= quarter_tick ? {DIV_WIDTH{1'b0}} : (divider + {{(DIV_WIDTH-1){1'b0}}, 1'b1});
            sda_sync <= {sda_sync[0], sda};
        end
    end

    localparam integer MAX_WAIT_A = (POWERUP_QUARTERS > CONVERSION_QUARTERS)
                                  ? POWERUP_QUARTERS : CONVERSION_QUARTERS;
    localparam integer MAX_WAIT   = (MAX_WAIT_A > BUS_TIMEOUT_QUARTERS)
                                  ? MAX_WAIT_A : BUS_TIMEOUT_QUARTERS;
    localparam integer WAIT_WIDTH = $clog2(1 + MAX_WAIT);

    reg [WAIT_WIDTH-1:0] wait_left;
    reg [3:0]  state;
    reg [1:0]  operation;
    reg [1:0]  byte_index;
    reg [2:0]  bit_index;
    reg        humidity;
    reg        pending;
    reg        ack_slot;
    reg        nack;
    reg [15:0] raw_word;
    reg [15:0] raw_temp;

    // CONFIGURE: 80 02 00 00. TRIGGER: 80 00/01. READ_RESULT: 81 MSB LSB.
    wire       receiving = (operation == READ_RESULT) && (byte_index != 2'd0);
    wire [1:0] last_byte = (operation == CONFIGURE) ? 2'd3 :
                           (operation == TRIGGER)   ? 2'd1 : 2'd2;

    reg [7:0] tx_byte;
    always @(*) begin
        case (byte_index)
            2'd0:    tx_byte = {7'h40, (operation == READ_RESULT)};
            2'd1:    tx_byte = (operation == CONFIGURE) ? 8'h02 : {7'b0, humidity};
            default: tx_byte = 8'h00;
        endcase
    end

    // 乘法缩放流水寄存（raw_word 在末位 BIT_SAMPLE 已锁定，距 STOP_WAIT 至少 5 个 quarter_tick）
    reg [31:0] temp_scaled_q;
    reg [31:0] humi_scaled_q;

    always @(posedge clk) begin
        if (rst) begin
            temp_scaled_q <= 32'd0;
            humi_scaled_q <= 32'd0;
        end else begin
            temp_scaled_q <= raw_temp * 16'd1650 + 32'd32768;
            humi_scaled_q <= raw_word * 16'd1000 + 32'd32768;
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            state      <= POWER_UP;
            wait_left  <= POWERUP_QUARTERS[WAIT_WIDTH-1:0];
            operation  <= CONFIGURE;
            scl_low    <= 1'b0;
            sda_low    <= 1'b0;
            pending    <= (AUTO_INIT_SAMPLE != 0) ? 1'b1 : 1'b0;
            humidity   <= 1'b0;
            byte_index <= 2'd0;
            bit_index  <= 3'd7;
            ack_slot   <= 1'b0;
            nack       <= 1'b0;
            raw_word   <= 16'd0;
            raw_temp   <= 16'd0;
            temp_x10   <= 16'sd0;
            humi_x10   <= 16'd0;
            status     <= 8'h08;
            valid      <= 1'b0;
        end else begin
            valid <= 1'b0;
            if (sample_tick)
                pending <= 1'b1;

            if (quarter_tick) begin
                case (state)
                    POWER_UP: begin
                        if (wait_left == {{(WAIT_WIDTH-1){1'b0}}, 1'b1}) begin
                            wait_left <= BUS_TIMEOUT_QUARTERS[WAIT_WIDTH-1:0];
                            state     <= START_WAIT;
                        end else begin
                            wait_left <= wait_left - {{(WAIT_WIDTH-1){1'b0}}, 1'b1};
                        end
                    end

                    IDLE: begin
                        if (pending || sample_tick) begin
                            operation <= status[3] ? CONFIGURE : TRIGGER;
                            pending   <= status[3];
                            humidity  <= 1'b0;
                            wait_left <= BUS_TIMEOUT_QUARTERS[WAIT_WIDTH-1:0];
                            state     <= START_WAIT;
                        end
                    end

                    START_WAIT, STOP_WAIT: begin
                        if (!sda_sync[1]) begin
                            if (wait_left == {{(WAIT_WIDTH-1){1'b0}}, 1'b1}) begin
                                status[3:1] <= 3'b110;  // needs config, bus timeout
                                pending     <= 1'b0;
                                state       <= IDLE;
                            end else begin
                                wait_left <= wait_left - {{(WAIT_WIDTH-1){1'b0}}, 1'b1};
                            end
                        end else if (state == START_WAIT) begin
                            sda_low    <= 1'b1;
                            byte_index <= 2'd0;
                            bit_index  <= 3'd7;
                            ack_slot   <= 1'b0;
                            nack       <= 1'b0;
                            state      <= START_HOLD;
                        end else if (nack) begin
                            status[3:1] <= 3'b101;      // needs config, NACK
                            pending     <= 1'b0;
                            state       <= IDLE;
                        end else begin
                            case (operation)
                                CONFIGURE: begin
                                    status[3] <= 1'b0;
                                    state     <= IDLE;
                                end
                                TRIGGER: begin
                                    wait_left <= CONVERSION_QUARTERS[WAIT_WIDTH-1:0];
                                    state     <= CONVERT;
                                end
                                READ_RESULT: begin
                                    if (!humidity) begin
                                        raw_temp  <= raw_word;
                                        humidity  <= 1'b1;
                                        operation <= TRIGGER;
                                        wait_left <= BUS_TIMEOUT_QUARTERS[WAIT_WIDTH-1:0];
                                        state     <= START_WAIT;
                                    end else begin
                                        temp_x10 <= $signed(temp_scaled_q[31:16]) - 16'sd400;
                                        humi_x10 <= (humi_scaled_q[31:16] > 16'd1000) ? 16'd1000 : humi_scaled_q[31:16];
                                        status   <= 8'h01;
                                        valid    <= 1'b1;
                                        state    <= IDLE;
                                    end
                                end
                                default: state <= IDLE;
                            endcase
                        end
                    end

                    START_HOLD: state <= START_LOW;

                    START_LOW: begin
                        scl_low <= 1'b1;
                        state   <= BIT_SETUP;
                    end

                    BIT_SETUP: begin
                        if (ack_slot)
                            sda_low <= receiving && (byte_index != last_byte);
                        else
                            sda_low <= !receiving && !tx_byte[bit_index];
                        state <= BIT_RISE;
                    end

                    BIT_RISE: begin
                        scl_low <= 1'b0;
                        state   <= BIT_SAMPLE;
                    end

                    BIT_SAMPLE: begin
                        if (ack_slot && !receiving)
                            nack <= sda_sync[1];
                        if (!ack_slot && receiving)
                            raw_word <= {raw_word[14:0], sda_sync[1]};
                        state <= BIT_FALL;
                    end

                    BIT_FALL: begin
                        scl_low <= 1'b1;
                        state   <= BIT_SETUP;
                        if (ack_slot) begin
                            ack_slot  <= 1'b0;
                            bit_index <= 3'd7;
                            if (nack || (byte_index == last_byte))
                                state <= STOP_SETUP;
                            else
                                byte_index <= byte_index + 2'd1;
                        end else if (bit_index == 3'd0) begin
                            ack_slot <= 1'b1;
                        end else begin
                            bit_index <= bit_index - 3'd1;
                        end
                    end

                    STOP_SETUP: begin
                        sda_low <= 1'b1;
                        state   <= STOP_RISE;
                    end

                    STOP_RISE: begin
                        scl_low <= 1'b0;
                        state   <= STOP_HOLD;
                    end

                    STOP_HOLD: state <= STOP_RELEASE;

                    STOP_RELEASE: begin
                        sda_low   <= 1'b0;
                        wait_left <= BUS_TIMEOUT_QUARTERS[WAIT_WIDTH-1:0];
                        state     <= STOP_WAIT;
                    end

                    CONVERT: begin
                        if (wait_left == {{(WAIT_WIDTH-1){1'b0}}, 1'b1}) begin
                            operation <= READ_RESULT;
                            wait_left <= BUS_TIMEOUT_QUARTERS[WAIT_WIDTH-1:0];
                            state     <= START_WAIT;
                        end else begin
                            wait_left <= wait_left - {{(WAIT_WIDTH-1){1'b0}}, 1'b1};
                        end
                    end

                    default: state <= IDLE;
                endcase
            end
        end
    end

endmodule

`default_nettype wire

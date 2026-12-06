// ============================================================================
//  modules/m_alarm/rtl/aud_pwm_drv.v —— Nexys A7 3.5 mm PWM 音频驱动（防爆音）
//
//  阶段 9B 新增：
//    - 100 MHz 下 8-bit PWM（载波 390.625 kHz，远高于板载 RC 低通截止频率）；
//    - 发声前提前拉高 aud_sd 并执行 0 -> 128 软斜坡（约 2 ms），结束时 128 -> 0 软斜坡
//      再拉低 aud_sd，彻底消除功放启停“噗”爆音与静音底噪；
//    - 顶层 sys_top.v 使用三态开漏输出：assign AUD_PWM = aud_pwm_bit ? 1'bz : 1'b0;
// ============================================================================
`default_nettype none

module aud_pwm_drv #(
    parameter integer RAMP_STEP_CYCLES = 1562 // 1562 * 128 / 100MHz ≈ 2.0 ms
) (
    input  wire       clk,
    input  wire       rst,
    input  wire       audio_en,     // 1 = 播放 pcm_sample，0 = 软斜坡关断静音
    input  wire [7:0] pcm_sample,   // 8-bit 无符号 PCM（128 为中点）
    output reg        aud_pwm_bit,  // 1 -> 高阻 1'bz，0 -> 接地 1'b0
    output reg        aud_sd        // 1 = 功放开启，0 = 功放关断（静音零底噪）
);

    localparam [1:0] ST_OFF     = 2'd0;
    localparam [1:0] ST_RAMP_UP = 2'd1;
    localparam [1:0] ST_ACTIVE  = 2'd2;
    localparam [1:0] ST_RAMP_DN = 2'd3;

    reg [1:0]  state;
    reg [7:0]  pwm_cnt;
    reg [7:0]  ramp_val;
    reg [11:0] ramp_div;

    wire [7:0] eff_level = (state == ST_ACTIVE) ? pcm_sample :
                           (state == ST_OFF)    ? 8'd0       : ramp_val;

    always @(posedge clk) begin
        if (rst) begin
            state       <= ST_OFF;
            pwm_cnt     <= 8'd0;
            ramp_val    <= 8'd0;
            ramp_div    <= 12'd0;
            aud_sd      <= 1'b0;
            aud_pwm_bit <= 1'b0;
        end else begin
            pwm_cnt <= pwm_cnt + 8'd1;

            case (state)
                ST_OFF: begin
                    aud_sd      <= 1'b0;
                    aud_pwm_bit <= 1'b0;
                    ramp_val    <= 8'd0;
                    ramp_div    <= 12'd0;
                    if (audio_en) begin
                        aud_sd <= 1'b1;
                        state  <= ST_RAMP_UP;
                    end
                end

                ST_RAMP_UP: begin
                    aud_sd      <= 1'b1;
                    aud_pwm_bit <= (pwm_cnt < eff_level);
                    if (!audio_en) begin
                        state <= ST_RAMP_DN;
                    end else if (ramp_div + 12'd1 >= RAMP_STEP_CYCLES[11:0]) begin
                        ramp_div <= 12'd0;
                        if (ramp_val >= 8'd128) begin
                            state <= ST_ACTIVE;
                        end else begin
                            ramp_val <= ramp_val + 8'd1;
                        end
                    end else begin
                        ramp_div <= ramp_div + 12'd1;
                    end
                end

                ST_ACTIVE: begin
                    aud_sd      <= 1'b1;
                    aud_pwm_bit <= (pwm_cnt < eff_level);
                    if (!audio_en) begin
                        ramp_val <= 8'd128;
                        ramp_div <= 12'd0;
                        state    <= ST_RAMP_DN;
                    end
                end

                ST_RAMP_DN: begin
                    aud_sd      <= 1'b1;
                    aud_pwm_bit <= (pwm_cnt < eff_level);
                    if (audio_en) begin
                        state <= ST_RAMP_UP;
                    end else if (ramp_div + 12'd1 >= RAMP_STEP_CYCLES[11:0]) begin
                        ramp_div <= 12'd0;
                        if (ramp_val == 8'd0) begin
                            aud_sd      <= 1'b0;
                            aud_pwm_bit <= 1'b0;
                            state       <= ST_OFF;
                        end else begin
                            ramp_val <= ramp_val - 8'd1;
                        end
                    end else begin
                        ramp_div <= ramp_div + 12'd1;
                    end
                end

                default: begin
                    state       <= ST_OFF;
                    aud_sd      <= 1'b0;
                    aud_pwm_bit <= 1'b0;
                end
            endcase
        end
    end

endmodule

`default_nettype wire

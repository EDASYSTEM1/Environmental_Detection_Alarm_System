// ============================================================================
//  modules/m_alarm/rtl/buzz_drv.v —— Pmod JD 有源/无源蜂鸣器语义节拍引擎
//
//  阶段 9A 重构：
//    - 支持 10 种语义节奏型（PAT_NONE .. PAT_NEAR），基于 1 kHz (1 ms) 节拍驱动；
//    - 保持 ACTIVE_BUZZER = 1（有源电平）/ 0（无源 TONE_HZ 方波）全兼容；
//    - play_en 拉低时 0 延迟静音归零，确保 P0 静默硬中断瞬时生效；
//    - 单轮节奏播完输出 1 拍 done 脉冲，同时输出 buzz_active 供 LED[8] 同步指示。
// ============================================================================
`default_nettype none

module buzz_drv #(
    parameter integer CLK_HZ        = 100_000_000,
    parameter integer TONE_HZ       = 2000,
    parameter integer ACTIVE_BUZZER = 1        // 0 = 无源蜂鸣器，1 = 有源蜂鸣器
) (
    input  wire       clk,
    input  wire       rst,
    input  wire       tick_1khz,     // 1 ms 节拍使能
    input  wire       play_en,       // 1 = 播放 pattern_id，0 = 立即静音复位
    input  wire [3:0] pattern_id,    // 0..9 语义节奏编号
    output reg        done,          // 单轮节奏播完脉冲（1 拍）
    output wire       buzz_active,   // 当前是否处于发声拍（供 LED[8]）
    output reg        buzz           // 到 Pmod JD（H4）
);

    // 节奏编号定义（与 alarm_audio_sched / vga_render_test 保持一致）
    localparam [3:0] PAT_NONE      = 4'd0;
    localparam [3:0] PAT_TEMP_HOT  = 4'd1; // T3 三连音: 100-100 x3
    localparam [3:0] PAT_TEMP_COLD = 4'd2; // 慢速 T3:   150-150 x3
    localparam [3:0] PAT_HUMI      = 4'd3; // 心跳双连:  100-100-100
    localparam [3:0] PAT_LUX       = 4'd4; // 灯塔长短:  250-100-80
    localparam [3:0] PAT_DUAL      = 4'd5; // 双路四连:  75-75 x4
    localparam [3:0] PAT_TRIPLE    = 4'd6; // 三路六连:  60-60 x6
    localparam [3:0] PAT_FAULT_SOS = 4'd7; // SOS: 3短(75)+3长(200)+3短(75)
    localparam [3:0] PAT_CLEAR     = 4'd8; // 解除双嗒:  50-50-50
    localparam [3:0] PAT_NEAR      = 4'd9; // 注意轻滴:  60

    // 步骤状态（最多 17 步：SOS 9 响 + 8 停 = 17 步）
    reg        running;
    reg [4:0]  step_idx;
    reg [8:0]  ms_cnt;
    reg [3:0]  latched_pat;

    // 组合查表：根据 (latched_pat, step_idx) 返回本步是否发声、持续 ms、是否末步
    reg       step_on;
    reg [8:0] step_dur;
    reg [4:0] last_step;

    always @(*) begin
        step_on   = 1'b0;
        step_dur  = 9'd1;
        last_step = 5'd0;

        case (latched_pat)
            PAT_TEMP_HOT: begin
                // 0:ON(100), 1:OFF(100), 2:ON(100), 3:OFF(100), 4:ON(100)
                last_step = 5'd4;
                step_on   = ~step_idx[0];
                step_dur  = 9'd100;
            end

            PAT_TEMP_COLD: begin
                // 0:ON(150), 1:OFF(150), 2:ON(150), 3:OFF(150), 4:ON(150)
                last_step = 5'd4;
                step_on   = ~step_idx[0];
                step_dur  = 9'd150;
            end

            PAT_HUMI: begin
                // 0:ON(100), 1:OFF(100), 2:ON(100)
                last_step = 5'd2;
                step_on   = ~step_idx[0];
                step_dur  = 9'd100;
            end

            PAT_LUX: begin
                // 0:ON(250), 1:OFF(100), 2:ON(80)
                last_step = 5'd2;
                step_on   = ~step_idx[0];
                case (step_idx)
                    5'd0:    step_dur = 9'd250;
                    5'd1:    step_dur = 9'd100;
                    default: step_dur = 9'd80;
                endcase
            end

            PAT_DUAL: begin
                // 4 连音: 0..6 (4 ON + 3 OFF), 每拍 75 ms
                last_step = 5'd6;
                step_on   = ~step_idx[0];
                step_dur  = 9'd75;
            end

            PAT_TRIPLE: begin
                // 6 连音: 0..10 (6 ON + 5 OFF), 每拍 60 ms
                last_step = 5'd10;
                step_on   = ~step_idx[0];
                step_dur  = 9'd60;
            end

            PAT_FAULT_SOS: begin
                // SOS: 0,2,4 短响(75); 6,8,10 长响(200); 12,14,16 短响(75); 奇数步停(75)
                last_step = 5'd16;
                step_on   = ~step_idx[0];
                if (!step_idx[0] && (step_idx >= 5'd6) && (step_idx <= 5'd10))
                    step_dur = 9'd200;
                else
                    step_dur = 9'd75;
            end

            PAT_CLEAR: begin
                // 0:ON(50), 1:OFF(50), 2:ON(50)
                last_step = 5'd2;
                step_on   = ~step_idx[0];
                step_dur  = 9'd50;
            end

            PAT_NEAR: begin
                // 0:ON(60)
                last_step = 5'd0;
                step_on   = 1'b1;
                step_dur  = 9'd60;
            end

            default: begin
                last_step = 5'd0;
                step_on   = 1'b0;
                step_dur  = 9'd1;
            end
        endcase
    end

    reg play_en_d;

    always @(posedge clk) begin
        if (rst) begin
            running     <= 1'b0;
            step_idx    <= 5'd0;
            ms_cnt      <= 9'd0;
            latched_pat <= PAT_NONE;
            done        <= 1'b0;
            play_en_d   <= 1'b0;
        end else begin
            done      <= 1'b0;
            play_en_d <= play_en;

            if (!play_en) begin
                running     <= 1'b0;
                step_idx    <= 5'd0;
                ms_cnt      <= 9'd0;
                latched_pat <= PAT_NONE;
            end else if (!play_en_d) begin
                // 上升沿启动一轮节奏
                if (pattern_id == PAT_NONE || pattern_id > PAT_NEAR) begin
                    running     <= 1'b0;
                    latched_pat <= PAT_NONE;
                    done        <= 1'b1;
                end else begin
                    running     <= 1'b1;
                    latched_pat <= pattern_id;
                    step_idx    <= 5'd0;
                    ms_cnt      <= 9'd0;
                end
            end else if (running && tick_1khz) begin
                if (ms_cnt + 9'd1 >= step_dur) begin
                    ms_cnt <= 9'd0;
                    if (step_idx >= last_step) begin
                        running <= 1'b0;
                        done    <= 1'b1;
                    end else begin
                        step_idx <= step_idx + 5'd1;
                    end
                end else begin
                    ms_cnt <= ms_cnt + 9'd1;
                end
            end
        end
    end

    assign buzz_active = play_en && running && step_on;

    // 方波半周期 = CLK_HZ / (2 * TONE_HZ)；小仿真时钟下至少为 1
    localparam integer HALF = (CLK_HZ / (2 * TONE_HZ) < 1) ? 1 : (CLK_HZ / (2 * TONE_HZ));

    generate
        if (ACTIVE_BUZZER == 0) begin : g_passive
            reg [31:0] cnt;

            always @(posedge clk) begin
                if (rst || !buzz_active) begin
                    cnt  <= 32'd0;
                    buzz <= 1'b0;
                end else if (cnt == HALF - 1) begin
                    cnt  <= 32'd0;
                    buzz <= ~buzz;
                end else begin
                    cnt  <= cnt + 32'd1;
                end
            end
        end else begin : g_active
            always @(posedge clk) begin
                if (rst)
                    buzz <= 1'b0;
                else
                    buzz <= buzz_active;
            end
        end
    endgenerate

endmodule

`default_nettype wire

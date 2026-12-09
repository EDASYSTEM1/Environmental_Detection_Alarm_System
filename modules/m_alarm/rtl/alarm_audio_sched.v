// ============================================================================
//  modules/m_alarm/rtl/alarm_audio_sched.v —— 中央多并发声学调度器
//
//  阶段 9A 新增：
//    - 五级硬优先级仲裁：P0 静默硬中断 > P1 传感器故障 > P2 多路并发越限
//      > P3 单路越限 > P4 边沿轻事件（注意区 15s 冷却 / 解除确认 2s 防抖）；
//    - 错峰播报帧：阶段 A（蜂鸣前奏）→ 0.2s 缓冲 → 阶段 B（3.5mm 语音）→ 阶段 C（冷却）；
//    - 支持 DUAL(0) / BUZZ ONLY(1) / VOICE ONLY(2) 三种输出模式；
//    - 同一异常快照连播 3 轮未变退避至 5.0s，异常变化立即清零退避并跳过冷却；
//    - 输出 audio_phase / buzz_pattern_id 供 04 TEST 监控页实时显示。
// ============================================================================
`default_nettype none

module alarm_audio_sched #(
    parameter integer GAP_MS            = 200,
    parameter integer COOL_SHORT_MS     = 2500,
    parameter integer COOL_LONG_MS      = 5000,
    parameter integer COOL_BUZZ_ONLY_MS = 1200,
    parameter integer CLEAR_DEBOUNCE_MS = 2000,
    parameter integer NEAR_COOLDOWN_MS  = 15000
) (
    input  wire       clk,
    input  wire       rst,
    input  wire       tick_1khz,          // 1 ms 节拍使能
    input  wire [3:0] alarm_level,        // 0 正常 / 1 注意 / 2 警告 / 3 故障
    input  wire [5:0] alarm_detail,       // {l_low, l_high, h_low, h_high, t_low, t_high}
    input  wire [2:0] fault_detail,       // {ls_fault, humi_fault, temp_fault}
    input  wire       cfg_buzz_en,        // 1 = 允许发声
    input  wire       cfg_global_mute,    // 1 = 0 延迟瞬时静音
    input  wire [1:0] cfg_audio_mode,     // 0 = DUAL, 1 = BUZZ ONLY, 2 = VOICE ONLY

    // 与 buzz_drv 握手
    input  wire       buzz_done,
    output reg        buzz_play,
    output reg  [3:0] buzz_pattern_id,

    // 与 audio_voice_player 握手
    input  wire       voice_done,
    output reg        voice_play,
    output wire       voice_abort_clip,   // P1 故障抢占提示（播完当前词条即停）
    output reg  [2:0] snap_event_type,    // 0=NONE,1=FAULT,2=MULTI,3=SINGLE,4=NEAR,5=CLEAR
    output reg  [2:0] snap_fault_detail,
    output reg  [5:0] snap_alarm_detail,

    // 诊断输出（供 04 TEST 监控页）
    output reg  [1:0] audio_phase         // 0=静音/空闲, 1=蜂鸣前奏, 2=语音播报, 3=冷却
);

    // 节奏编号（与 buzz_drv 对齐）
    localparam [3:0] PAT_NONE      = 4'd0;
    localparam [3:0] PAT_TEMP_HOT  = 4'd1;
    localparam [3:0] PAT_TEMP_COLD = 4'd2;
    localparam [3:0] PAT_HUMI      = 4'd3;
    localparam [3:0] PAT_LUX       = 4'd4;
    localparam [3:0] PAT_DUAL      = 4'd5;
    localparam [3:0] PAT_TRIPLE    = 4'd6;
    localparam [3:0] PAT_FAULT_SOS = 4'd7;
    localparam [3:0] PAT_CLEAR     = 4'd8;
    localparam [3:0] PAT_NEAR      = 4'd9;

    // 事件类型
    localparam [2:0] EVT_NONE   = 3'd0;
    localparam [2:0] EVT_FAULT  = 3'd1;
    localparam [2:0] EVT_MULTI  = 3'd2;
    localparam [2:0] EVT_SINGLE = 3'd3;
    localparam [2:0] EVT_NEAR   = 3'd4;
    localparam [2:0] EVT_CLEAR  = 3'd5;

    // 音频模式
    localparam [1:0] MODE_DUAL       = 2'd0;
    localparam [1:0] MODE_BUZZ_ONLY  = 2'd1;
    localparam [1:0] MODE_VOICE_ONLY = 2'd2;

    // 调度状态
    localparam [2:0] ST_IDLE  = 3'd0;
    localparam [2:0] ST_BUZZ  = 3'd1;
    localparam [2:0] ST_GAP   = 3'd2;
    localparam [2:0] ST_VOICE = 3'd3;
    localparam [2:0] ST_COOL  = 3'd4;

    // P0 硬静默条件
    wire hard_mute = cfg_global_mute || !cfg_buzz_en;

    // 实时异常分类
    wire has_fault = (fault_detail != 3'b000);
    wire t_bad     = alarm_detail[0] || alarm_detail[1];
    wire h_bad     = alarm_detail[2] || alarm_detail[3];
    wire l_bad     = alarm_detail[4] || alarm_detail[5];
    wire [1:0] bad_cnt = {1'b0, t_bad} + {1'b0, h_bad} + {1'b0, l_bad};
    wire has_alarm = (bad_cnt != 2'd0);
    wire has_p1_p3 = has_fault || has_alarm;

    wire [8:0] cur_key = {fault_detail, alarm_detail};

    // 根据当前状态计算 P1-P3 目标节奏与事件
    reg [3:0] cur_pat;
    reg [2:0] cur_evt;
    always @(*) begin
        cur_pat = PAT_NONE;
        cur_evt = EVT_NONE;
        if (has_fault) begin
            cur_pat = PAT_FAULT_SOS;
            cur_evt = EVT_FAULT;
        end else if (bad_cnt >= 2'd2) begin
            cur_pat = (bad_cnt == 2'd3) ? PAT_TRIPLE : PAT_DUAL;
            cur_evt = EVT_MULTI;
        end else if (bad_cnt == 2'd1) begin
            cur_evt = EVT_SINGLE;
            if (alarm_detail[0])
                cur_pat = PAT_TEMP_HOT;
            else if (alarm_detail[1])
                cur_pat = PAT_TEMP_COLD;
            else if (h_bad)
                cur_pat = PAT_HUMI;
            else
                cur_pat = PAT_LUX;
        end
    end

    // ---------------- P4 边沿事件追踪（2s 解除防抖 + 15s 注意区冷却）----------------
    reg        was_high_alarm;
    reg [13:0] clear_db_ms;
    reg        clear_pending;

    reg [3:0]  prev_level;
    reg [14:0] near_cool_ms;
    reg        near_pending;

    // ---------------- 主调度状态机 ----------------
    reg [2:0]  state;
    reg [13:0] timer_ms;
    reg [8:0]  snap_key;
    reg [8:0]  last_key;
    reg [1:0]  same_round_cnt;

    wire is_p4_snap = (snap_event_type == EVT_NEAR) || (snap_event_type == EVT_CLEAR);
    wire key_changed = (cur_key != snap_key);

    // P1 故障抢占：正在播非故障语音时请求播完当前词条即停
    assign voice_abort_clip = (state == ST_VOICE) && has_fault && (snap_event_type != EVT_FAULT);

    // 本轮冷却目标时长
    wire [13:0] cool_target_ms = (cfg_audio_mode == MODE_BUZZ_ONLY) ? COOL_BUZZ_ONLY_MS[13:0] :
                                 (same_round_cnt >= 2'd3)           ? COOL_LONG_MS[13:0]      :
                                                                      COOL_SHORT_MS[13:0];

    always @(posedge clk) begin
        if (rst) begin
            was_high_alarm    <= 1'b0;
            clear_db_ms       <= 14'd0;
            clear_pending     <= 1'b0;
            prev_level        <= 4'd0;
            near_cool_ms      <= 15'd0;
            near_pending      <= 1'b0;
            state             <= ST_IDLE;
            timer_ms          <= 14'd0;
            snap_key          <= 9'd0;
            last_key          <= 9'd0;
            same_round_cnt    <= 2'd0;
            buzz_play         <= 1'b0;
            buzz_pattern_id   <= PAT_NONE;
            voice_play        <= 1'b0;
            snap_event_type   <= EVT_NONE;
            snap_fault_detail <= 3'd0;
            snap_alarm_detail <= 6'd0;
            audio_phase       <= 2'd0;
        end else begin
            // ---- P4 追踪逻辑（即使在静音期也维持状态基线，防止取消静音后误报旧边沿）----
            prev_level <= alarm_level;

            if (alarm_level >= 4'd2) begin
                was_high_alarm <= 1'b1;
                clear_db_ms    <= 14'd0;
                clear_pending  <= 1'b0;
            end else if (was_high_alarm && (alarm_level == 4'd0)) begin
                if (tick_1khz) begin
                    if (clear_db_ms + 14'd1 >= CLEAR_DEBOUNCE_MS[13:0]) begin
                        was_high_alarm <= 1'b0;
                        clear_db_ms    <= 14'd0;
                        if (!hard_mute)
                            clear_pending <= 1'b1;
                    end else begin
                        clear_db_ms <= clear_db_ms + 14'd1;
                    end
                end
            end else begin
                clear_db_ms <= 14'd0;
            end

            if (tick_1khz && (near_cool_ms != 15'd0))
                near_cool_ms <= near_cool_ms - 15'd1;

            if (has_p1_p3) begin
                near_pending <= 1'b0;
            end else if ((prev_level == 4'd0) && (alarm_level == 4'd1) && (near_cool_ms == 15'd0)) begin
                near_cool_ms <= NEAR_COOLDOWN_MS[14:0];
                if (!hard_mute)
                    near_pending <= 1'b1;
            end

            // ---- P0 静默硬中断：0 延迟打断 ----
            if (hard_mute) begin
                state           <= ST_IDLE;
                timer_ms        <= 14'd0;
                buzz_play       <= 1'b0;
                voice_play      <= 1'b0;
                buzz_pattern_id <= PAT_NONE;
                audio_phase     <= 2'd0;
                clear_pending   <= 1'b0;
                near_pending    <= 1'b0;
                same_round_cnt  <= 2'd0;
                last_key        <= 9'd0;
            end else begin
                case (state)
                    ST_IDLE: begin
                        buzz_play   <= 1'b0;
                        voice_play  <= 1'b0;
                        audio_phase <= 2'd0;
                        timer_ms    <= 14'd0;

                        if (has_p1_p3) begin
                            snap_event_type   <= cur_evt;
                            snap_fault_detail <= fault_detail;
                            snap_alarm_detail <= alarm_detail;
                            snap_key          <= cur_key;
                            buzz_pattern_id   <= cur_pat;

                            if (cur_key == last_key) begin
                                if (same_round_cnt < 2'd3)
                                    same_round_cnt <= same_round_cnt + 2'd1;
                            end else begin
                                last_key       <= cur_key;
                                same_round_cnt <= 2'd1;
                            end

                            if (cfg_audio_mode == MODE_VOICE_ONLY) begin
                                voice_play  <= 1'b1;
                                audio_phase <= 2'd2;
                                state       <= ST_VOICE;
                            end else begin
                                buzz_play   <= 1'b1;
                                audio_phase <= 2'd1;
                                state       <= ST_BUZZ;
                            end
                        end else if (clear_pending) begin
                            clear_pending     <= 1'b0;
                            snap_event_type   <= EVT_CLEAR;
                            snap_fault_detail <= 3'd0;
                            snap_alarm_detail <= 6'd0;
                            snap_key          <= 9'd0;
                            last_key          <= 9'd0;
                            same_round_cnt    <= 2'd0;
                            buzz_pattern_id   <= PAT_CLEAR;

                            if (cfg_audio_mode == MODE_VOICE_ONLY) begin
                                voice_play  <= 1'b1;
                                audio_phase <= 2'd2;
                                state       <= ST_VOICE;
                            end else begin
                                buzz_play   <= 1'b1;
                                audio_phase <= 2'd1;
                                state       <= ST_BUZZ;
                            end
                        end else if (near_pending) begin
                            near_pending      <= 1'b0;
                            snap_event_type   <= EVT_NEAR;
                            snap_fault_detail <= 3'd0;
                            snap_alarm_detail <= 6'd0;
                            snap_key          <= 9'd0;
                            buzz_pattern_id   <= PAT_NEAR;

                            if (cfg_audio_mode == MODE_VOICE_ONLY) begin
                                voice_play  <= 1'b1;
                                audio_phase <= 2'd2;
                                state       <= ST_VOICE;
                            end else begin
                                buzz_play   <= 1'b1;
                                audio_phase <= 2'd1;
                                state       <= ST_BUZZ;
                            end
                        end else begin
                            buzz_pattern_id <= PAT_NONE;
                            snap_event_type <= EVT_NONE;
                            last_key        <= 9'd0;
                            same_round_cnt  <= 2'd0;
                        end
                    end

                    ST_BUZZ: begin
                        buzz_play   <= 1'b1;
                        voice_play  <= 1'b0;
                        audio_phase <= 2'd1;

                        // P1 故障抢占非故障蜂鸣前奏
                        if (has_fault && (snap_event_type != EVT_FAULT)) begin
                            buzz_play   <= 1'b0;
                            audio_phase <= 2'd0;
                            state       <= ST_IDLE;
                        end else if (buzz_done) begin
                            buzz_play <= 1'b0;
                            if (cfg_audio_mode == MODE_BUZZ_ONLY) begin
                                if (is_p4_snap || !has_p1_p3 || key_changed) begin
                                    audio_phase <= 2'd0;
                                    state       <= ST_IDLE;
                                end else begin
                                    timer_ms    <= 14'd0;
                                    audio_phase <= 2'd3;
                                    state       <= ST_COOL;
                                end
                            end else begin
                                timer_ms    <= 14'd0;
                                audio_phase <= 2'd1;
                                state       <= ST_GAP;
                            end
                        end
                    end

                    ST_GAP: begin
                        buzz_play   <= 1'b0;
                        voice_play  <= 1'b0;
                        audio_phase <= 2'd1;

                        if (has_fault && (snap_event_type != EVT_FAULT)) begin
                            audio_phase <= 2'd0;
                            state       <= ST_IDLE;
                        end else if (tick_1khz) begin
                            if (timer_ms + 14'd1 >= GAP_MS[13:0]) begin
                                timer_ms    <= 14'd0;
                                voice_play  <= 1'b1;
                                audio_phase <= 2'd2;
                                state       <= ST_VOICE;
                            end else begin
                                timer_ms <= timer_ms + 14'd1;
                            end
                        end
                    end

                    ST_VOICE: begin
                        buzz_play   <= 1'b0;
                        voice_play  <= 1'b1;
                        audio_phase <= 2'd2;

                        if (voice_done) begin
                            voice_play <= 1'b0;
                            if (is_p4_snap || !has_p1_p3 || key_changed) begin
                                // P4 单次事件、异常已消除、或中途异常变化 → 跳过冷却
                                audio_phase <= 2'd0;
                                state       <= ST_IDLE;
                            end else begin
                                timer_ms    <= 14'd0;
                                audio_phase <= 2'd3;
                                state       <= ST_COOL;
                            end
                        end
                    end

                    ST_COOL: begin
                        buzz_play   <= 1'b0;
                        voice_play  <= 1'b0;
                        audio_phase <= 2'd3;

                        if (!has_p1_p3 || key_changed) begin
                            // 异常消除或异常状态变化 → 立即退出冷却
                            timer_ms    <= 14'd0;
                            audio_phase <= 2'd0;
                            state       <= ST_IDLE;
                        end else if (tick_1khz) begin
                            if (timer_ms + 14'd1 >= cool_target_ms) begin
                                timer_ms    <= 14'd0;
                                audio_phase <= 2'd0;
                                state       <= ST_IDLE;
                            end else begin
                                timer_ms <= timer_ms + 14'd1;
                            end
                        end
                    end

                    default: begin
                        state       <= ST_IDLE;
                        buzz_play   <= 1'b0;
                        voice_play  <= 1'b0;
                        audio_phase <= 2'd0;
                    end
                endcase
            end
        end
    end

endmodule

`default_nettype wire

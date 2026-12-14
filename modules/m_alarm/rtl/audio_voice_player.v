// ============================================================================
//  modules/m_alarm/rtl/audio_voice_player.v —— 3.5 mm 双语女声拼句 + 无卡警笛兜底
//
//  阶段 9B 新增：
//    1) 主模式（ddr_voice_ready == 1）：
//       - 片上 128x40-bit 词条索引表（由 fat32_store 加载 VOICE.BIN 前 1 KB 装填）；
//       - 动态 32 槽拼句队列：按 故障/越限 + 实时数值（串行 Double-Dabble 转 BCD，零除法）
//         自动拼接中/英完整语音播报序列；
//       - 通过 ddr2_frame_hub 单 Burst 读口按 16 kHz 读取 8-bit PCM 喂给 aud_pwm_drv；
//    2) 兜底模式（ddr_voice_ready == 0）：
//       - 拔卡或缺 VOICE.BIN 时自动无缝切换至片上 DDS 多音调/扫频警笛合成器；
//    3) 支持 P0 静默立即归零与 P1 故障抢占（当前词条播完即停）。
// ============================================================================
`default_nettype none

module audio_voice_player #(
    parameter integer CLK_HZ           = 100_000_000,
    parameter integer SAMPLE_RATE      = 16000,
    parameter integer RAMP_STEP_CYCLES = 1562
) (
    input  wire               clk,
    input  wire               rst,
    // 来自 alarm_audio_sched 的握手与事件快照
    input  wire               voice_play,
    input  wire               voice_abort_clip,
    input  wire        [2:0]  snap_event_type,    // 1=FAULT,2=MULTI,3=SINGLE,4=NEAR,5=CLEAR
    input  wire        [2:0]  snap_fault_detail,  // {ls_fault, humi_fault, temp_fault}
    input  wire        [5:0]  snap_alarm_detail,  // {l_low,l_high,h_low,h_high,t_low,t_high}
    input  wire               cfg_lang_zh,        // 0=英文女声, 1=中文女声
    input  wire        [1:0]  cfg_audio_mode,     // 2=VOICE ONLY（开头插电子提示音）
    // 实时环境数值（用于语音数值播报）
    input  wire signed [15:0] temp_x10,
    input  wire        [15:0] humi_x10,
    input  wire        [15:0] lux,
    // 来自 fat32_store 的 VOICE.BIN 索引写口与就绪标志
    input  wire               voice_idx_we,
    input  wire        [6:0]  voice_idx_addr,
    input  wire        [63:0] voice_idx_data,     // {len_bytes[31:0], offset_burst[31:0]}
    input  wire               ddr_voice_ready,
    // 对接 ddr2_frame_hub 的单 Burst 读口（100 MHz 域）
    output reg                aud_rd_req,
    output reg         [26:0] aud_rd_addr,
    input  wire               aud_rd_ack,
    input  wire        [127:0] aud_rd_data,
    // 回传 alarm_audio_sched 与 04 TEST 诊断
    output reg                voice_done,
    output reg         [6:0]  voice_clip_id,
    output wire               voice_fallback,
    // 3.5 mm PWM 输出（sys_top.v 中三态开漏连接 AUD_PWM）
    output wire               aud_pwm_bit,
    output wire               aud_sd
);

    `include "voice_clip_ids.vh"

    localparam [26:0] VOICE_DDR_BASE = 27'h0C0_0000;
    localparam integer SAMPLE_DIV    = (CLK_HZ / SAMPLE_RATE < 4) ? 4 : (CLK_HZ / SAMPLE_RATE);

    localparam [2:0] EVT_NONE   = 3'd0;
    localparam [2:0] EVT_FAULT  = 3'd1;
    localparam [2:0] EVT_MULTI  = 3'd2;
    localparam [2:0] EVT_SINGLE = 3'd3;
    localparam [2:0] EVT_NEAR   = 3'd4;
    localparam [2:0] EVT_CLEAR  = 3'd5;

    assign voice_fallback = !ddr_voice_ready;

    // ========================================================================
    // 1. 词条索引表（128 x 40-bit：offset_burst[19:0] + len_bytes[19:0]）
    // ========================================================================
    (* ram_style = "distributed" *) reg [39:0] idx_ram [0:127];

    always @(posedge clk) begin
        if (voice_idx_we)
            idx_ram[voice_idx_addr] <= {voice_idx_data[51:32], voice_idx_data[19:0]};
    end

    // ========================================================================
    // 2. 动态拼句队列（32 槽）+ 串行 Double-Dabble BCD 转换器
    // ========================================================================
    reg [6:0]  clip_q [0:31];
    reg [5:0]  q_len;
    reg [5:0]  q_rd;

    // 锁存本轮播报参数
    reg        lat_lang_zh;
    reg [1:0]  lat_audio_mode;
    reg [2:0]  lat_evt;
    reg [2:0]  lat_fault;
    reg [5:0]  lat_detail;
    reg signed [15:0] lat_temp;
    reg [15:0] lat_humi;
    reg [15:0] lat_lux;

    // 拼句器辅助寄存器
    reg [1:0]  bld_ch;         // 0=T, 1=H, 2=L
    reg [3:0]  bld_sub;
    reg        bcd_neg;
    reg        bcd_has_frac;
    reg [13:0] bcd_bin;
    reg [19:0] bcd_digits;     // 5 BCD digits: [19:16]=d4(unused), [15:12]=d3, [11:8]=d2, [7:4]=d1, [3:0]=d0
    reg [3:0]  bcd_step;
    reg [3:0]  val_d3, val_d2, val_d1, val_d0, val_df;

    // 语言偏移辅助函数（0..21 共有词条中英同偏移）
    function [6:0] lang_clip;
        input [6:0] zh_id;
        input       is_zh;
        begin
            lang_clip = is_zh ? zh_id : (zh_id + VOICE_EN_OFFSET);
        end
    endfunction

    // Double-Dabble 单步组合逻辑（14-bit -> 5 BCD digits）
    wire [19:0] dd_adj = {
        (bcd_digits[19:16] >= 4'd5) ? (bcd_digits[19:16] + 4'd3) : bcd_digits[19:16],
        (bcd_digits[15:12] >= 4'd5) ? (bcd_digits[15:12] + 4'd3) : bcd_digits[15:12],
        (bcd_digits[11:8]  >= 4'd5) ? (bcd_digits[11:8]  + 4'd3) : bcd_digits[11:8],
        (bcd_digits[7:4]   >= 4'd5) ? (bcd_digits[7:4]   + 4'd3) : bcd_digits[7:4],
        (bcd_digits[3:0]   >= 4'd5) ? (bcd_digits[3:0]   + 4'd3) : bcd_digits[3:0]
    };

    // 队列压栈任务
    task push_clip;
        input [6:0] cid;
        begin
            if (q_len < 6'd32) begin
                clip_q[q_len[4:0]] <= cid;
                q_len              <= q_len + 6'd1;
            end
        end
    endtask

    // ========================================================================
    // 3. 主播放 FSM（DDR2 语音主模式 + 片上 DDS 警笛兜底模式）
    // ========================================================================
    localparam [3:0] ST_IDLE       = 4'd0;
    localparam [3:0] ST_BLD_HDR    = 4'd1;
    localparam [3:0] ST_BLD_FAULT  = 4'd2;
    localparam [3:0] ST_BLD_CH     = 4'd3;
    localparam [3:0] ST_BLD_BCD    = 4'd4;
    localparam [3:0] ST_BLD_NUM    = 4'd5;
    localparam [3:0] ST_CLIP_INIT  = 4'd6;
    localparam [3:0] ST_DDR_REQ    = 4'd7;
    localparam [3:0] ST_DDR_WAIT   = 4'd8;
    localparam [3:0] ST_PLAY_PCM   = 4'd9;
    localparam [3:0] ST_SIREN      = 4'd10;
    localparam [3:0] ST_FINISH     = 4'd11;

    reg [3:0]   state;
    reg         voice_play_d;
    reg [19:0]  cur_burst_idx;
    reg [19:0]  cur_rem_bytes;
    reg [127:0] burst_buf;
    reg [3:0]   burst_byte_ix;
    reg [15:0]  sample_div_cnt;
    reg         audio_en;
    reg [7:0]   pcm_sample;

    // 片上 DDS 警笛合成器寄存器（16 kHz 更新）
    reg [15:0]  siren_sample_cnt;
    reg [15:0]  siren_total_samples;
    reg [15:0]  dds_phase;
    reg [15:0]  dds_step; // step = freq_hz * 65536 / 16000 ≈ freq_hz * 4.096

    // 根据事件类型计算警笛当前步进与门控（零乘法器）
    reg [15:0] siren_step_w;
    reg        siren_gate_w;
    always @(*) begin
        siren_step_w = 16'd4096; // ~1000 Hz
        siren_gate_w = 1'b1;
        case (lat_evt)
            EVT_FAULT: begin
                // SOS 电子音调（9 段，每段 1600 采样 = 100ms）
                siren_step_w = 16'd4500; // ~1100 Hz
                siren_gate_w = !siren_sample_cnt[10]; // 快速切分节拍
            end
            EVT_MULTI: begin
                // 双音急促交替 1800 Hz / 1200 Hz
                siren_step_w = siren_sample_cnt[11] ? 16'd7373 : 16'd4915;
                siren_gate_w = 1'b1;
            end
            EVT_SINGLE: begin
                if (lat_detail[0]) begin
                    // 高温：800 -> 2400 Hz 向上扫频
                    siren_step_w = 16'd3277 + {2'b00, siren_sample_cnt[13:0] >> 1};
                    siren_gate_w = 1'b1;
                end else if (lat_detail[1]) begin
                    // 低温：600 / 450 Hz 慢交替
                    siren_step_w = siren_sample_cnt[12] ? 16'd2458 : 16'd1843;
                    siren_gate_w = 1'b1;
                end else if (lat_detail[2] || lat_detail[3]) begin
                    // 湿度：1200 -> 1600 Hz 双音
                    siren_step_w = siren_sample_cnt[12] ? 16'd6554 : 16'd4915;
                    siren_gate_w = 1'b1;
                end else begin
                    // 光照：2000 Hz 双短音
                    siren_step_w = 16'd8192;
                    siren_gate_w = !siren_sample_cnt[11];
                end
            end
            EVT_CLEAR: begin
                // 解除确认上行三音 C5(523Hz) -> E5(659Hz) -> G5(784Hz)
                if (siren_sample_cnt < 16'd2400)
                    siren_step_w = 16'd2142;
                else if (siren_sample_cnt < 16'd4800)
                    siren_step_w = 16'd2699;
                else
                    siren_step_w = 16'd3211;
                siren_gate_w = 1'b1;
            end
            default: begin
                // EVT_NEAR: 柔和 1046 Hz 提示音
                siren_step_w = 16'd4284;
                siren_gate_w = 1'b1;
            end
        endcase
    end

    // 当前通道是否需要播报越限数值
    wire ch_t_active = lat_detail[0] || lat_detail[1];
    wire ch_h_active = lat_detail[2] || lat_detail[3];
    wire ch_l_active = lat_detail[4] || lat_detail[5];

    always @(posedge clk) begin
        if (rst) begin
            state               <= ST_IDLE;
            voice_play_d        <= 1'b0;
            q_len               <= 6'd0;
            q_rd                <= 6'd0;
            lat_lang_zh         <= 1'b0;
            lat_audio_mode      <= 2'd0;
            lat_evt             <= EVT_NONE;
            lat_fault           <= 3'd0;
            lat_detail          <= 6'd0;
            lat_temp            <= 16'sd0;
            lat_humi            <= 16'd0;
            lat_lux             <= 16'd0;
            bld_ch              <= 2'd0;
            bld_sub             <= 4'd0;
            bcd_neg             <= 1'b0;
            bcd_has_frac        <= 1'b0;
            bcd_bin             <= 14'd0;
            bcd_digits          <= 20'd0;
            bcd_step            <= 4'd0;
            val_d3              <= 4'd0;
            val_d2              <= 4'd0;
            val_d1              <= 4'd0;
            val_d0              <= 4'd0;
            val_df              <= 4'd0;
            cur_burst_idx       <= 20'd0;
            cur_rem_bytes       <= 20'd0;
            burst_buf           <= 128'd0;
            burst_byte_ix       <= 4'd0;
            sample_div_cnt      <= 16'd0;
            audio_en            <= 1'b0;
            pcm_sample          <= 8'd128;
            aud_rd_req          <= 1'b0;
            aud_rd_addr         <= VOICE_DDR_BASE;
            voice_done          <= 1'b0;
            voice_clip_id       <= 7'd0;
            siren_sample_cnt    <= 16'd0;
            siren_total_samples <= 16'd0;
            dds_phase           <= 16'd0;
            dds_step            <= 16'd0;
        end else begin
            voice_play_d <= voice_play;
            aud_rd_req   <= 1'b0;
            voice_done   <= 1'b0;

            // P0 静默或调度器撤回 voice_play：立即归零停止
            if (!voice_play) begin
                state      <= ST_IDLE;
                audio_en   <= 1'b0;
                pcm_sample <= 8'd128;
            end else begin
                case (state)
                    ST_IDLE: begin
                        audio_en   <= 1'b0;
                        pcm_sample <= 8'd128;
                        if (voice_play && !voice_play_d) begin
                            lat_lang_zh    <= cfg_lang_zh;
                            lat_audio_mode <= cfg_audio_mode;
                            lat_evt        <= snap_event_type;
                            lat_fault      <= snap_fault_detail;
                            lat_detail     <= snap_alarm_detail;
                            lat_temp       <= temp_x10;
                            lat_humi       <= humi_x10;
                            lat_lux        <= lux;
                            q_len          <= 6'd0;
                            q_rd           <= 6'd0;
                            bld_ch         <= 2'd0;
                            bld_sub        <= 4'd0;

                            if (!ddr_voice_ready) begin
                                // 无卡/缺 VOICE.BIN：无缝切入片上多音调警笛兜底
                                siren_sample_cnt <= 16'd0;
                                sample_div_cnt   <= 16'd0;
                                dds_phase        <= 16'd0;
                                case (snap_event_type)
                                    EVT_FAULT:  siren_total_samples <= 16'd14400; // 0.90s
                                    EVT_MULTI:  siren_total_samples <= 16'd12800; // 0.80s
                                    EVT_SINGLE: siren_total_samples <= 16'd11200; // 0.70s
                                    EVT_CLEAR:  siren_total_samples <= 16'd7200;  // 0.45s
                                    default:    siren_total_samples <= 16'd3200;  // 0.20s
                                endcase
                                audio_en <= 1'b1;
                                state    <= ST_SIREN;
                            end else begin
                                state <= ST_BLD_HDR;
                            end
                        end
                    end

                    // ---- 阶段 1：拼装事件前缀 ----
                    ST_BLD_HDR: begin
                        if (bld_sub == 4'd0) begin
                            if (lat_audio_mode == 2'd2)
                                push_clip(CLIP_CHIME);
                            bld_sub <= 4'd1;
                        end else begin
                            bld_sub <= 4'd0;
                            case (lat_evt)
                                EVT_CLEAR: begin
                                    push_clip(lang_clip(CLIP_ZH_CLEAR, lat_lang_zh));
                                    state <= ST_CLIP_INIT;
                                end
                                EVT_NEAR: begin
                                    push_clip(lang_clip(CLIP_ZH_NEAR, lat_lang_zh));
                                    state <= ST_CLIP_INIT;
                                end
                                EVT_FAULT: begin
                                    push_clip(lang_clip(CLIP_ZH_FAULT, lat_lang_zh));
                                    bld_ch <= 2'd0;
                                    state  <= ST_BLD_FAULT;
                                end
                                EVT_MULTI: begin
                                    push_clip(lang_clip(CLIP_ZH_MULTI, lat_lang_zh));
                                    bld_ch <= 2'd0;
                                    state  <= ST_BLD_CH;
                                end
                                EVT_SINGLE: begin
                                    push_clip(lang_clip(CLIP_ZH_WARN, lat_lang_zh));
                                    bld_ch <= 2'd0;
                                    state  <= ST_BLD_CH;
                                end
                                default: begin
                                    state <= ST_FINISH;
                                end
                            endcase
                        end
                    end

                    // ---- 阶段 2：拼装故障明细（温→湿→光）----
                    ST_BLD_FAULT: begin
                        if (bld_ch == 2'd0) begin
                            if (lat_fault[0]) push_clip(lang_clip(CLIP_ZH_TEMP_OFF, lat_lang_zh));
                            bld_ch <= 2'd1;
                        end else if (bld_ch == 2'd1) begin
                            if (lat_fault[1]) push_clip(lang_clip(CLIP_ZH_HUMI_OFF, lat_lang_zh));
                            bld_ch <= 2'd2;
                        end else begin
                            if (lat_fault[2]) push_clip(lang_clip(CLIP_ZH_LUX_OFF, lat_lang_zh));
                            state <= ST_CLIP_INIT;
                        end
                    end

                    // ---- 阶段 3：逐通道（温→湿→光）拼装越限状态 + 准备 BCD 数值 ----
                    ST_BLD_CH: begin
                        if (bld_ch == 2'd0) begin
                            if (!ch_t_active) begin
                                bld_ch  <= 2'd1;
                                bld_sub <= 4'd0;
                            end else if (bld_sub == 4'd0) begin
                                push_clip(lang_clip(lat_detail[0] ? CLIP_ZH_TEMP_HI : CLIP_ZH_TEMP_LO, lat_lang_zh));
                                bld_sub <= 4'd1;
                            end else begin
                                push_clip(lang_clip(CLIP_ZH_CUR_TEMP, lat_lang_zh));
                                bcd_neg      <= (lat_temp < 16'sd0);
                                bcd_has_frac <= 1'b1;
                                bcd_bin      <= (lat_temp < 16'sd0) ? (-lat_temp[13:0]) : lat_temp[13:0];
                                bcd_digits   <= 20'd0;
                                bcd_step     <= 4'd0;
                                bld_sub      <= 4'd0;
                                state        <= ST_BLD_BCD;
                            end
                        end else if (bld_ch == 2'd1) begin
                            if (!ch_h_active) begin
                                bld_ch  <= 2'd2;
                                bld_sub <= 4'd0;
                            end else if (bld_sub == 4'd0) begin
                                push_clip(lang_clip(lat_detail[2] ? CLIP_ZH_HUMI_HI : CLIP_ZH_HUMI_LO, lat_lang_zh));
                                bld_sub <= 4'd1;
                            end else if (bld_sub == 4'd1) begin
                                push_clip(lang_clip(CLIP_ZH_CUR_HUMI, lat_lang_zh));
                                bld_sub <= 4'd2;
                            end else begin
                                if (lat_lang_zh)
                                    push_clip(CLIP_ZH_UNIT_PCT); // 中文“百分之”在数字前
                                bcd_neg      <= 1'b0;
                                bcd_has_frac <= 1'b1;
                                bcd_bin      <= lat_humi[13:0];
                                bcd_digits   <= 20'd0;
                                bcd_step     <= 4'd0;
                                bld_sub      <= 4'd0;
                                state        <= ST_BLD_BCD;
                            end
                        end else if (bld_ch == 2'd2) begin
                            if (!ch_l_active) begin
                                state <= ST_CLIP_INIT;
                            end else if (bld_sub == 4'd0) begin
                                push_clip(lang_clip(lat_detail[4] ? CLIP_ZH_LUX_HI : CLIP_ZH_LUX_LO, lat_lang_zh));
                                bld_sub <= 4'd1;
                            end else begin
                                push_clip(lang_clip(CLIP_ZH_CUR_LUX, lat_lang_zh));
                                bcd_neg      <= 1'b0;
                                bcd_has_frac <= 1'b0;
                                bcd_bin      <= (lat_lux > 16'd9999) ? 14'd9999 : lat_lux[13:0];
                                bcd_digits   <= 20'd0;
                                bcd_step     <= 4'd0;
                                bld_sub      <= 4'd0;
                                state        <= ST_BLD_BCD;
                            end
                        end else begin
                            state <= ST_CLIP_INIT;
                        end
                    end

                    // ---- 阶段 4：14 拍串行 Double-Dabble 转 BCD（零除法）----
                    ST_BLD_BCD: begin
                        bcd_digits <= {dd_adj[18:0], bcd_bin[13]};
                        bcd_bin    <= {bcd_bin[12:0], 1'b0};
                        if (bcd_step == 4'd13) begin
                            if (bcd_has_frac) begin
                                // 原始值为 x10：最高 4 位为整数 d3..d0，最低位为十分位 df
                                val_d3 <= dd_adj[18:15];
                                val_d2 <= dd_adj[14:11];
                                val_d1 <= dd_adj[10:7];
                                val_d0 <= dd_adj[6:3];
                                val_df <= {dd_adj[2:0], bcd_bin[13]};
                            end else begin
                                // 原始值为整数：直接取 d3..d0
                                val_d3 <= dd_adj[14:11];
                                val_d2 <= dd_adj[10:7];
                                val_d1 <= dd_adj[6:3];
                                val_d0 <= {dd_adj[2:0], bcd_bin[13]};
                                val_df <= 4'd0;
                            end
                            bld_sub <= 4'd0;
                            state   <= ST_BLD_NUM;
                        end else begin
                            bcd_step <= bcd_step + 4'd1;
                        end
                    end

                    // ---- 阶段 5：按中/英语法将 BCD 数字压入队列 + 压入单位 ----
                    ST_BLD_NUM: begin
                        case (bld_sub)
                            4'd0: begin // 负号
                                if (bcd_neg) push_clip(lang_clip(CLIP_ZH_MINUS, lat_lang_zh));
                                bld_sub <= 4'd1;
                            end
                            4'd1: begin // 千位数字
                                if (val_d3 != 4'd0)
                                    push_clip((lat_lang_zh ? CLIP_ZH_D0 : CLIP_EN_D0) + {3'd0, val_d3});
                                bld_sub <= 4'd2;
                            end
                            4'd2: begin // 千单位
                                if (val_d3 != 4'd0)
                                    push_clip(lat_lang_zh ? CLIP_ZH_THOUSAND : CLIP_EN_THOUSAND);
                                bld_sub <= 4'd3;
                            end
                            4'd3: begin // 百位数字（中文含补零）
                                if (val_d2 != 4'd0)
                                    push_clip((lat_lang_zh ? CLIP_ZH_D0 : CLIP_EN_D0) + {3'd0, val_d2});
                                else if (lat_lang_zh && (val_d3 != 4'd0) && ((val_d1 != 4'd0) || (val_d0 != 4'd0)))
                                    push_clip(CLIP_ZH_D0);
                                bld_sub <= 4'd4;
                            end
                            4'd4: begin // 百单位
                                if (val_d2 != 4'd0)
                                    push_clip(lat_lang_zh ? CLIP_ZH_HUNDRED : CLIP_EN_HUNDRED);
                                bld_sub <= 4'd5;
                            end
                            4'd5: begin // 十位数字
                                if (lat_lang_zh) begin
                                    if (val_d1 != 4'd0) begin
                                        if (!((val_d3 == 4'd0) && (val_d2 == 4'd0) && (val_d1 == 4'd1)))
                                            push_clip(CLIP_ZH_D0 + {3'd0, val_d1});
                                    end else if ((val_d2 != 4'd0) && (val_d0 != 4'd0)) begin
                                        push_clip(CLIP_ZH_D0);
                                    end
                                end else begin
                                    if (val_d1 == 4'd1)
                                        push_clip(CLIP_EN_N10 + {3'd0, val_d0}); // ten..nineteen
                                    else if (val_d1 >= 4'd2)
                                        push_clip(CLIP_EN_N20 + {3'd0, (val_d1 - 4'd2)}); // twenty..ninety
                                end
                                bld_sub <= 4'd6;
                            end
                            4'd6: begin // 中文“十”单位
                                if (lat_lang_zh && (val_d1 != 4'd0))
                                    push_clip(CLIP_ZH_TEN);
                                bld_sub <= 4'd7;
                            end
                            4'd7: begin // 个位数字
                                if (lat_lang_zh) begin
                                    if ((val_d0 != 4'd0) || ((val_d3 == 4'd0) && (val_d2 == 4'd0) && (val_d1 == 4'd0)))
                                        push_clip(CLIP_ZH_D0 + {3'd0, val_d0});
                                end else begin
                                    if (val_d1 != 4'd1) begin
                                        if ((val_d0 != 4'd0) || ((val_d3 == 4'd0) && (val_d2 == 4'd0) && (val_d1 == 4'd0)))
                                            push_clip(CLIP_EN_D0 + {3'd0, val_d0});
                                    end
                                end
                                bld_sub <= 4'd8;
                            end
                            4'd8: begin // 小数点
                                if (bcd_has_frac && (val_df != 4'd0))
                                    push_clip(lang_clip(CLIP_ZH_POINT, lat_lang_zh));
                                bld_sub <= 4'd9;
                            end
                            4'd9: begin // 十分位
                                if (bcd_has_frac && (val_df != 4'd0))
                                    push_clip((lat_lang_zh ? CLIP_ZH_D0 : CLIP_EN_D0) + {3'd0, val_df});
                                bld_sub <= 4'd10;
                            end
                            default: begin // 单位 + 跳下一通道
                                if (bld_ch == 2'd0)
                                    push_clip(lang_clip(CLIP_ZH_UNIT_C, lat_lang_zh));
                                else if (bld_ch == 2'd1 && !lat_lang_zh)
                                    push_clip(CLIP_EN_UNIT_PCT);
                                else if (bld_ch == 2'd2)
                                    push_clip(lang_clip(CLIP_ZH_UNIT_LUX, lat_lang_zh));

                                bld_sub <= 4'd0;
                                if (bld_ch == 2'd2) begin
                                    state <= ST_CLIP_INIT;
                                end else begin
                                    bld_ch <= bld_ch + 2'd1;
                                    state  <= ST_BLD_CH;
                                end
                            end
                        endcase
                    end

                    // ---- 阶段 6：从队列取下一词条并查表 ----
                    ST_CLIP_INIT: begin
                        if ((q_rd >= q_len) || (q_rd > 6'd0 && voice_abort_clip)) begin
                            audio_en <= 1'b0;
                            state    <= ST_FINISH;
                        end else begin
                            voice_clip_id <= clip_q[q_rd[4:0]];
                            cur_burst_idx <= idx_ram[clip_q[q_rd[4:0]]][19:0];
                            cur_rem_bytes <= idx_ram[clip_q[q_rd[4:0]]][39:20];
                            q_rd          <= q_rd + 6'd1;
                            audio_en      <= 1'b1;
                            state         <= ST_DDR_REQ;
                        end
                    end

                    ST_DDR_REQ: begin
                        if (cur_rem_bytes == 20'd0) begin
                            state <= ST_CLIP_INIT;
                        end else begin
                            aud_rd_req  <= 1'b1;
                            aud_rd_addr <= VOICE_DDR_BASE + {4'd0, cur_burst_idx, 3'b000};
                            state       <= ST_DDR_WAIT;
                        end
                    end

                    ST_DDR_WAIT: begin
                        if (aud_rd_ack) begin
                            burst_buf      <= aud_rd_data;
                            burst_byte_ix  <= 4'd0;
                            sample_div_cnt <= 16'd0;
                            pcm_sample     <= aud_rd_data[7:0];
                            cur_burst_idx  <= cur_burst_idx + 20'd1;
                            state          <= ST_PLAY_PCM;
                        end
                    end

                    ST_PLAY_PCM: begin
                        if (sample_div_cnt + 16'd1 >= SAMPLE_DIV[15:0]) begin
                            sample_div_cnt <= 16'd0;
                            if (cur_rem_bytes <= 20'd1) begin
                                cur_rem_bytes <= 20'd0;
                                state         <= ST_CLIP_INIT;
                            end else begin
                                cur_rem_bytes <= cur_rem_bytes - 20'd1;
                                if (burst_byte_ix == 4'd15) begin
                                    state <= ST_DDR_REQ;
                                end else begin
                                    burst_byte_ix <= burst_byte_ix + 4'd1;
                                    burst_buf     <= {8'd128, burst_buf[127:8]};
                                    pcm_sample    <= burst_buf[15:8];
                                end
                            end
                        end else begin
                            sample_div_cnt <= sample_div_cnt + 16'd1;
                        end
                    end

                    // ---- 无卡兜底：片上 DDS 多音调警笛 ----
                    ST_SIREN: begin
                        if (sample_div_cnt + 16'd1 >= SAMPLE_DIV[15:0]) begin
                            sample_div_cnt <= 16'd0;
                            dds_phase      <= dds_phase + siren_step_w;
                            // 三角/方波混合柔和音色，避免刺耳直流偏置
                            if (!siren_gate_w)
                                pcm_sample <= 8'd128;
                            else
                                pcm_sample <= dds_phase[15] ? 8'd200 : 8'd56;

                            if (siren_sample_cnt + 16'd1 >= siren_total_samples) begin
                                audio_en <= 1'b0;
                                state    <= ST_FINISH;
                            end else begin
                                siren_sample_cnt <= siren_sample_cnt + 16'd1;
                            end
                        end else begin
                            sample_div_cnt <= sample_div_cnt + 16'd1;
                        end
                    end

                    ST_FINISH: begin
                        audio_en   <= 1'b0;
                        pcm_sample <= 8'd128;
                        voice_done <= 1'b1;
                        state      <= ST_IDLE;
                    end

                    default: begin
                        state <= ST_IDLE;
                    end
                endcase
            end
        end
    end

    // ========================================================================
    // 4. 3.5 mm PWM + 防爆音软斜坡驱动
    // ========================================================================
    aud_pwm_drv #(
        .RAMP_STEP_CYCLES (RAMP_STEP_CYCLES)
    ) u_aud_pwm (
        .clk         (clk),
        .rst         (rst),
        .audio_en    (audio_en),
        .pcm_sample  (pcm_sample),
        .aud_pwm_bit (aud_pwm_bit),
        .aud_sd      (aud_sd)
    );

endmodule

`default_nettype wire

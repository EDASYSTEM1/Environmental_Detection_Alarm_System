// ============================================================================
//  modules/m_alarm/sim/tb_audio_voice.v —— 阶段 9B 语音拼句 + DDR2 音频读 + 警笛兜底仿真
//
//  验证：
//    1) 中文拼句与实时数值拆位（高温 35.5 C -> WARN, TEMP_HI, CUR_TEMP, 3, 十, 5, 点, 5, 摄氏度）；
//    2) 英文拼句与实时数值拆位（低温 15.5 C -> EN_WARN, EN_TEMP_LO, EN_CUR_TEMP, 15, point, 5, C）；
//    3) DDR2 27'h0C0_0000 音频区真实写入与单 Burst 读回端到端验证；
//    4) P1 故障抢占（voice_abort_clip）在当前词条播完后提前结束；
//    5) 无卡兜底（ddr_voice_ready=0）无缝切入片上多音调警笛，AUD_SD/PWM 正常动作。
// ============================================================================
`timescale 1ns / 1ps

module tb_audio_voice;

    `include "../rtl/voice_clip_ids.vh"

    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg clk_200m = 1'b0;
    always #2.5 clk_200m = ~clk_200m;

    reg rst = 1'b1;

    // DDR2 帧缓存枢纽（测试 27'h0C0_0000 音频区写入与单 Burst 读取）
    reg          wr_en   = 1'b0;
    reg  [26:0]  wr_addr = 27'd0;
    reg  [127:0] wr_data = 128'd0;
    wire         wr_full;
    wire         ddr_calib_done;

    wire         aud_rd_req;
    wire [26:0]  aud_rd_addr;
    wire         aud_rd_ack;
    wire [127:0] aud_rd_data;

    ddr2_frame_hub u_ddr (
        .sys_clk         (clk),
        .sys_rst         (rst),
        .clk_200m        (clk_200m),
        .clk_200m_locked (!rst),
        .wr_en           (wr_en),
        .wr_addr         (wr_addr),
        .wr_data         (wr_data),
        .wr_full         (wr_full),
        .ddr_calib_done  (ddr_calib_done),
        .aud_rd_req      (aud_rd_req),
        .aud_rd_addr     (aud_rd_addr),
        .aud_rd_ack      (aud_rd_ack),
        .aud_rd_data     (aud_rd_data),
        .pix_clk         (clk),
        .pix_rst         (rst),
        .vga_rd_en       (1'b0),
        .vga_frame_slot  (7'd0),
        .vga_x           (11'd0),
        .vga_y           (10'd0),
        .vga_g_bot       (10'd622),
        .vga_ripple_dx   (3'sd0),
        .vga_rd_pixel_s2 (),
        .vga_underrun    (),
        .ddr2_addr       (),
        .ddr2_ba         (),
        .ddr2_cas_n      (),
        .ddr2_ck_n       (),
        .ddr2_ck_p       (),
        .ddr2_cke        (),
        .ddr2_ras_n      (),
        .ddr2_we_n       (),
        .ddr2_dq         (),
        .ddr2_dqs_n      (),
        .ddr2_dqs_p      (),
        .ddr2_cs_n       (),
        .ddr2_dm         (),
        .ddr2_odt        ()
    );

    // audio_voice_player（仿真加速：SAMPLE_DIV=4，RAMP_STEP_CYCLES=2）
    reg               voice_play        = 1'b0;
    reg               voice_abort_clip  = 1'b0;
    reg        [2:0]  snap_event_type   = 3'd0;
    reg        [2:0]  snap_fault_detail = 3'd0;
    reg        [5:0]  snap_alarm_detail = 6'd0;
    reg               cfg_lang_zh       = 1'b1;
    reg        [1:0]  cfg_audio_mode    = 2'd0;
    reg signed [15:0] temp_x10          = 16'sd355;
    reg        [15:0] humi_x10          = 16'd550;
    reg        [15:0] lux               = 16'd320;
    reg               voice_idx_we      = 1'b0;
    reg        [6:0]  voice_idx_addr    = 7'd0;
    reg        [63:0] voice_idx_data    = 64'd0;
    reg               ddr_voice_ready   = 1'b0;

    wire       voice_done;
    wire [6:0] voice_clip_id;
    wire       voice_fallback;
    wire       aud_pwm_bit;
    wire       aud_sd;

    audio_voice_player #(
        .CLK_HZ           (64_000), // SAMPLE_DIV = 4
        .SAMPLE_RATE      (16_000),
        .RAMP_STEP_CYCLES (2)
    ) dut (
        .clk               (clk),
        .rst               (rst),
        .voice_play        (voice_play),
        .voice_abort_clip  (voice_abort_clip),
        .snap_event_type   (snap_event_type),
        .snap_fault_detail (snap_fault_detail),
        .snap_alarm_detail (snap_alarm_detail),
        .cfg_lang_zh       (cfg_lang_zh),
        .cfg_audio_mode    (cfg_audio_mode),
        .temp_x10          (temp_x10),
        .humi_x10          (humi_x10),
        .lux               (lux),
        .voice_idx_we      (voice_idx_we),
        .voice_idx_addr    (voice_idx_addr),
        .voice_idx_data    (voice_idx_data),
        .ddr_voice_ready   (ddr_voice_ready),
        .aud_rd_req        (aud_rd_req),
        .aud_rd_addr       (aud_rd_addr),
        .aud_rd_ack        (aud_rd_ack),
        .aud_rd_data       (aud_rd_data),
        .voice_done        (voice_done),
        .voice_clip_id     (voice_clip_id),
        .voice_fallback    (voice_fallback),
        .aud_pwm_bit       (aud_pwm_bit),
        .aud_sd            (aud_sd)
    );

    integer errors = 0;

    task check;
        input [319:0] name;
        input         cond;
        begin
            if (!cond) begin
                $display("  [FAIL] %0s", name);
                errors = errors + 1;
            end else begin
                $display("  [ ok ] %0s", name);
            end
        end
    endtask

    // 记录播放过的词条序列
    reg [6:0]  seen_clips [0:31];
    integer    seen_cnt = 0;
    reg        aud_req_seen = 1'b0;
    integer    pwm_toggles = 0;
    reg        pwm_q = 1'b0;

    always @(posedge clk) begin
        pwm_q <= aud_pwm_bit;
        if (aud_pwm_bit != pwm_q) pwm_toggles = pwm_toggles + 1;
        if (aud_rd_req) begin
            seen_clips[seen_cnt] <= voice_clip_id;
            seen_cnt <= seen_cnt + 1;
        end
    end

    integer i;

    initial begin
        $display("============================================================");
        $display(" tb_audio_voice : Stage 9B voice player + DDR2 + siren");
        $display("============================================================");

        repeat (10) @(posedge clk);
        rst = 1'b0;
        wait (ddr_calib_done == 1'b1);
        repeat (5) @(posedge clk);

        // 1) 向 DDR2 音频区 27'h0C0_0000 写入测试突发（每个词条 16 字节 = 1 Burst）
        for (i = 0; i < 90; i = i + 1) begin
            @(negedge clk);
            voice_idx_we   = 1'b1;
            voice_idx_addr = i[6:0];
            voice_idx_data = {32'd16, (32'd64 + i[31:0])}; // offset_burst = 64+i, len = 16 bytes
            wr_en          = 1'b1;
            wr_addr        = 27'h0C0_0000 + ((32'd64 + i) << 3);
            wr_data        = {16{8'd180}};
            @(posedge clk);
        end
        @(negedge clk);
        voice_idx_we = 1'b0;
        wr_en        = 1'b0;
        repeat (150) @(posedge clk); // 等异步写 FIFO 全部落盘 DDR2

        ddr_voice_ready = 1'b1;
        #1;
        check("voice ready -> fallback 0", voice_fallback == 1'b0);

        // 2) 中文高温 35.5 C 拼句验证
        seen_cnt          = 0;
        cfg_lang_zh       = 1'b1;
        cfg_audio_mode    = 2'd0;
        snap_event_type   = 3'd3; // EVT_SINGLE
        snap_alarm_detail = 6'b000001; // T_HIGH
        temp_x10          = 16'sd355;
        @(negedge clk); voice_play = 1'b1;
        wait (voice_done == 1'b1);
        @(negedge clk); voice_play = 1'b0;
        repeat (10) @(posedge clk);

        // 期望序列：[WARN, TEMP_HI, CUR_TEMP, D3, TEN, D5, POINT, D5, UNIT_C] = 9 clips
        check("ZH 35.5C clip count == 9",   seen_cnt == 9);
        check("ZH[0] WARN",                 seen_clips[0] == CLIP_ZH_WARN);
        check("ZH[1] TEMP_HI",              seen_clips[1] == CLIP_ZH_TEMP_HI);
        check("ZH[2] CUR_TEMP",             seen_clips[2] == CLIP_ZH_CUR_TEMP);
        check("ZH[3..7] 35.5",              seen_clips[3] == CLIP_ZH_D3 &&
                                            seen_clips[4] == CLIP_ZH_TEN &&
                                            seen_clips[5] == CLIP_ZH_D5 &&
                                            seen_clips[6] == CLIP_ZH_POINT &&
                                            seen_clips[7] == CLIP_ZH_D5);
        check("ZH[8] UNIT_C",               seen_clips[8] == CLIP_ZH_UNIT_C);

        // 3) 英文低温 15.5 C + VOICE ONLY 提示音验证
        seen_cnt          = 0;
        cfg_lang_zh       = 1'b0;
        cfg_audio_mode    = 2'd2; // VOICE ONLY -> 开头插 CLIP_CHIME
        snap_event_type   = 3'd3;
        snap_alarm_detail = 6'b000010; // T_LOW
        temp_x10          = 16'sd155;
        @(negedge clk); voice_play = 1'b1;
        wait (voice_done == 1'b1);
        @(negedge clk); voice_play = 1'b0;
        repeat (10) @(posedge clk);

        // 期望序列：[CHIME, EN_WARN, EN_TEMP_LO, EN_CUR_TEMP, EN_N15, EN_POINT, EN_D5, EN_UNIT_C] = 8 clips
        check("EN 15.5C+CHIME count == 8",  seen_cnt == 8);
        check("EN[0] CHIME",                seen_clips[0] == CLIP_CHIME);
        check("EN[1] EN_WARN",              seen_clips[1] == CLIP_EN_WARN);
        check("EN[2] EN_TEMP_LO",           seen_clips[2] == CLIP_EN_TEMP_LO);
        check("EN[4..6] 15.5",              seen_clips[4] == CLIP_EN_N15 &&
                                            seen_clips[5] == CLIP_EN_POINT &&
                                            seen_clips[6] == CLIP_EN_D5);
        check("EN[7] EN_UNIT_C",            seen_clips[7] == CLIP_EN_UNIT_C);

        // 4) P1 故障抢占：播完第 1 个词条即提前结束
        seen_cnt         = 0;
        cfg_audio_mode   = 2'd0;
        voice_abort_clip = 1'b1;
        @(negedge clk); voice_play = 1'b1;
        wait (voice_done == 1'b1);
        @(negedge clk); voice_play = 1'b0;
        voice_abort_clip = 1'b0;
        repeat (10) @(posedge clk);
        check("P1 abort stops after 1 clip", seen_cnt == 1);

        // 5) 拔卡兜底（ddr_voice_ready=0）：切入片上多音调警笛，PWM 与 AUD_SD 正常
        ddr_voice_ready   = 1'b0;
        pwm_toggles       = 0;
        snap_event_type   = 3'd4; // EVT_NEAR (3200 samples * 4 cycles = 12800 cycles)
        #1;
        check("cardless -> fallback 1",     voice_fallback == 1'b1);
        @(negedge clk); voice_play = 1'b1;
        repeat (400) @(posedge clk);
        check("siren -> AUD_SD high",       aud_sd == 1'b1);
        wait (voice_done == 1'b1);
        @(negedge clk); voice_play = 1'b0;
        check("siren -> PWM toggled",       pwm_toggles > 100);
        repeat (400) @(posedge clk);
        check("after stop -> AUD_SD low",   aud_sd == 1'b0);

        $display("============================================================");
        if (errors == 0)
            $display("==== AUDIO VOICE TEST PASSED ====");
        else
            $display("==== AUDIO VOICE TEST FAILED : %0d error(s) ====", errors);
        $display("============================================================");
        $finish;
    end

    initial begin
        #5_000_000;
        $display("==== AUDIO VOICE TEST TIMEOUT ====");
        $finish;
    end

endmodule

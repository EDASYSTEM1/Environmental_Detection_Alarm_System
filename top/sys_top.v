// ============================================================================
//  top/sys_top.v —— 环境监测警报系统 · 系统顶层
//
//  单 100 MHz 主时钟域（传感器/快照/报警/OLED+数码管/串口/按键）
//  + 74.25 MHz VGA 像素子域（封装于 vga_disp 内部，经握手邮箱安全跨时钟域）。
//  有源蜂鸣器 BUZZ = H2 (JD7)，JD 上排四路数字信号驱动补光灯、风扇和继电器。
// ============================================================================
`default_nettype none

module sys_top #(
    parameter integer CLK_HZ                  = 100_000_000,
    parameter integer TH_QUARTER_CYCLES       = 250,
    parameter integer TH_POWERUP_QUARTERS     = 40000,
    parameter integer TH_CONVERSION_QUARTERS  = 5600,
    parameter integer TH_BUS_TIMEOUT_QUARTERS = 400,
    parameter integer ALS_HALF_PERIOD_LAST    = 49,
    parameter integer SD_POWERUP_CYCLES       = 1_000_000,
    parameter integer SD_INIT_HALF_DIV        = 128,
    parameter integer SD_DATA_HALF_DIV        = 2,
    parameter integer SCENE_DEBOUNCE_CYCLES   = 50_000_000,
    parameter integer TH_AUTO_INIT_SAMPLE     = 1,
    parameter integer ALS_AUTO_INIT_SAMPLE    = 1,
    parameter integer ALARM_BOOT_GRACE_TICKS  = 3,
    parameter integer FAN_COAST_CYCLES        = CLK_HZ / 4
) (
    input  wire        CLK100MHZ,     // E3   100 MHz
    input  wire        CPU_RESETN,    // C12  复位，低有效
    input  wire [15:0] SW,            // 16 个拨码开关
    input  wire [4:0]  BTN,           // 5 个按键 {BTNR,BTNL,BTND,BTNU,BTNC}
    output wire [15:0] LED,
    output wire [7:0]  AN,            // 数码管位选，低有效
    output wire [7:0]  SEG,           // 数码管段选，低有效

    // ---------------- Pmod JA：OLED（128x32，SPI）----------------
    output wire        OLED_CS,
    output wire        OLED_SDIN,
    output wire        OLED_SCLK,
    output wire        OLED_DC,
    output wire        OLED_RES,

    // ---------------- Pmod JB：HYGRO 温湿度（HDC1080 I2C）----------------
    output wire        HYGRO_SCL,
    inout  wire        HYGRO_SDA,

    // ---------------- Pmod JC：ALS 光照（ADC081S021 SPI）----------------
    output wire        ALS_CS,
    output wire        ALS_SCLK,
    input  wire        ALS_MISO,

    // ---------------- 板载 VGA：12 位色（1280x720@60Hz）----------------
    output wire [3:0]  VGA_R,
    output wire [3:0]  VGA_G,
    output wire [3:0]  VGA_B,
    output wire        VGA_HS,
    output wire        VGA_VS,

    // ---------------- JD 蜂鸣器和执行器 ----------------
    output wire        BUZZ,          // JD7 / H2
    output wire        FAN_IN1,      // JD3 / G1, H 桥 IN1
    output wire        FAN_IN2,      // JD2 / H1, H 桥 IN2
    output reg         HUMID_RELAY_N = 1'b1, // JD1 / H4，0 吸合、1 释放
    output wire        WS2812_DIN,   // JD4 / G3，灯带 DIN

    // ---------------- 板载 3.5 mm PWM 音频口（阶段 9B）----------------
    output wire        AUD_PWM,
    output wire        AUD_SD,

    // ---------------- 板载 USB-UART（串口上报）----------------
    output wire        UART_TXD,

    // ---------------- 板载 microSD (J1 卡槽，SPI 模式) ----------------
    input  wire        SD_CD,
    output wire        SD_RESET,
    output wire        SD_SCK,
    output wire        SD_MOSI,
    input  wire        SD_MISO,
    output wire        SD_CS_N,

    // ---------------- 板载 128 MiB DDR2 (MT47H64M16HR-25E, MIG 约束) ----------------
    output wire [12:0] ddr2_addr,
    output wire [2:0]  ddr2_ba,
    output wire        ddr2_cas_n,
    output wire [0:0]  ddr2_ck_n,
    output wire [0:0]  ddr2_ck_p,
    output wire [0:0]  ddr2_cke,
    output wire        ddr2_ras_n,
    output wire        ddr2_we_n,
    inout  wire [15:0] ddr2_dq,
    inout  wire [1:0]  ddr2_dqs_n,
    inout  wire [1:0]  ddr2_dqs_p,
    output wire [0:0]  ddr2_cs_n,
    output wire [1:0]  ddr2_dm,
    output wire [0:0]  ddr2_odt
);

    // ========================================================================
    // 1. 复位、节拍与外部开关/按键两级同步
    // ========================================================================
    wire rst_req;
    reg  rst = 1'b1;

    rst_sync u_rst_sync (
        .clk    (CLK100MHZ),
        .arst_n (CPU_RESETN),
        .rst    (rst_req)
    );

    // 同步缓冲一级复位，确保全部下游寄存器与存储器仅见纯同步复位
    always @(posedge CLK100MHZ)
        rst <= rst_req;

    wire tick_1khz;
    wire tick_10hz;
    wire tick_1hz;

    tick_gen #(.CLK_HZ(CLK_HZ)) u_tick_gen (
        .clk       (CLK100MHZ),
        .rst       (rst),
        .tick_1khz (tick_1khz),
        .tick_10hz (tick_10hz),
        .tick_1hz  (tick_1hz)
    );

    (* ASYNC_REG = "TRUE" *) reg [4:0]  btn_meta = 5'd0;
    (* ASYNC_REG = "TRUE" *) reg [4:0]  btn_sync = 5'd0;
    (* ASYNC_REG = "TRUE" *) reg [15:0] sw_meta  = 16'd0;
    (* ASYNC_REG = "TRUE" *) reg [15:0] sw_sync  = 16'd0;

    always @(posedge CLK100MHZ) begin
        btn_meta <= BTN;
        btn_sync <= btn_meta;
        sw_meta  <= SW;
        sw_sync  <= sw_meta;
    end

    wire [4:0] btn_db;

    debounce #(.CLK_HZ(CLK_HZ), .MS(10), .WIDTH(5)) u_debounce (
        .clk  (CLK100MHZ),
        .rst  (rst),
        .din  (btn_sync),
        .dout (btn_db)
    );

    // ========================================================================
    // 2. 真实传感器驱动（HDC1080 I2C + ADC081S021 SPI）
    // ========================================================================
    wire signed [15:0] th_temp_x10;
    wire        [15:0] th_humi_x10;
    wire        [7:0]  th_status;
    wire               th_valid;

    th_sensor #(
        .QUARTER_CYCLES       (TH_QUARTER_CYCLES),
        .POWERUP_QUARTERS     (TH_POWERUP_QUARTERS),
        .CONVERSION_QUARTERS  (TH_CONVERSION_QUARTERS),
        .BUS_TIMEOUT_QUARTERS (TH_BUS_TIMEOUT_QUARTERS),
        .AUTO_INIT_SAMPLE     (TH_AUTO_INIT_SAMPLE)
    ) u_th_sensor (
        .clk         (CLK100MHZ),
        .rst         (rst),
        .sample_tick (tick_1hz),
        .scl         (HYGRO_SCL),
        .sda         (HYGRO_SDA),
        .temp_x10    (th_temp_x10),
        .humi_x10    (th_humi_x10),
        .status      (th_status),
        .valid       (th_valid)
    );

    wire [15:0] ls_lux;
    wire [11:0] ls_adc_raw;
    wire [7:0]  ls_status;
    wire        ls_valid;

    light_sensor #(
        .HALF_PERIOD_LAST (ALS_HALF_PERIOD_LAST),
        .AUTO_INIT_SAMPLE (ALS_AUTO_INIT_SAMPLE)
    ) u_light_sensor (
        .clk         (CLK100MHZ),
        .rst         (rst),
        .sample_tick (tick_1hz),
        .als_cs      (ALS_CS),
        .als_sclk    (ALS_SCLK),
        .als_miso    (ALS_MISO),
        .adc_raw     (ls_adc_raw),
        .lux         (ls_lux),
        .status      (ls_status),
        .valid       (ls_valid)
    );

    // ========================================================================
    // 3. 数据快照
    // ========================================================================
    wire signed [15:0] temp_x10;
    wire        [15:0] humi_x10;
    wire        [15:0] lux;
    wire        [11:0] adc_raw;
    wire        [7:0]  raw_status;
    wire        [7:0]  sensor_status;
    wire               data_ok;

    sensor_snapshot u_snapshot (
        .clk         (CLK100MHZ),
        .rst         (rst),
        .sample_tick (tick_1hz),
        .th_temp_x10 (th_temp_x10),
        .th_humi_x10 (th_humi_x10),
        .th_status   (th_status),
        .th_valid    (th_valid),
        .ls_lux      (ls_lux),
        .ls_adc_raw  (ls_adc_raw),
        .ls_status   (ls_status),
        .ls_valid    (ls_valid),
        .temp_x10    (temp_x10),
        .humi_x10    (humi_x10),
        .lux         (lux),
        .adc_raw     (adc_raw),
        .raw_status  (raw_status),
        .status      (sensor_status),
        .data_ok     (data_ok)
    );

    // ========================================================================
    // 3.5 全局硬拨码测试注入与冲突检测（阶段 9A）
    // ========================================================================
    wire signed [15:0] cfg_t_min_x10;
    wire signed [15:0] cfg_t_max_x10;
    wire        [15:0] cfg_h_min_x10;
    wire        [15:0] cfg_h_max_x10;
    wire        [15:0] cfg_l_min;
    wire        [15:0] cfg_l_max;
    wire               cfg_buzz_en;
    wire               cfg_global_mute;
    wire               cfg_lang_zh;
    wire               cfg_test_mode;
    wire        [1:0]  cfg_audio_mode;

    wire signed [15:0] eff_temp_x10;
    wire        [15:0] eff_humi_x10;
    wire        [15:0] eff_lux;
    wire        [7:0]  eff_sensor_status;
    wire        [2:0]  eff_fault_detail;
    wire        [2:0]  test_conflict;

    env_test_mux u_test_mux (
        .clk               (CLK100MHZ),
        .rst               (rst),
        .cfg_test_mode     (cfg_test_mode),
        .sw_test           (sw_sync[9:0]),
        .raw_temp_x10      (temp_x10),
        .raw_humi_x10      (humi_x10),
        .raw_lux           (lux),
        .raw_sensor_status (sensor_status),
        .t_min_x10         (cfg_t_min_x10),
        .t_max_x10         (cfg_t_max_x10),
        .h_min_x10         (cfg_h_min_x10),
        .h_max_x10         (cfg_h_max_x10),
        .l_min             (cfg_l_min),
        .l_max             (cfg_l_max),
        .eff_temp_x10      (eff_temp_x10),
        .eff_humi_x10      (eff_humi_x10),
        .eff_lux           (eff_lux),
        .eff_sensor_status (eff_sensor_status),
        .eff_fault_detail  (eff_fault_detail),
        .test_conflict     (test_conflict)
    );

    // ========================================================================
    // 4. 报警判定与中央声学调度（保持我方有源蜂鸣器配置 ACTIVE_BUZZER = 1）
    // ========================================================================
    wire [3:0]         alarm_level;
    wire [3:0]         alarm_src;
    wire [5:0]         alarm_detail;
    wire [2:0]         alarm_fault_detail;
    wire               voice_play;
    wire               voice_done;
    wire               voice_abort_clip;
    wire [2:0]         snap_event_type;
    wire [2:0]         snap_fault_detail;
    wire [5:0]         snap_alarm_detail;
    wire [1:0]         audio_phase;
    wire [3:0]         buzz_pattern_id;
    wire [6:0]         voice_clip_id;
    wire               voice_fallback;
    wire               aud_rd_req;
    wire [26:0]        aud_rd_addr;
    wire               aud_rd_ack;
    wire [127:0]       aud_rd_data;
    wire               voice_idx_we;
    wire [6:0]         voice_idx_addr;
    wire [63:0]        voice_idx_data;
    wire               ddr_voice_ready;
    wire               aud_pwm_bit;

    wire [15:0] alarm_led;

    alarm_ctrl #(
        .CLK_HZ           (CLK_HZ),
        .ACTIVE_BUZZER    (1),
        .BOOT_GRACE_TICKS (ALARM_BOOT_GRACE_TICKS)
    ) u_alarm_ctrl (
        .clk               (CLK100MHZ),
        .rst               (rst),
        .sample_tick       (tick_1hz),
        .tick_1khz         (tick_1khz),
        .temp_x10          (eff_temp_x10),
        .humi_x10          (eff_humi_x10),
        .lux               (eff_lux),
        .sensor_status     (eff_sensor_status),
        .fault_detail_in   (eff_fault_detail),
        .cfg_test_mode     (cfg_test_mode),
        .t_min_x10         (cfg_t_min_x10),
        .t_max_x10         (cfg_t_max_x10),
        .h_min_x10         (cfg_h_min_x10),
        .h_max_x10         (cfg_h_max_x10),
        .l_min             (cfg_l_min),
        .l_max             (cfg_l_max),
        .cfg_buzz_en       (cfg_buzz_en),
        .cfg_global_mute   (cfg_global_mute),
        .cfg_audio_mode    (cfg_audio_mode),
        .voice_done        (voice_done),
        .voice_play        (voice_play),
        .voice_abort_clip  (voice_abort_clip),
        .snap_event_type   (snap_event_type),
        .snap_fault_detail (snap_fault_detail),
        .snap_alarm_detail (snap_alarm_detail),
        .audio_phase       (audio_phase),
        .buzz_pattern_id   (buzz_pattern_id),
        .alarm_level       (alarm_level),
        .alarm_src         (alarm_src),
        .alarm_detail      (alarm_detail),
        .fault_detail      (alarm_fault_detail),
        .led               (alarm_led),
        .buzz              (BUZZ)
    );

    audio_voice_player #(
        .CLK_HZ      (CLK_HZ),
        .SAMPLE_RATE (16000)
    ) u_voice_player (
        .clk               (CLK100MHZ),
        .rst               (rst),
        .voice_play        (voice_play),
        .voice_abort_clip  (voice_abort_clip),
        .snap_event_type   (snap_event_type),
        .snap_fault_detail (snap_fault_detail),
        .snap_alarm_detail (snap_alarm_detail),
        .cfg_lang_zh       (cfg_lang_zh),
        .cfg_audio_mode    (cfg_audio_mode),
        .temp_x10          (eff_temp_x10),
        .humi_x10          (eff_humi_x10),
        .lux               (eff_lux),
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
        .aud_sd            (AUD_SD)
    );

    // Nexys A7 3.5 mm 三态开漏降噪输出
    assign AUD_PWM = aud_pwm_bit ? 1'bz : 1'b0;

    // ========================================================================
    // 4.5 板载 128 MiB DDR2 帧缓存 + microSD (TF) 多帧动效预加载子系统
    // ========================================================================
    wire         clk_200m, clk_200m_locked;
    ddr2_clk_200m u_ddr2_clk (
        .clk             (CLK100MHZ),
        .rst             (rst),
        .clk_200m        (clk_200m),
        .clk_200m_locked (clk_200m_locked)
    );

    wire         home_box_id_sys;
    wire         ddr_calib_done;
    wire         ddr_wr_en;
    wire [26:0]  ddr_wr_addr;
    wire [127:0] ddr_wr_data;
    wire         ddr_wr_full;
    wire         ddr_scene_ready;
    wire [3:0]   ddr_scene_id;
    wire         ddr_loading;
    wire [6:0]   sd_status;

    wire         vga_pix_clk, vga_pix_rst, vga_ddr_rd_en;
    wire [6:0]   vga_ddr_slot;
    wire [10:0]  vga_x;
    wire [9:0]   vga_y, vga_g_bot;
    wire signed [2:0] vga_ddr_ripple_dx;
    wire [15:0]  vga_ddr_pix_s2;
    wire         ddr_vga_underrun;

    ddr2_frame_hub u_ddr2_hub (
        .sys_clk         (CLK100MHZ),
        .sys_rst         (rst),
        .clk_200m        (clk_200m),
        .clk_200m_locked (clk_200m_locked),
        .wr_en           (ddr_wr_en),
        .wr_addr         (ddr_wr_addr),
        .wr_data         (ddr_wr_data),
        .wr_full         (ddr_wr_full),
        .ddr_calib_done  (ddr_calib_done),
        .aud_rd_req      (aud_rd_req),
        .aud_rd_addr     (aud_rd_addr),
        .aud_rd_ack      (aud_rd_ack),
        .aud_rd_data     (aud_rd_data),
        .pix_clk         (vga_pix_clk),
        .pix_rst         (vga_pix_rst),
        .vga_rd_en       (vga_ddr_rd_en),
        .vga_frame_slot  (vga_ddr_slot),
        .vga_x           (vga_x),
        .vga_y           (vga_y),
        .vga_g_bot       (vga_g_bot),
        .vga_ripple_dx   (vga_ddr_ripple_dx),
        .vga_rd_pixel_s2 (vga_ddr_pix_s2),
        .vga_underrun    (ddr_vga_underrun),
        .ddr2_addr       (ddr2_addr),
        .ddr2_ba         (ddr2_ba),
        .ddr2_cas_n      (ddr2_cas_n),
        .ddr2_ck_n       (ddr2_ck_n),
        .ddr2_ck_p       (ddr2_ck_p),
        .ddr2_cke        (ddr2_cke),
        .ddr2_ras_n      (ddr2_ras_n),
        .ddr2_we_n       (ddr2_we_n),
        .ddr2_dq         (ddr2_dq),
        .ddr2_dqs_n      (ddr2_dqs_n),
        .ddr2_dqs_p      (ddr2_dqs_p),
        .ddr2_cs_n       (ddr2_cs_n),
        .ddr2_dm         (ddr2_dm),
        .ddr2_odt        (ddr2_odt)
    );

    env_storage #(
        .CLK_HZ                (CLK_HZ),
        .SD_POWERUP_CYCLES     (SD_POWERUP_CYCLES),
        .SD_INIT_HALF_DIV      (SD_INIT_HALF_DIV),
        .SD_DATA_HALF_DIV      (SD_DATA_HALF_DIV),
        .SCENE_DEBOUNCE_CYCLES (SCENE_DEBOUNCE_CYCLES)
    ) u_storage (
        .clk             (CLK100MHZ),
        .rst             (rst),
        .sample_tick     (tick_1hz),
        .slow_spi        (sw_sync[12]),
        .ddr_calib_done  (ddr_calib_done),
        .sd_cd_n         (SD_CD),
        .sd_miso         (SD_MISO),
        .sd_cs_n         (SD_CS_N),
        .sd_sck          (SD_SCK),
        .sd_mosi         (SD_MOSI),
        .sd_reset        (SD_RESET),
        .temp_x10        (eff_temp_x10),
        .humi_x10        (eff_humi_x10),
        .lux             (eff_lux),
        .adc_raw         (adc_raw),
        .sensor_status   (eff_sensor_status),
        .data_ok         (data_ok),
        .alarm_level     (alarm_level),
        .alarm_src       (alarm_src),
        .alarm_detail    (alarm_detail),
        .home_box_id     (home_box_id_sys),
        .ddr_wr_en       (ddr_wr_en),
        .ddr_wr_addr     (ddr_wr_addr),
        .ddr_wr_data     (ddr_wr_data),
        .ddr_scene_ready (ddr_scene_ready),
        .ddr_scene_id    (ddr_scene_id),
        .ddr_loading     (ddr_loading),
        .voice_idx_we    (voice_idx_we),
        .voice_idx_addr  (voice_idx_addr),
        .voice_idx_data  (voice_idx_data),
        .ddr_voice_ready (ddr_voice_ready),
        .status_led      (sd_status)
    );

    // shy 的 LD8 在报警允许发声期间常亮，包含分段蜂鸣的停顿与语音播放。
    wire audible_alarm = (alarm_level >= 4'd2) && cfg_buzz_en && !cfg_global_mute;
    assign LED = {sd_status, audible_alarm, alarm_led[7:0]};

    // ========================================================================
    // 5. 显示（OLED + 8 位数码管 / 720p VGA）
    // ========================================================================
    disp_ctrl u_disp_oled (
        .clk           (CLK100MHZ),
        .rst           (rst),
        .tick_10hz     (tick_10hz),
        .tick_1khz     (tick_1khz),
        .temp_x10      (eff_temp_x10),
        .humi_x10      (eff_humi_x10),
        .lux           (eff_lux),
        .alarm_level   (alarm_level),
        .alarm_src     (alarm_src),
        .sensor_status (eff_sensor_status),
        .oled_cs       (OLED_CS),
        .oled_sdin     (OLED_SDIN),
        .oled_sclk     (OLED_SCLK),
        .oled_dc       (OLED_DC),
        .oled_res      (OLED_RES),
        .an            (AN),
        .seg           (SEG)
    );

    wire fan_request, fan_reverse, humid_request;
    wire strip_enable, strip_force_on;
    wire [7:0] strip_level;
    localparam integer STRIP_MAX = 96;
    // 与板载报警灯共用越限判定。离线通道立即退出选色，其他通道继续工作。
    wire [5:0] strip_alarms = {alarm_detail[5:4],
                               alarm_detail[3:2] & {2{!eff_fault_detail[1]}},
                               alarm_detail[1:0] & {2{!eff_fault_detail[0]}}};

    ws2812_drv #(
        .CLK_HZ     (CLK_HZ),
        .N_LED      (25),
        .BR_MAX     (STRIP_MAX)
    ) u_ws2812 (
        .clk           (CLK100MHZ),
        .rst           (rst),
        .tick          (tick_1hz),
        .alarm_detail  (strip_alarms),
        .lux_valid     (eff_sensor_status[1] && !eff_fault_detail[2]),
        .enable_light  (strip_enable),
        .force_on      (strip_force_on),
        .applied_level (strip_level),
        .dout          (WS2812_DIN)
    );
    wire [1:0] fan_command = !fan_request ? 2'b00 : (fan_reverse ? 2'b01 : 2'b10);
    localparam integer FAN_WAIT_BITS = (FAN_COAST_CYCLES < 2) ? 1 : $clog2(FAN_COAST_CYCLES);
    localparam [FAN_WAIT_BITS-1:0] FAN_WAIT_LOAD =
        (FAN_COAST_CYCLES > 0) ? FAN_COAST_CYCLES - 1 : 0;
    reg [FAN_WAIT_BITS-1:0] fan_wait = FAN_WAIT_LOAD;
    reg [1:0] fan_drive = 2'b00;

    // 两路均由寄存器驱动。撤销或改变转向时，先保持 00，再接受最新命令。
    always @(posedge CLK100MHZ) begin
        if (rst) begin
            fan_drive <= 2'b00;
            fan_wait  <= FAN_WAIT_LOAD;
        end else if ((fan_drive != 2'b00) && (fan_drive != fan_command)) begin
            fan_drive <= 2'b00;
            fan_wait  <= FAN_WAIT_LOAD;
        end else if (fan_wait != 0) begin
            fan_wait <= fan_wait - 1'b1;
        end else begin
            fan_drive <= fan_command;
        end
    end

    assign {FAN_IN1, FAN_IN2} = fan_drive;

    always @(posedge CLK100MHZ) begin
        if (rst)
            HUMID_RELAY_N <= 1'b1;
        else
            HUMID_RELAY_N <= ~humid_request;
    end

    vga_disp #(.STRIP_MAX(STRIP_MAX)) u_disp_vga (
        .clk             (CLK100MHZ),
        .rst             (rst),
        .temp_x10        (eff_temp_x10),
        .humi_x10        (eff_humi_x10),
        .lux             (eff_lux),
        .alarm_level     (alarm_level),
        .alarm_src       (alarm_src),
        .alarm_detail    (alarm_detail),
        .sensor_status   (eff_sensor_status),
        .sw              (sw_sync),
        .btn             (btn_db),
        .ddr_scene_ready  (ddr_scene_ready),
        .ddr_scene_id     (ddr_scene_id),
        .ddr_loading      (ddr_loading),
        .ddr_voice_ready  (ddr_voice_ready),
        .eff_fault_detail (eff_fault_detail),
        .test_conflict    (test_conflict),
        .audio_phase      (audio_phase),
        .buzz_pattern_id  (buzz_pattern_id),
        .vga_pix_clk      (vga_pix_clk),
        .vga_pix_rst      (vga_pix_rst),
        .vga_ddr_rd_en    (vga_ddr_rd_en),
        .vga_ddr_slot     (vga_ddr_slot),
        .vga_x            (vga_x),
        .vga_y            (vga_y),
        .vga_g_bot        (vga_g_bot),
        .vga_ddr_ripple_dx (vga_ddr_ripple_dx),
        .vga_ddr_pix_s2   (vga_ddr_pix_s2),
        .t_min_x10        (cfg_t_min_x10),
        .t_max_x10        (cfg_t_max_x10),
        .h_min_x10        (cfg_h_min_x10),
        .h_max_x10        (cfg_h_max_x10),
        .l_min            (cfg_l_min),
        .l_max            (cfg_l_max),
        .cfg_buzz_en      (cfg_buzz_en),
        .cfg_global_mute  (cfg_global_mute),
        .cfg_lang_zh      (cfg_lang_zh),
        .cfg_test_mode    (cfg_test_mode),
        .cfg_audio_mode   (cfg_audio_mode),
        .home_box_id_out  (home_box_id_sys),
        .strip_enable     (strip_enable),
        .strip_force_on   (strip_force_on),
        .strip_level      (strip_level),
        .fan_request      (fan_request),
        .fan_reverse      (fan_reverse),
        .humid_request    (humid_request),
        .vga_r           (VGA_R),
        .vga_g           (VGA_G),
        .vga_b           (VGA_B),
        .vga_hs          (VGA_HS),
        .vga_vs          (VGA_VS)
    );

    // ========================================================================
    // 6. 串口上报（115200 8N1，每 100 ms 一帧）
    // ========================================================================
    report_tx #(
        .CLK_HZ (CLK_HZ),
        .BAUD   (115200)
    ) u_report_tx (
        .clk           (CLK100MHZ),
        .rst           (rst),
        .report_tick   (tick_10hz),
        .temp_x10      (eff_temp_x10),
        .humi_x10      (eff_humi_x10),
        .lux           (eff_lux),
        .alarm_level   (alarm_level),
        .sensor_status (eff_sensor_status),
        .uart_txd      (UART_TXD)
    );

endmodule

`default_nettype wire

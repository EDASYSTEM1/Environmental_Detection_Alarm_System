// ============================================================================
//  modules/m_storage/rtl/env_storage.v
//  microSD (TF) 存储子系统顶层：热插拔消抖 + 25 MHz SPI + FAT32 多帧 DDR2 预加载 + 可选日志
//
//  运行于 100 MHz 主时钟域。
//  场景编号映射（scene_req_id[3:0]）：
//    BOX-01 (home_box_id=0): 0=DAY, 1=NGT, 2=HOT, 3=CLD, 4=WET, 5=DRY
//    BOX-02 (home_box_id=1): 6=DAY, 7=NGT, 8=HOT, 9=CLD, 10=WET, 11=DRY
// ============================================================================
`default_nettype none

module env_storage #(
    parameter integer CLK_HZ                = 100_000_000,
    parameter integer SD_POWERUP_CYCLES     = 1_000_000,
    parameter integer SD_INIT_HALF_DIV      = 128,
    parameter integer SD_DATA_HALF_DIV      = 2,          // 25 MHz 默认高速 SPI
    parameter integer SD_SLOW_HALF_DIV      = 4,          // 12.5 MHz 慢速回退
    parameter integer SCENE_DEBOUNCE_CYCLES = 50_000_000  // 0.5 s @ 100 MHz
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               sample_tick,
    input  wire               slow_spi,         // 0=25 MHz, 1=12.5 MHz (SW[12])
    input  wire               ddr_calib_done,   // 来自 ddr2_frame_hub (100 MHz 域)
    input  wire               sd_cd_n,
    input  wire               sd_miso,
    output wire               sd_cs_n,
    output wire               sd_sck,
    output wire               sd_mosi,
    output wire               sd_reset,
    // 传感器、报警与当前生态箱编号
    input  wire signed [15:0] temp_x10,
    input  wire        [15:0] humi_x10,
    input  wire        [15:0] lux,
    input  wire        [11:0] adc_raw,
    input  wire        [7:0]  sensor_status,
    input  wire               data_ok,
    input  wire        [3:0]  alarm_level,
    input  wire        [3:0]  alarm_src,
    input  wire        [5:0]  alarm_detail,
    input  wire               home_box_id,
    // 写向 ddr2_frame_hub 的 128-bit 突发流
    output wire               ddr_wr_en,
    output wire        [26:0] ddr_wr_addr,
    output wire        [127:0] ddr_wr_data,
    // 输出给 VGA 邮箱的 DDR2 场景元数据（16 槽位：slot == ddr_scene_id）
    output wire               ddr_scene_ready,
    output wire        [3:0]  ddr_scene_id,
    output wire               ddr_loading,
    // 阶段 9B：AUDIO/VOICE.BIN 索引装填与就绪信号
    output wire               voice_idx_we,
    output wire        [6:0]  voice_idx_addr,
    output wire        [63:0] voice_idx_data,
    output wire               ddr_voice_ready,
    // 映射到板载 LED[15:9]
    output wire        [6:0]  status_led
);
    // J1 卡槽低有效供电
    assign sd_reset = 1'b0;

    // 1. 卡检测引脚两级同步 + 10 ms 消抖
    (* ASYNC_REG = "TRUE" *) reg [1:0] cd_sync;
    reg inserted;
    localparam integer FILTER_CYCLES = (CLK_HZ / 100) < 2 ? 2 : (CLK_HZ / 100);
    reg [$clog2(FILTER_CYCLES)-1:0] stable_count;

    always @(posedge clk) begin
        if (rst)
            cd_sync <= 2'b11;
        else
            cd_sync <= {cd_sync[0], sd_cd_n};

        if (rst || cd_sync[1]) begin
            inserted     <= 1'b0;
            stable_count <= {($clog2(FILTER_CYCLES)){1'b0}};
        end else if (!inserted) begin
            if (stable_count == FILTER_CYCLES - 1)
                inserted <= 1'b1;
            else
                stable_count <= stable_count + 1'b1;
        end
    end

    wire media_rst = rst || !inserted;

    // 2. 16 场景正交级联目标编号计算与防抖（切箱立即响应，同箱气候变化防抖）
    wire sensor_fault = (!sensor_status[0]) || sensor_status[2] ||
                        (!sensor_status[1]) || sensor_status[3] || alarm_src[3];
    wire t_high   = !sensor_fault && alarm_detail[0];
    wire t_low    = !sensor_fault && alarm_detail[1];
    wire h_high   = !sensor_fault && alarm_detail[2];
    wire h_low    = !sensor_fault && alarm_detail[3];
    wire is_night = !sensor_fault && (alarm_detail[5] || (lux < 16'd80));

    // 静态几何底图按 (Temp x Humi) 优先，暗夜压暗/月亮/星光由 VGA PPU 实时叠加：
    //   BOX-01: 0=DAY, 1=NGT, 2=HOT, 3=CLD, 4=WET, 5=DRY, 12=CDR(干冷无水雪), 14=HDR(干热无水)
    //   BOX-02: 6=DAY, 7=NGT, 8=HOT, 9=CLD, 10=WET, 11=DRY, 13=CDR(干冷无水雪), 15=HDR(干热无水)
    wire [3:0] raw_scene_id =
        (t_low  && h_low) ? (home_box_id ? 4'd13 : 4'd12) :
        (t_high && h_low) ? (home_box_id ? 4'd15 : 4'd14) :
        h_high            ? (home_box_id ? 4'd10 : 4'd4 ) :
        t_high            ? (home_box_id ? 4'd8  : 4'd2 ) :
        t_low             ? (home_box_id ? 4'd9  : 4'd3 ) :
        h_low             ? (home_box_id ? 4'd11 : 4'd5 ) :
        is_night          ? (home_box_id ? 4'd7  : 4'd1 ) :
                            (home_box_id ? 4'd6  : 4'd0 );

    localparam integer DB_CNT_MAX = (SCENE_DEBOUNCE_CYCLES < 2) ? 2 : SCENE_DEBOUNCE_CYCLES;
    reg [3:0] scene_req_id;
    reg [3:0] pending_scene_id;
    reg [$clog2(DB_CNT_MAX)-1:0] scene_db_cnt;

    wire raw_box = home_box_id;
    wire req_box = ((scene_req_id >= 4'd6) && (scene_req_id <= 4'd11)) ||
                   (scene_req_id == 4'd13) || (scene_req_id == 4'd15);

    always @(posedge clk) begin
        if (rst) begin
            scene_req_id     <= 4'd0;
            pending_scene_id <= 4'd0;
            scene_db_cnt     <= {($clog2(DB_CNT_MAX)){1'b0}};
        end else if (raw_box != req_box) begin
            scene_req_id     <= raw_scene_id;
            pending_scene_id <= raw_scene_id;
            scene_db_cnt     <= {($clog2(DB_CNT_MAX)){1'b0}};
        end else if (raw_scene_id == scene_req_id) begin
            pending_scene_id <= raw_scene_id;
            scene_db_cnt     <= {($clog2(DB_CNT_MAX)){1'b0}};
        end else if (raw_scene_id != pending_scene_id) begin
            pending_scene_id <= raw_scene_id;
            scene_db_cnt     <= {($clog2(DB_CNT_MAX)){1'b0}};
        end else if (scene_db_cnt >= DB_CNT_MAX - 1) begin
            scene_req_id <= raw_scene_id;
            scene_db_cnt <= {($clog2(DB_CNT_MAX)){1'b0}};
        end else begin
            scene_db_cnt <= scene_db_cnt + 1'b1;
        end
    end

    // 3. SD SPI 块设备 + FAT32 多帧预加载 + 1128x568 RGB565 BMP 解码 + 日志队列
    wire        card_ready, init_error, cmd_valid, cmd_write, cmd_ready, blk_done, blk_error;
    wire [31:0] cmd_lba;
    wire [8:0]  buf_addr;
    wire [7:0]  buf_rdata, buf_wdata;
    wire        buf_we;

    sd_spi_block #(
        .POWERUP_CYCLES (SD_POWERUP_CYCLES),
        .INIT_HALF_DIV  (SD_INIT_HALF_DIV),
        .DATA_HALF_DIV  (SD_DATA_HALF_DIV),
        .SLOW_HALF_DIV  (SD_SLOW_HALF_DIV)
    ) u_sd (
        .clk        (clk),
        .rst        (media_rst),
        .slow_spi   (slow_spi),
        .sd_cs      (sd_cs_n),
        .sd_sck     (sd_sck),
        .sd_mosi    (sd_mosi),
        .sd_miso    (sd_miso),
        .card_ready (card_ready),
        .init_error (init_error),
        .cmd_valid  (cmd_valid),
        .cmd_write  (cmd_write),
        .cmd_lba    (cmd_lba),
        .cmd_ready  (cmd_ready),
        .blk_done   (blk_done),
        .blk_error  (blk_error),
        .buf_addr   (buf_addr),
        .buf_rdata  (buf_rdata),
        .buf_we     (buf_we),
        .buf_wdata  (buf_wdata)
    );

    wire         bmp_start, bmp_end, bmp_valid, frame_done_pulse, bmp_error;
    wire [6:0]   bmp_target_slot;
    wire         log_valid, log_pop, log_full, fs_error, bg_missing, fs_ready;
    wire [7:0]   bmp_byte;
    wire [127:0] log_data;

    wire         voice_wr_en;
    wire [26:0]  voice_wr_addr;
    wire [127:0] voice_wr_data;
    wire         bmp_ddr_wr_en;
    wire [26:0]  bmp_ddr_wr_addr;
    wire [127:0] bmp_ddr_wr_data;

    fat32_store u_files (
        .clk              (clk),
        .rst              (media_rst),
        .card_ready       (card_ready),
        .ddr_calib_done   (ddr_calib_done),
        .scene_req_id     (scene_req_id),
        .frame_done_pulse (frame_done_pulse),
        .bmp_error        (bmp_error),
        .cmd_valid        (cmd_valid),
        .cmd_write        (cmd_write),
        .cmd_lba          (cmd_lba),
        .cmd_ready        (cmd_ready),
        .blk_done         (blk_done),
        .blk_error        (blk_error),
        .buf_addr         (buf_addr),
        .buf_rdata        (buf_rdata),
        .buf_we           (buf_we),
        .buf_wdata        (buf_wdata),
        .bmp_valid        (bmp_valid),
        .bmp_data         (bmp_byte),
        .bmp_start        (bmp_start),
        .bmp_target_slot  (bmp_target_slot),
        .bmp_end          (bmp_end),
        .log_valid        (log_valid),
        .log_data         (log_data),
        .log_pop          (log_pop),
        .fs_ready         (fs_ready),
        .log_full         (log_full),
        .fs_error         (fs_error),
        .bg_missing       (bg_missing),
        .ddr_scene_ready  (ddr_scene_ready),
        .ddr_scene_id     (ddr_scene_id),
        .voice_wr_en      (voice_wr_en),
        .voice_wr_addr    (voice_wr_addr),
        .voice_wr_data    (voice_wr_data),
        .voice_idx_we     (voice_idx_we),
        .voice_idx_addr   (voice_idx_addr),
        .voice_idx_data   (voice_idx_data),
        .ddr_voice_ready  (ddr_voice_ready)
    );

    bmp_loader u_image (
        .clk              (clk),
        .rst              (media_rst),
        .bmp_start        (bmp_start),
        .target_slot      (bmp_target_slot),
        .bmp_valid        (bmp_valid),
        .bmp_data         (bmp_byte),
        .bmp_end          (bmp_end),
        .ddr_wr_en        (bmp_ddr_wr_en),
        .ddr_wr_addr      (bmp_ddr_wr_addr),
        .ddr_wr_data      (bmp_ddr_wr_data),
        .frame_done_pulse (frame_done_pulse),
        .bg_loading       (ddr_loading),
        .bmp_error        (bmp_error)
    );

    // fat32_store 不会同时加载 BMP 与 VOICE.BIN，直接二选一复用 DDR2 写端口
    assign ddr_wr_en   = voice_wr_en ? 1'b1          : bmp_ddr_wr_en;
    assign ddr_wr_addr = voice_wr_en ? voice_wr_addr : bmp_ddr_wr_addr;
    assign ddr_wr_data = voice_wr_en ? voice_wr_data : bmp_ddr_wr_data;

    reg [31:0] uptime_s;
    always @(posedge clk) begin
        if (rst)
            uptime_s <= 32'd0;
        else if (sample_tick)
            uptime_s <= uptime_s + 32'd1;
    end

    wire overflow;

    env_log_queue u_queue (
        .clk           (clk),
        .rst           (rst),
        .active        (inserted && !log_full && !fs_error),
        .sample_tick   (sample_tick),
        .uptime_s      (uptime_s + 32'd1),
        .temp_x10      (temp_x10),
        .humi_x10      (humi_x10),
        .lux           (lux),
        .adc_raw       (adc_raw),
        .sensor_status (sensor_status),
        .data_ok       (data_ok),
        .alarm_level   (alarm_level),
        .alarm_src     (alarm_src),
        .pop           (log_pop),
        .valid         (log_valid),
        .data          (log_data),
        .overflow      (overflow)
    );

    assign status_led = {init_error || fs_error || bmp_error, log_full, overflow,
                         fs_ready, ddr_scene_ready, card_ready, inserted};
endmodule

`default_nettype wire

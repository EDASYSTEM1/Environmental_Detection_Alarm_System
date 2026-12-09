// ============================================================================
//  modules/m_storage/rtl/fat32_store.v
//  FAT32 12 场景扁平目录静态母版预加载引擎 + 可选 LOGS/ENVLOG.BIN 断电续写
//
//  目录结构（TF 卡 FAT32）：
//    IMAGES/B{1,2}_{DAY,NGT,HOT,CLD,WET,DRY}.BMP
//      BOX-01: B1_DAY(0), B1_NGT(1), B1_HOT(2), B1_CLD(3), B1_WET(4), B1_DRY(5)
//      BOX-02: B2_DAY(6), B2_NGT(7), B2_HOT(8), B2_CLD(9), B2_WET(10), B2_DRY(11)
//
//  DDR2 12 槽位固定映射（每槽 0xA0000 halfwords = 1.25 MiB，总计 15 MiB / 128 MiB）：
//    scene_id (0..11) 直接映射到 DDR2 slot 0..11
//
//  调度策略：
//    1) 等待 card_ready && ddr_calib_done 后挂载 FAT32 并定位 IMAGES/
//    2) 前台优先加载当前 scene_req_id（~0.6s 首图出画，立即 ddr_scene_ready=1）
//    3) 当前场景就绪后扫描一次可选 LOGS/ENVLOG.BIN，随后后台 ~7s 静默预加载其余 11 槽
//    4) 已缓存场景间切换 0 ms 瞬切；缺气候图自动回退同箱 DAY；全缺自动回退片上 ROM
// ============================================================================
`default_nettype none

module fat32_store (
    input  wire         clk,
    input  wire         rst,
    input  wire         card_ready,
    input  wire         ddr_calib_done,
    input  wire [3:0]   scene_req_id,
    input  wire         frame_done_pulse,
    input  wire         bmp_error,
    output reg          cmd_valid,
    output reg          cmd_write,
    output reg  [31:0]  cmd_lba,
    input  wire         cmd_ready,
    input  wire         blk_done,
    input  wire         blk_error,
    output reg  [8:0]   buf_addr,
    input  wire [7:0]   buf_rdata,
    output reg          buf_we,
    output reg  [7:0]   buf_wdata,
    output reg          bmp_valid,
    output reg  [7:0]   bmp_data,
    output reg          bmp_start,
    output reg  [6:0]   bmp_target_slot,
    output reg          bmp_end,
    input  wire         log_valid,
    input  wire [127:0] log_data,
    output reg          log_pop,
    output reg          fs_ready,
    output reg          log_full,
    output reg          fs_error,
    output reg          bg_missing,
    output reg          ddr_scene_ready,
    output reg  [3:0]   ddr_scene_id,
    // 阶段 9B：AUDIO/VOICE.BIN 预加载至 DDR2 27'h0C0_0000 与索引表装填
    output reg          voice_wr_en,
    output reg  [26:0]  voice_wr_addr,
    output reg  [127:0] voice_wr_data,
    output reg          voice_idx_we,
    output reg  [6:0]   voice_idx_addr,
    output reg  [63:0]  voice_idx_data,
    output reg          ddr_voice_ready
);
    localparam [4:0] START=0, ISSUE=1, WAIT_IO=2, PRIME=3, STREAM=4,
        BOOT_CHECK=5, GEOMETRY=6, GEOMETRY_CHECK=7, BEGIN_DIR=8,
        READ_DATA=9, ENTRY_FOUND=10, NOT_FOUND=11, ADVANCE=12,
        FAT_DONE=13, IDLE_READY=14, FILL_LOG=15, SUBMIT_LOG=16,
        LOG_SCANNED=17, FAIL=18, CHECK_EXTENT=19,
        FORM_BASES=20, COUNT_CLUSTERS=21, LAST_CLUSTER=22,
        SCALE_CLUSTER=23, ADD_DATA_BASE=24, ISSUE_DATA=25,
        WAIT_BMP1=26, WAIT_BMP2=27;

    localparam [2:0] OP_BOOT=0, OP_DIR=1, OP_IMAGE=2, OP_LOG=3, OP_FAT=4, OP_VOICE=5;
    localparam [2:0] FIND_IMAGES=0, FIND_SCENE_BMP=1, FIND_LOGS=2, FIND_LOG=3, FIND_AUDIO=4, FIND_VOICE_BIN=5;

    reg [4:0]  state;
    reg [2:0]  op, data_op;
    reg [2:0]  target;
    reg [8:0]  ix;
    reg [31:0] volume_start, partition_sectors;
    reg        partitioned, part_found;
    reg [7:0]  part_type, jump, spc, fats, attributes;
    reg [31:0] part_lba, part_len, total, fat_size, root;
    reg [15:0] bytes_per_sector, reserved, root_entries, fat16, total16, boot_sig, flags;
    reg [2:0]  cluster_shift;
    reg [31:0] fat_lba, data_lba, max_cluster, cluster, dir_start;
    reg [31:0] cluster_budget, remaining, next_cluster;
    reg [32:0] relative_data_start, absolute_end, partition_stop;
    reg [31:0] first_fat_lba, data_sectors, cluster_count;
    reg [31:0] cluster_index, sector_offset, cluster_start_lba;
    reg [7:0]  sec_in_cluster;
    reg [87:0] short_name;
    reg [31:0] entry_cluster, entry_size;
    reg        any_byte;
    reg [31:0] available_lba;
    reg [127:0] record;
    reg [15:0] crc;

    // 16 场景扁平缓存位图（slot 0..15）
    reg [31:0] images_dir_cluster;
    reg        images_dir_valid;
    reg [15:0] scene_loaded_mask;
    reg [15:0] scene_done_mask;
    reg [3:0]  load_scene_id;

    // 独立日志游标
    reg        logs_scanned;
    reg        log_available;
    reg [31:0] log_cluster;
    reg [7:0]  log_sec_in_cluster;
    reg [31:0] log_remaining;
    reg [31:0] log_cluster_budget;

    // 阶段 9B：AUDIO/VOICE.BIN 预加载状态
    localparam [26:0] VOICE_DDR_BASE = 27'h0C0_0000;
    reg         voice_scanned;
    reg         voice_magic_ok;
    reg [21:0]  voice_byte_pos;
    reg [127:0] voice_burst_shift;
    reg [63:0]  voice_idx_shift;

    reg [87:0] scene_bmp_name;
    always @(*) begin
        case (load_scene_id)
            4'd0:    scene_bmp_name = "B1_DAY  BMP";
            4'd1:    scene_bmp_name = "B1_NGT  BMP";
            4'd2:    scene_bmp_name = "B1_HOT  BMP";
            4'd3:    scene_bmp_name = "B1_CLD  BMP";
            4'd4:    scene_bmp_name = "B1_WET  BMP";
            4'd5:    scene_bmp_name = "B1_DRY  BMP";
            4'd6:    scene_bmp_name = "B2_DAY  BMP";
            4'd7:    scene_bmp_name = "B2_NGT  BMP";
            4'd8:    scene_bmp_name = "B2_HOT  BMP";
            4'd9:    scene_bmp_name = "B2_CLD  BMP";
            4'd10:   scene_bmp_name = "B2_WET  BMP";
            4'd11:   scene_bmp_name = "B2_DRY  BMP";
            4'd12:   scene_bmp_name = "B1_CDR  BMP";
            4'd13:   scene_bmp_name = "B2_CDR  BMP";
            4'd14:   scene_bmp_name = "B1_HDR  BMP";
            4'd15:   scene_bmp_name = "B2_HDR  BMP";
            default: scene_bmp_name = "B1_DAY  BMP";
        endcase
    end

    // 后台预加载优先级：先加载 B1_DAY(0) 与 B2_DAY(6)，再依次预加载其余 14 个气候场景
    reg       has_bg_pending;
    reg [3:0] bg_next_scene;
    always @(*) begin
        has_bg_pending = 1'b1;
        if      (!scene_done_mask[0])  bg_next_scene = 4'd0;
        else if (!scene_done_mask[6])  bg_next_scene = 4'd6;
        else if (!scene_done_mask[1])  bg_next_scene = 4'd1;
        else if (!scene_done_mask[2])  bg_next_scene = 4'd2;
        else if (!scene_done_mask[3])  bg_next_scene = 4'd3;
        else if (!scene_done_mask[4])  bg_next_scene = 4'd4;
        else if (!scene_done_mask[5])  bg_next_scene = 4'd5;
        else if (!scene_done_mask[7])  bg_next_scene = 4'd7;
        else if (!scene_done_mask[8])  bg_next_scene = 4'd8;
        else if (!scene_done_mask[9])  bg_next_scene = 4'd9;
        else if (!scene_done_mask[10]) bg_next_scene = 4'd10;
        else if (!scene_done_mask[11]) bg_next_scene = 4'd11;
        else if (!scene_done_mask[12]) bg_next_scene = 4'd12;
        else if (!scene_done_mask[13]) bg_next_scene = 4'd13;
        else if (!scene_done_mask[14]) bg_next_scene = 4'd14;
        else if (!scene_done_mask[15]) bg_next_scene = 4'd15;
        else begin
            has_bg_pending = 1'b0;
            bg_next_scene  = 4'd0;
        end
    end

    wire [87:0] expected_name = (target == FIND_IMAGES)    ? "IMAGES     "  :
                                (target == FIND_SCENE_BMP) ? scene_bmp_name :
                                (target == FIND_LOGS)      ? "LOGS       "  :
                                (target == FIND_LOG)       ? "ENVLOG  BIN"  :
                                (target == FIND_AUDIO)     ? "AUDIO      "  : "VOICE   BIN";
    wire need_directory = (target == FIND_IMAGES) || (target == FIND_LOGS) || (target == FIND_AUDIO);
    wire spc_ok         = (spc != 8'd0) && ((spc & (spc - 8'd1)) == 8'd0);
    wire [32:0] fat_area   = (fats == 8'd2) ? {fat_size, 1'b0} : {1'b0, fat_size};
    wire [8:0]  fat_offset = {cluster[6:0], 2'b00};
    wire [3:0]  mbr_offset = ix[3:0] - 4'd14;

    function [15:0] crc_byte;
        input [15:0] old;
        input [7:0]  value;
        integer i;
        reg [15:0] c;
        begin
            c = old ^ {value, 8'h00};
            for (i = 0; i < 8; i = i + 1)
                c = c[15] ? ((c << 1) ^ 16'h1021) : (c << 1);
            crc_byte = c;
        end
    endfunction

    reg [7:0] out_byte;
    always @(*) begin
        case (ix)
            9'd0:    out_byte = "E";
            9'd1:    out_byte = "N";
            9'd2:    out_byte = "V";
            9'd3:    out_byte = "1";
            9'd508:  out_byte = crc[7:0];
            9'd509:  out_byte = crc[15:8];
            9'd510:  out_byte = 8'ha5;
            9'd511:  out_byte = 8'h5a;
            default: out_byte = (ix >= 9'd4 && ix < 9'd20) ? record[7:0] : 8'h00;
        endcase
    end

    task read_sector;
        input [31:0] address;
        input [2:0]  purpose;
        begin
            cmd_lba   <= address;
            cmd_write <= 1'b0;
            cmd_valid <= 1'b1;
            op        <= purpose;
            state     <= ISSUE;
        end
    endtask

    task start_directory;
        input [31:0] start_cl;
        input [2:0]  name_to_find;
        begin
            target    <= name_to_find;
            dir_start <= start_cl;
            state     <= BEGIN_DIR;
        end
    endtask

    // 实时解析当前 scene_req_id 的 DDR2 槽位（0 ms 瞬切 + 同箱 DAY 回退）
    wire [3:0] req_clamped     = scene_req_id;
    wire       is_box2_req     = ((req_clamped >= 4'd6) && (req_clamped <= 4'd11)) ||
                                 (req_clamped == 4'd13) || (req_clamped == 4'd15);
    wire [3:0] day_fallback_id = is_box2_req ? 4'd6 : 4'd0;

    always @(posedge clk) begin
        buf_we       <= 1'b0;
        bmp_start    <= 1'b0;
        bmp_valid    <= 1'b0;
        bmp_end      <= 1'b0;
        log_pop      <= 1'b0;
        voice_wr_en  <= 1'b0;
        voice_idx_we <= 1'b0;

        if (rst || !card_ready || !ddr_calib_done) begin
            state              <= START;
            cmd_valid          <= 1'b0;
            cmd_write          <= 1'b0;
            cmd_lba            <= 32'd0;
            fs_ready           <= 1'b0;
            fs_error           <= 1'b0;
            log_full           <= 1'b0;
            bg_missing         <= 1'b0;
            volume_start       <= 32'd0;
            partition_sectors  <= 32'd0;
            partitioned        <= 1'b0;
            part_found         <= 1'b0;
            buf_addr           <= 9'd0;
            buf_wdata          <= 8'd0;
            bmp_data           <= 8'd0;
            bmp_target_slot    <= 7'd0;
            images_dir_cluster <= 32'd0;
            images_dir_valid   <= 1'b0;
            scene_loaded_mask  <= 16'd0;
            scene_done_mask    <= 16'd0;
            load_scene_id      <= 4'd0;
            logs_scanned       <= 1'b0;
            log_available      <= 1'b0;
            log_cluster        <= 32'd0;
            log_sec_in_cluster <= 8'd0;
            log_remaining      <= 32'd0;
            log_cluster_budget <= 32'd0;
            ddr_scene_ready    <= 1'b0;
            ddr_scene_id       <= 4'd0;
            voice_scanned      <= 1'b0;
            voice_magic_ok     <= 1'b0;
            voice_byte_pos     <= 22'd0;
            voice_burst_shift  <= 128'd0;
            voice_idx_shift    <= 64'd0;
            voice_wr_addr      <= VOICE_DDR_BASE;
            voice_wr_data      <= 128'd0;
            voice_idx_addr     <= 7'd0;
            voice_idx_data     <= 64'd0;
            ddr_voice_ready    <= 1'b0;
        end else begin
            // 每拍更新当前请求场景的 DDR2 就绪与槽位映射（slot == ddr_scene_id）
            if (scene_loaded_mask[req_clamped]) begin
                ddr_scene_ready <= 1'b1;
                ddr_scene_id    <= req_clamped;
                bg_missing      <= 1'b0;
            end else if (scene_loaded_mask[day_fallback_id]) begin
                ddr_scene_ready <= 1'b1;
                ddr_scene_id    <= day_fallback_id;
                bg_missing      <= 1'b0;
            end else begin
                ddr_scene_ready <= 1'b0;
                ddr_scene_id    <= req_clamped;
                if (scene_done_mask[req_clamped] && scene_done_mask[day_fallback_id])
                    bg_missing <= 1'b1;
            end

            case (state)
                START: read_sector(32'd0, OP_BOOT);

                ISSUE: if (cmd_ready) begin
                    cmd_valid <= 1'b0;
                    state     <= WAIT_IO;
                end

                WAIT_IO: begin
                    if (blk_error)
                        state <= FAIL;
                    else if (blk_done) begin
                        if (cmd_write) begin
                            log_pop <= 1'b1;
                            if (remaining == 32'd512) begin
                                log_full      <= 1'b1;
                                log_available <= 1'b0;
                                state         <= IDLE_READY;
                            end else begin
                                remaining <= remaining - 32'd512;
                                state     <= ADVANCE;
                            end
                        end else begin
                            ix       <= 9'd0;
                            buf_addr <= 9'd0;
                            any_byte <= 1'b0;
                            state    <= PRIME;
                        end
                    end
                end

                PRIME: begin
                    buf_addr <= 9'd1;
                    state    <= STREAM;
                end

                STREAM: begin
                    ix       <= ix + 9'd1;
                    buf_addr <= buf_addr + 9'd1;
                    case (op)
                        OP_BOOT: begin
                            case (ix)
                                9'd0:                   jump                  <= buf_rdata;
                                9'd11:                  bytes_per_sector[7:0] <= buf_rdata;
                                9'd12:                  bytes_per_sector[15:8]<= buf_rdata;
                                9'd13:                  spc                   <= buf_rdata;
                                9'd14:                  reserved[7:0]         <= buf_rdata;
                                9'd15:                  reserved[15:8]        <= buf_rdata;
                                9'd16:                  fats                  <= buf_rdata;
                                9'd17:                  root_entries[7:0]     <= buf_rdata;
                                9'd18:                  root_entries[15:8]    <= buf_rdata;
                                9'd19:                  total16[7:0]          <= buf_rdata;
                                9'd20:                  total16[15:8]         <= buf_rdata;
                                9'd22:                  fat16[7:0]            <= buf_rdata;
                                9'd23:                  fat16[15:8]           <= buf_rdata;
                                9'd32, 9'd33, 9'd34, 9'd35: total             <= {buf_rdata, total[31:8]};
                                9'd36, 9'd37, 9'd38, 9'd39: fat_size          <= {buf_rdata, fat_size[31:8]};
                                9'd40:                  flags[7:0]            <= buf_rdata;
                                9'd41:                  flags[15:8]           <= buf_rdata;
                                9'd44, 9'd45, 9'd46, 9'd47: root              <= {buf_rdata, root[31:8]};
                                9'd510:                 boot_sig[7:0]         <= buf_rdata;
                                9'd511: begin
                                    boot_sig[15:8] <= buf_rdata;
                                    state          <= BOOT_CHECK;
                                end
                                default: ;
                            endcase
                            if (!partitioned && ix >= 9'd446 && ix < 9'd510) begin
                                case (mbr_offset)
                                    4'd4: part_type <= buf_rdata;
                                    4'd8, 4'd9, 4'd10, 4'd11: part_lba <= {buf_rdata, part_lba[31:8]};
                                    4'd12, 4'd13, 4'd14:      part_len <= {buf_rdata, part_len[31:8]};
                                    4'd15: if (!part_found &&
                                        (part_type == 8'h0b || part_type == 8'h0c ||
                                         part_type == 8'h1b || part_type == 8'h1c) &&
                                        (part_lba != 32'd0)) begin
                                        partition_sectors <= {buf_rdata, part_len[31:8]};
                                        dir_start         <= part_lba;
                                        part_found        <= 1'b1;
                                    end
                                    default: ;
                                endcase
                            end
                        end

                        OP_DIR: begin
                            if (ix[4:0] <= 5'd10)
                                short_name <= {short_name[79:0], buf_rdata};
                            case (ix[4:0])
                                5'd0: if (buf_rdata == 8'd0) state <= NOT_FOUND;
                                5'd11: attributes <= buf_rdata;
                                5'd20: entry_cluster[23:16] <= buf_rdata;
                                5'd21: entry_cluster[31:24] <= {4'b0, buf_rdata[3:0]};
                                5'd26: entry_cluster[7:0]   <= buf_rdata;
                                5'd27: entry_cluster[15:8]  <= buf_rdata;
                                5'd28, 5'd29, 5'd30: entry_size <= {buf_rdata, entry_size[31:8]};
                                5'd31: begin
                                    entry_size <= {buf_rdata, entry_size[31:8]};
                                    if (short_name == expected_name && !attributes[3] &&
                                        attributes[4] == need_directory)
                                        state <= ENTRY_FOUND;
                                    else if (ix == 9'd511)
                                        state <= ADVANCE;
                                end
                                default: ;
                            endcase
                        end

                        OP_IMAGE: begin
                            bmp_valid <= 1'b1;
                            bmp_data  <= buf_rdata;
                            if (remaining == 32'd1) begin
                                bmp_end <= 1'b1;
                                state   <= WAIT_BMP1;
                            end else begin
                                remaining <= remaining - 32'd1;
                                if (ix == 9'd511)
                                    state <= ADVANCE;
                            end
                        end

                        OP_LOG: begin
                            any_byte <= any_byte | (buf_rdata != 8'h00);
                            if (ix == 9'd511)
                                state <= LOG_SCANNED;
                        end

                        OP_FAT: begin
                            if (ix[8:2] == fat_offset[8:2]) begin
                                case (ix[1:0])
                                    2'd0: next_cluster[7:0]   <= buf_rdata;
                                    2'd1: next_cluster[15:8]  <= buf_rdata;
                                    2'd2: next_cluster[23:16] <= buf_rdata;
                                    2'd3: begin
                                        next_cluster[31:24] <= {4'b0, buf_rdata[3:0]};
                                        state               <= FAT_DONE;
                                    end
                                endcase
                            end
                        end

                        OP_VOICE: begin
                            // 拼装 128-bit 突发与 64-bit 词条索引
                            voice_burst_shift <= {buf_rdata, voice_burst_shift[127:8]};
                            voice_idx_shift   <= {buf_rdata, voice_idx_shift[63:8]};

                            // 校验前 4 字节魔数 "VPK1"
                            if (voice_byte_pos == 22'd0)
                                voice_magic_ok <= (buf_rdata == 8'h56); // 'V'
                            else if (voice_byte_pos == 22'd1)
                                voice_magic_ok <= voice_magic_ok && (buf_rdata == 8'h50); // 'P'
                            else if (voice_byte_pos == 22'd2)
                                voice_magic_ok <= voice_magic_ok && (buf_rdata == 8'h4B); // 'K'
                            else if (voice_byte_pos == 22'd3)
                                voice_magic_ok <= voice_magic_ok && (buf_rdata == 8'h31); // '1'

                            // 解析字节 16..975 的 120 条词条索引并写入音频播放器 LUTRAM
                            if ((voice_byte_pos >= 22'd16) && (voice_byte_pos < 22'd976) &&
                                (voice_byte_pos[2:0] == 3'd7)) begin
                                voice_idx_we   <= 1'b1;
                                voice_idx_addr <= voice_byte_pos[9:3] - 7'd2;
                                voice_idx_data <= {buf_rdata, voice_idx_shift[63:8]};
                            end

                            // 每 16 字节写入 1 个 128-bit Burst 至 DDR2 27'h0C0_0000 区域
                            if (voice_byte_pos[3:0] == 4'd15) begin
                                voice_wr_en   <= 1'b1;
                                voice_wr_addr <= VOICE_DDR_BASE + {6'd0, voice_byte_pos[21:4], 3'b000};
                                voice_wr_data <= {buf_rdata, voice_burst_shift[127:8]};
                            end

                            voice_byte_pos <= voice_byte_pos + 22'd1;

                            if (remaining == 32'd1) begin
                                voice_scanned   <= 1'b1;
                                ddr_voice_ready <= voice_magic_ok;
                                state           <= IDLE_READY;
                            end else begin
                                remaining <= remaining - 32'd1;
                                if (ix == 9'd511)
                                    state <= ADVANCE;
                            end
                        end

                        default: state <= FAIL;
                    endcase
                end

                WAIT_BMP1: begin
                    // 等待 bmp_loader 在本拍采样 bmp_end 并寄存 frame_done_pulse
                    state <= WAIT_BMP2;
                end

                WAIT_BMP2: begin
                    scene_done_mask[load_scene_id] <= 1'b1;
                    if (frame_done_pulse && !bmp_error)
                        scene_loaded_mask[load_scene_id] <= 1'b1;
                    state <= IDLE_READY;
                end

                BOOT_CHECK: begin
                    if (boot_sig != 16'haa55)
                        state <= FAIL;
                    else if ((jump == 8'heb || jump == 8'he9) &&
                             bytes_per_sector == 16'd512 && spc_ok &&
                             reserved != 16'd0 && (fats == 8'd1 || fats == 8'd2) &&
                             root_entries == 16'd0 && total16 == 16'd0 &&
                             fat16 == 16'd0 && total != 32'd0 && fat_size != 32'd0) begin
                        case (spc)
                            8'd1:    cluster_shift <= 3'd0;
                            8'd2:    cluster_shift <= 3'd1;
                            8'd4:    cluster_shift <= 3'd2;
                            8'd8:    cluster_shift <= 3'd3;
                            8'd16:   cluster_shift <= 3'd4;
                            8'd32:   cluster_shift <= 3'd5;
                            8'd64:   cluster_shift <= 3'd6;
                            default: cluster_shift <= 3'd7;
                        endcase
                        state <= GEOMETRY;
                    end else if (!partitioned && part_found) begin
                        partitioned  <= 1'b1;
                        volume_start <= dir_start;
                        read_sector(dir_start, OP_BOOT);
                    end else
                        state <= FAIL;
                end

                GEOMETRY: begin
                    relative_data_start <= fat_area + {17'b0, reserved};
                    first_fat_lba       <= volume_start + {16'd0, reserved};
                    absolute_end        <= {1'b0, volume_start} + {1'b0, total};
                    partition_stop      <= {1'b0, volume_start} + {1'b0, partition_sectors};
                    state               <= CHECK_EXTENT;
                end

                CHECK_EXTENT: begin
                    if (relative_data_start >= {1'b0, total} ||
                        absolute_end > 33'h100000000 ||
                        (partitioned && (total > partition_sectors || partition_stop > 33'h100000000)) ||
                        (flags[7] && ({4'd0, flags[3:0]} >= fats)))
                        state <= FAIL;
                    else
                        state <= FORM_BASES;
                end

                FORM_BASES: begin
                    fat_lba      <= first_fat_lba + ((flags[7] && flags[0]) ? fat_size : 32'd0);
                    data_lba     <= volume_start + relative_data_start[31:0];
                    data_sectors <= total - relative_data_start[31:0];
                    state        <= COUNT_CLUSTERS;
                end

                COUNT_CLUSTERS: begin
                    cluster_count <= data_sectors >> cluster_shift;
                    state         <= LAST_CLUSTER;
                end

                LAST_CLUSTER: begin
                    max_cluster <= cluster_count + 32'd1;
                    state       <= GEOMETRY_CHECK;
                end

                GEOMETRY_CHECK: begin
                    if (root < 32'd2 || root > max_cluster || max_cluster >= 32'h0ffffff0 ||
                        (max_cluster >> 7) >= fat_size)
                        state <= FAIL;
                    else
                        start_directory(root, FIND_IMAGES);
                end

                BEGIN_DIR: begin
                    cluster        <= dir_start;
                    sec_in_cluster <= 8'd0;
                    cluster_budget <= max_cluster - 32'd1;
                    data_op        <= OP_DIR;
                    state          <= READ_DATA;
                end

                READ_DATA: begin
                    cluster_index <= cluster - 32'd2;
                    state         <= SCALE_CLUSTER;
                end

                SCALE_CLUSTER: begin
                    sector_offset <= cluster_index << cluster_shift;
                    state         <= ADD_DATA_BASE;
                end

                ADD_DATA_BASE: begin
                    cluster_start_lba <= data_lba + sector_offset;
                    state             <= ISSUE_DATA;
                end

                ISSUE_DATA: read_sector(cluster_start_lba + {24'd0, sec_in_cluster}, data_op);

                ENTRY_FOUND: begin
                    if ((target == FIND_SCENE_BMP || target == FIND_VOICE_BIN) && entry_size == 32'd0)
                        state <= NOT_FOUND;
                    else if (entry_cluster < 32'd2 || entry_cluster > max_cluster)
                        state <= FAIL;
                    else case (target)
                        FIND_IMAGES: begin
                            images_dir_cluster <= entry_cluster;
                            images_dir_valid   <= 1'b1;
                            fs_ready           <= 1'b1;
                            state              <= IDLE_READY;
                        end
                        FIND_LOGS:  start_directory(entry_cluster, FIND_LOG);
                        FIND_AUDIO: start_directory(entry_cluster, FIND_VOICE_BIN);
                        default: begin
                            cluster        <= entry_cluster;
                            sec_in_cluster <= 8'd0;
                            cluster_budget <= max_cluster - 32'd1;
                            remaining      <= entry_size;
                            if (target == FIND_SCENE_BMP) begin
                                bmp_start       <= 1'b1;
                                bmp_target_slot <= {3'd0, load_scene_id};
                                data_op         <= OP_IMAGE;
                                state           <= READ_DATA;
                            end else if (target == FIND_VOICE_BIN) begin
                                if (entry_size < 32'd1024 || entry_size > 32'h0040_0000) begin
                                    // 异常尺寸：平滑跳过，走硬件警笛兜底
                                    voice_scanned   <= 1'b1;
                                    ddr_voice_ready <= 1'b0;
                                    state           <= IDLE_READY;
                                end else begin
                                    voice_byte_pos <= 22'd0;
                                    voice_magic_ok <= 1'b0;
                                    data_op        <= OP_VOICE;
                                    state          <= READ_DATA;
                                end
                            end else if (entry_size < 32'd512 || entry_size[8:0] != 9'd0 || attributes[0]) begin
                                state <= FAIL;
                            end else begin
                                data_op <= OP_LOG;
                                state   <= READ_DATA;
                            end
                        end
                    endcase
                end

                NOT_FOUND: begin
                    if (target == FIND_IMAGES) begin
                        images_dir_valid <= 1'b0;
                        bg_missing       <= 1'b1;
                        scene_done_mask  <= 16'hFFFF;
                        start_directory(root, FIND_LOGS);
                    end else if (target == FIND_SCENE_BMP) begin
                        scene_done_mask[load_scene_id] <= 1'b1;
                        state <= IDLE_READY;
                    end else if (target == FIND_AUDIO || target == FIND_VOICE_BIN) begin
                        // AUDIO/ 或 VOICE.BIN 可选：缺失不报 fs_error，平滑走片上警笛兜底
                        voice_scanned   <= 1'b1;
                        ddr_voice_ready <= 1'b0;
                        state           <= IDLE_READY;
                    end else begin
                        // LOGS/ 或 ENVLOG.BIN 可选：缺失不置 fs_error
                        logs_scanned  <= 1'b1;
                        log_available <= 1'b0;
                        fs_ready      <= 1'b1;
                        state         <= IDLE_READY;
                    end
                end

                ADVANCE: begin
                    if (({1'b0, sec_in_cluster} + 9'd1) < {1'b0, spc}) begin
                        sec_in_cluster <= sec_in_cluster + 8'd1;
                        state          <= READ_DATA;
                    end else begin
                        read_sector(fat_lba + (cluster >> 7), OP_FAT);
                    end
                end

                FAT_DONE: begin
                    if (next_cluster >= 32'h0ffffff8 && data_op == OP_DIR)
                        state <= NOT_FOUND;
                    else if (next_cluster < 32'd2 || next_cluster > max_cluster ||
                             next_cluster == cluster || cluster_budget <= 32'd1)
                        state <= FAIL;
                    else begin
                        cluster        <= next_cluster;
                        sec_in_cluster <= 8'd0;
                        cluster_budget <= cluster_budget - 32'd1;
                        state          <= READ_DATA;
                    end
                end

                LOG_SCANNED: begin
                    logs_scanned <= 1'b1;
                    if (!any_byte) begin
                        available_lba      <= cmd_lba;
                        log_cluster        <= cluster;
                        log_sec_in_cluster <= sec_in_cluster;
                        log_remaining      <= remaining;
                        log_cluster_budget <= cluster_budget;
                        log_available      <= 1'b1;
                        fs_ready           <= 1'b1;
                        state              <= IDLE_READY;
                    end else if (remaining == 32'd512) begin
                        log_available <= 1'b0;
                        fs_ready      <= 1'b1;
                        log_full      <= 1'b1;
                        state         <= IDLE_READY;
                    end else begin
                        remaining <= remaining - 32'd512;
                        state     <= ADVANCE;
                    end
                end

                IDLE_READY: begin
                    if (images_dir_valid && !scene_done_mask[req_clamped]) begin
                        // 1) 最高优先级：加载当前前台请求场景（~0.6s 首图出画）
                        load_scene_id <= req_clamped;
                        start_directory(images_dir_cluster, FIND_SCENE_BMP);
                    end else if (!logs_scanned) begin
                        // 2) 当前场景就绪后扫描一次可选 LOGS/ENVLOG.BIN
                        start_directory(root, FIND_LOGS);
                    end else if (!voice_scanned) begin
                        // 3) 预加载可选 AUDIO/VOICE.BIN 至 DDR2 27'h0C0_0000（~0.4s）
                        start_directory(root, FIND_AUDIO);
                    end else if (log_available && !log_full && log_valid) begin
                        // 4) 写入待落盘日志扇区
                        cluster        <= log_cluster;
                        sec_in_cluster <= log_sec_in_cluster;
                        remaining      <= log_remaining;
                        cluster_budget <= log_cluster_budget;
                        data_op        <= OP_LOG;
                        record         <= log_data;
                        crc            <= 16'hffff;
                        ix             <= 9'd0;
                        state          <= FILL_LOG;
                    end else if (images_dir_valid && has_bg_pending) begin
                        // 5) 后台静默预加载其余静态母版到 DDR2
                        load_scene_id <= bg_next_scene;
                        start_directory(images_dir_cluster, FIND_SCENE_BMP);
                    end
                end

                FILL_LOG: begin
                    buf_addr  <= ix;
                    buf_we    <= 1'b1;
                    buf_wdata <= out_byte;
                    if (ix < 9'd20)
                        crc <= crc_byte(crc, out_byte);
                    if (ix >= 9'd4 && ix < 9'd20)
                        record <= {8'b0, record[127:8]};
                    ix <= ix + 9'd1;
                    if (ix == 9'd511)
                        state <= SUBMIT_LOG;
                end

                SUBMIT_LOG: begin
                    cmd_lba   <= available_lba;
                    cmd_write <= 1'b1;
                    cmd_valid <= 1'b1;
                    state     <= ISSUE;
                end

                FAIL: begin
                    fs_error <= 1'b1;
                    fs_ready <= 1'b0;
                end

                default: state <= FAIL;
            endcase
        end
    end
endmodule

`default_nettype wire

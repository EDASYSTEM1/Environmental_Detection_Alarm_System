// ============================================================================
//  modules/m_storage/sim/tb_fat32_store.v
//  FAT32 扁平 12 槽目录 (IMAGES/B{1,2}_{DAY..DRY}.BMP) 预加载 + 0 ms 瞬切 + 可选日志测试
// ============================================================================
`timescale 1ns/1ps

module tb_fat32_store;
    reg clk = 0;
    always #5 clk = ~clk;

    reg        rst = 1, card_ready = 0, ddr_calib_done = 0, blk_done = 0, blk_error = 0;
    reg  [3:0] scene_req_id = 4'd0;
    reg        frame_done_pulse = 0, bmp_error = 0;
    wire       cmd_valid, cmd_write;
    wire [31:0] cmd_lba;
    reg        busy = 0, fail_write = 0;
    wire       cmd_ready = !busy;
    wire [8:0] buf_addr;
    wire       buf_we;
    wire [7:0] buf_wdata;
    reg  [7:0] buf_rdata;
    reg  [7:0] ram  [0:511];
    reg  [7:0] disk [0:799*512-1];
    reg        log_valid = 0;
    reg [127:0] log_data = 128'h100f0e0d0c0b0a090807060504030201;
    wire       bmp_start, bmp_end, bmp_valid, log_pop, fs_ready, log_full, fs_error, bg_missing;
    wire [6:0] bmp_target_slot;
    wire [7:0] bmp_data;
    wire       ddr_scene_ready;
    wire [3:0] ddr_scene_id;

    fat32_store dut (
        .clk              (clk),
        .rst              (rst),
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
        .bmp_data         (bmp_data),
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
        .ddr_scene_id     (ddr_scene_id)
    );

    integer k, block, latency;
    reg     writing;
    integer writes = 0, bytes_seen = 0, pictures = 0, pops = 0, ticks = 0;
    reg [6:0] last_slot = 0;
    reg [7:0] slot_first_byte [0:15];

    always @(posedge clk) begin
        ticks = ticks + 1;
        if (ticks > 600000) $fatal(1, "FAT test timeout, state=%0d op=%0d", dut.state, dut.op);
        if (buf_we) ram[buf_addr] <= buf_wdata;
        buf_rdata        <= ram[buf_addr];
        blk_done         <= 0;
        blk_error        <= 0;
        frame_done_pulse <= 0;
        bmp_error        <= 0;

        if (cmd_valid && cmd_ready) begin
            if (cmd_lba >= 799) $fatal(1, "unexpected physical LBA %0d", cmd_lba);
            block   <= cmd_lba;
            writing <= cmd_write;
            latency <= 2;
            busy    <= 1;
        end
        if (busy) begin
            if (latency != 0) latency <= latency - 1;
            else begin
                if (writing && fail_write) blk_error <= 1;
                else begin
                    for (k = 0; k < 512; k = k + 1)
                        if (writing) disk[block * 512 + k] <= ram[k];
                        else         ram[k] <= disk[block * 512 + k];
                    blk_done <= 1;
                    if (writing) writes = writes + 1;
                end
                busy <= 0;
            end
        end

        if (bmp_start) begin
            bytes_seen = 0;
            last_slot  = bmp_target_slot;
        end
        if (bmp_valid) begin
            if (bytes_seen == 0 && last_slot < 7'd16)
                slot_first_byte[last_slot] = bmp_data;
            bytes_seen = bytes_seen + 1;
        end
        if (bmp_end) begin
            if (bytes_seen != 527 || !bmp_valid) $fatal(1, "wrong BMP length %0d", bytes_seen);
            pictures         = pictures + 1;
            frame_done_pulse <= 1'b1; // 模拟 bmp_loader 在 bmp_end 次拍输出 frame_done_pulse
        end
        if (log_pop) pops = pops + 1;
    end

    integer vol0, first_fat, data_base, sectors_per_cluster;

    function integer cl_lba;
        input integer cl;
        begin cl_lba = data_base + (cl - 2) * sectors_per_cluster; end
    endfunction

    task put32;
        input integer off;
        input [31:0] v;
        begin
            disk[off]     = v[7:0];
            disk[off + 1] = v[15:8];
            disk[off + 2] = v[23:16];
            disk[off + 3] = v[31:24];
        end
    endtask

    task fat;
        input integer cl, n;
        begin put32(first_fat * 512 + 4 * cl, n); end
    endtask

    task entry;
        input integer lba, slot;
        input [87:0] name;
        input [7:0] att;
        input integer cl, sz;
        integer o, j;
        begin
            o = lba * 512 + slot * 32;
            for (j = 0; j < 11; j = j + 1)
                disk[o + j] = name[87 - j * 8 -: 8];
            disk[o + 11] = att;
            disk[o + 20] = cl >> 16;
            disk[o + 21] = cl >> 24;
            disk[o + 26] = cl;
            disk[o + 27] = cl >> 8;
            put32(o + 28, sz);
        end
    endtask

    task fill_file;
        input integer cl0, cl1;
        input [7:0] seed;
        integer i, m;
        begin
            for (i = 0; i < 527; i = i + 1) begin
                m = (i >= 512 && sectors_per_cluster == 1) ? (cl_lba(cl1) * 512 + i - 512)
                                                           : (cl_lba(cl0) * 512 + i);
                disk[m] = (i == 0) ? seed : ((i * 7 + seed) & 255);
            end
        end
    endtask

    task prepare;
        input integer partition_base, spc_value;
        input         with_logs;
        integer i, b;
        begin
            vol0                = partition_base;
            sectors_per_cluster = spc_value;
            first_fat           = vol0 + 8;
            data_base           = first_fat + 600;
            for (i = 0; i < 799 * 512; i = i + 1) disk[i] = 0;
            if (vol0 != 0) begin
                disk[450] = 8'h83; put32(454, 1); put32(458, 5);
                disk[466] = 8'h0c; put32(470, vol0); put32(474, 136000);
                disk[510] = 8'h55; disk[511] = 8'haa;
            end
            b = vol0 * 512;
            disk[b]      = 8'heb;
            disk[b + 12] = 2;
            disk[b + 13] = spc_value;
            disk[b + 14] = 8;
            disk[b + 16] = 1;
            put32(b + 32, 68000 * spc_value);
            put32(b + 36, 600);
            put32(b + 44, 2);
            disk[b + 510] = 8'h55;
            disk[b + 511] = 8'haa;

            // Root 2 -> 6; IMAGES=4, LOGS=5
            fat(2, 6); fat(6, 32'h0fffffff);
            fat(4, 32'h0ffffff8);
            fat(5, 32'h0fffffff);
            // Flat BMP files under IMAGES/:
            //   B1_DAY.BMP: 14->15 (seed 0x11 -> slot 0)
            //   B2_DAY.BMP: 16->17 (seed 0x21 -> slot 6)
            //   B2_HOT.BMP: 18->19 (seed 0x31 -> slot 8)
            fat(14, 15); fat(15, 32'h0fffffff);
            fat(16, 17); fat(17, 32'h0fffffff);
            fat(18, 19); fat(19, 32'h0fffffff);
            // ENVLOG.BIN: 11 -> 12 -> 13
            fat(11, 12); fat(12, 13); fat(13, 32'h0fffffff);

            for (i = 0; i < spc_value * 16; i = i + 1)
                disk[cl_lba(2) * 512 + i * 32] = 8'he5;
            entry(cl_lba(2), 2, "LOGS       ", 8'h0f, 24, 0);

            entry(cl_lba(6), 0, "IMAGES     ", 8'h10, 4, 0);
            if (with_logs)
                entry(cl_lba(6), 1, "LOGS       ", 8'h10, 5, 0);

            // IMAGES/ 扁平目录文件
            entry(cl_lba(4), 0, "B1_DAY  BMP", 8'h20, 14, 527);
            entry(cl_lba(4), 1, "B2_DAY  BMP", 8'h20, 16, 527);
            entry(cl_lba(4), 2, "B2_HOT  BMP", 8'h20, 18, 527);
            fill_file(14, 15, 8'h11);
            fill_file(16, 17, 8'h21);
            fill_file(18, 19, 8'h31);

            if (with_logs) begin
                entry(cl_lba(5), 0, "ENVLOG  BIN", 8'h20, 11, 1536);
                disk[cl_lba(11) * 512 + 511] = 8'h71;
            end
        end
    endtask

    task remount;
        begin
            @(negedge clk); card_ready = 0; ddr_calib_done = 0; log_valid = 0; rst = 1;
            repeat (4) @(negedge clk);
            rst = 0; card_ready = 1; ddr_calib_done = 1;
        end
    endtask

    task write_once;
        begin
            @(negedge clk); log_valid = 1;
            wait (log_pop);
            @(negedge clk); log_valid = 0;
            @(negedge clk);
        end
    endtask

    initial begin
        // 1) MBR + LOGS: 挂载后前台优先加载 B1_DAY (slot 0)，随后后台预加载 B2_DAY (slot 6) 与 B2_HOT (slot 8)
        scene_req_id = 4'd0;
        prepare(7, 1, 1);
        remount();

        wait (pictures == 3 && fs_ready);
        repeat (50) @(posedge clk);
        if (fs_error || !ddr_scene_ready || ddr_scene_id != 4'd0)
            $fatal(1, "B1_DAY load failed: err=%b rdy=%b id=%0d",
                   fs_error, ddr_scene_ready, ddr_scene_id);
        if (slot_first_byte[0] != 8'h11 || slot_first_byte[6] != 8'h21 || slot_first_byte[8] != 8'h31)
            $fatal(1, "DDR2 slot mapping mismatch: [0]=%02x [6]=%02x [8]=%02x",
                   slot_first_byte[0], slot_first_byte[6], slot_first_byte[8]);

        // 2) 0 ms 瞬切至已缓存的 B2_HOT (scene 8 -> slot 8)
        @(negedge clk); scene_req_id = 4'd8;
        repeat (3) @(posedge clk);
        if (!ddr_scene_ready || ddr_scene_id != 4'd8)
            $fatal(1, "0ms switch to B2_HOT failed: rdy=%b id=%0d", ddr_scene_ready, ddr_scene_id);

        // 3) 切换至缺失文件 B2_DRY (scene 11) -> 自动回退同箱 B2_DAY (slot 6)
        @(negedge clk); scene_req_id = 4'd11;
        repeat (500) @(posedge clk);
        if (!ddr_scene_ready || ddr_scene_id != 4'd6)
            $fatal(1, "fallback B2_DRY -> B2_DAY failed: rdy=%b id=%0d", ddr_scene_ready, ddr_scene_id);

        // 4) 写日志（跳过 torn sector 11 -> 写 12, 再写 13 并置 log_full）
        write_once();
        if (writes != 1 || disk[cl_lba(11) * 512 + 511] != 8'h71 || disk[cl_lba(12) * 512] != "E")
            $fatal(1, "log write 1 failed");
        write_once();
        wait (log_full);
        if (writes != 2 || disk[cl_lba(13) * 512] != "E")
            $fatal(1, "log write 2 failed");

        // 5) 纯图片卡（无 LOGS/）：必须 fs_ready=1 且 fs_error=0
        scene_req_id = 4'd0;
        pictures     = 0;
        prepare(0, 2, 0);
        remount();
        wait (pictures == 3 && fs_ready);
        repeat (50) @(posedge clk);
        if (fs_error || !ddr_scene_ready)
            $fatal(1, "image-only card without LOGS failed");

        // 6) 无 IMAGES/ 目录的空卡：必须 ddr_scene_ready=0, bg_missing=1, fs_error=0
        prepare(0, 1, 0);
        disk[cl_lba(6) * 512] = 0;
        remount();
        wait (fs_ready || fs_error);
        repeat (20) @(posedge clk);
        if (fs_error || ddr_scene_ready || !bg_missing)
            $fatal(1, "missing IMAGES fallback failed: err=%b rdy=%b miss=%b",
                   fs_error, ddr_scene_ready, bg_missing);

        $display("==== FAT32_STORE TEST PASSED ====");
        $finish;
    end
endmodule

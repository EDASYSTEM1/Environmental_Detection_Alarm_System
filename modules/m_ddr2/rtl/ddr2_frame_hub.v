// ============================================================================
//  modules/m_ddr2/rtl/ddr2_frame_hub.v
//  Nexys A7-100T 板载 128 MiB DDR2 帧缓存枢纽（MIG Native 128-bit UI）
//
//  架构：
//    1. 写路径（100 MHz sys_clk -> 81.25 MHz ui_clk）：
//       64x155 格雷码异步写 FIFO（27-bit halfword 地址 + 128-bit 8 像素 RGB565）
//    2. 读路径（74.25 MHz pix_clk <-> 81.25 MHz ui_clk）：
//       每行 x==0 预取下一行（y=103..g_bot-2 -> next_y=104..g_bot-1），
//       连续读取 141 个 128-bit Burst (= 1128 像素) 写入 8-Lane 乒乓行缓存；
//       pix_clk 侧严格 2 拍读延迟，精准对齐 vga_render_home_scene 的 Stage 2。
//    3. 仲裁策略（ui_clk）：严格读优先（VGA 扫描行预取 > TF 卡后台写入）。
//    4. 非综合分支（ifndef SYNTHESIS）：内置行为级 DDR2 模型（覆盖 slot 0..2），
//       完整保留异步写 FIFO、读优先仲裁与 8-Lane 乒乓行缓存供 xsim 验证。
// ============================================================================
`timescale 1ns / 1ps
`default_nettype none

module ddr2_frame_hub (
    // 100 MHz 系统写入侧
    input  wire         sys_clk,
    input  wire         sys_rst,
    input  wire         clk_200m,
    input  wire         clk_200m_locked,
    input  wire         wr_en,
    input  wire [26:0]  wr_addr,         // 16-bit halfword 地址（8 对齐）
    input  wire [127:0] wr_data,         // 8 x 16-bit RGB565 像素（低位为左像素）
    output wire         wr_full,
    output wire         ddr_calib_done,  // 同步至 sys_clk 的 DDR2 初始化完成标志

    // 100 MHz 音频单 Burst 读侧（阶段 9B：优先级 VGA > 音频 > TF 写）
    input  wire         aud_rd_req,      // 1 拍读请求脉冲（需在空闲时发起）
    input  wire [26:0]  aud_rd_addr,     // 16-bit halfword 地址（8 对齐，基址 27'h0C0_0000）
    output reg          aud_rd_ack,      // 1 拍读完成脉冲（sys_clk 域）
    output reg  [127:0] aud_rd_data,     // 16 字节 8-bit PCM 音频突发

    // 74.25 MHz VGA 扫描读取侧
    input  wire         pix_clk,
    input  wire         pix_rst,
    input  wire         vga_rd_en,       // 1 = 当前处于 01 HOME 且 DDR2 场景有效
    input  wire [6:0]   vga_frame_slot,  // 当前场景槽位 0..11
    input  wire [10:0]  vga_x,           // 0..1279
    input  wire [9:0]   vga_y,           // 0..719
    input  wire [9:0]   vga_g_bot,       // 622（标准 HUD）或 672（紧凑 HUD）
    input  wire signed [2:0] vga_ripple_dx, // 扫描线海面水平折射偏移 (-4..+3 px，非海面为 0)
    output reg  [15:0]  vga_rd_pixel_s2, // Stage 2 对齐的 RGB565 像素
    output wire         vga_underrun,    // 行预取欠载诊断标志（同步至 sys_clk）

    // DDR2 物理芯片引脚（由 MIG 内部 XDC 约束）
    output wire [12:0]  ddr2_addr,
    output wire [2:0]   ddr2_ba,
    output wire         ddr2_cas_n,
    output wire [0:0]   ddr2_ck_n,
    output wire [0:0]   ddr2_ck_p,
    output wire [0:0]   ddr2_cke,
    output wire         ddr2_ras_n,
    output wire         ddr2_we_n,
    inout  wire [15:0]  ddr2_dq,
    inout  wire [1:0]   ddr2_dqs_n,
    inout  wire [1:0]   ddr2_dqs_p,
    output wire [0:0]   ddr2_cs_n,
    output wire [1:0]   ddr2_dm,
    output wire [0:0]   ddr2_odt
);

    // ========================================================================
    // 1. MIG 7-Series DDR2 Native UI 接口（综合用真 IP，仿真用行为模型）
    // ========================================================================
    wire         ui_clk;
    wire         ui_clk_sync_rst;
    wire         init_calib_complete;

    reg  [26:0]  app_addr;
    reg  [2:0]   app_cmd;
    reg          app_en;
    wire         app_rdy;
    reg  [127:0] app_wdf_data;
    reg          app_wdf_wren;
    reg          app_wdf_end;
    wire         app_wdf_rdy;
    wire [127:0] app_rd_data;
    wire         app_rd_data_end;
    wire         app_rd_data_valid;

    // u_ddr2_clk 的 MMCME2_BASE 已在 sys_rst 置位时失锁拉低 clk_200m_locked，直连消除 CDC-10 组合门
    wire         mig_sys_rst_n = clk_200m_locked;

`ifdef SYNTHESIS
    mig_ddr2 u_mig_ddr2 (
        .ddr2_addr           (ddr2_addr),
        .ddr2_ba             (ddr2_ba),
        .ddr2_cas_n          (ddr2_cas_n),
        .ddr2_ck_n           (ddr2_ck_n),
        .ddr2_ck_p           (ddr2_ck_p),
        .ddr2_cke            (ddr2_cke),
        .ddr2_ras_n          (ddr2_ras_n),
        .ddr2_we_n           (ddr2_we_n),
        .ddr2_dq             (ddr2_dq),
        .ddr2_dqs_n          (ddr2_dqs_n),
        .ddr2_dqs_p          (ddr2_dqs_p),
        .ddr2_cs_n           (ddr2_cs_n),
        .ddr2_dm             (ddr2_dm),
        .ddr2_odt            (ddr2_odt),
        .init_calib_complete (init_calib_complete),
        .app_addr            (app_addr),
        .app_cmd             (app_cmd),
        .app_en              (app_en),
        .app_wdf_data        (app_wdf_data),
        .app_wdf_end         (app_wdf_end),
        .app_wdf_wren        (app_wdf_wren),
        .app_wdf_mask        (16'h0000),
        .app_rd_data         (app_rd_data),
        .app_rd_data_end     (app_rd_data_end),
        .app_rd_data_valid   (app_rd_data_valid),
        .app_rdy             (app_rdy),
        .app_wdf_rdy         (app_wdf_rdy),
        .app_sr_req          (1'b0),
        .app_ref_req         (1'b0),
        .app_zq_req          (1'b0),
        .app_sr_active       (),
        .app_ref_ack         (),
        .app_zq_ack          (),
        .ui_clk              (ui_clk),
        .ui_clk_sync_rst     (ui_clk_sync_rst),
        .sys_clk_i           (clk_200m),
        .sys_rst             (mig_sys_rst_n)
    );
`else
    // 仿真行为模型：81.25 MHz ui_clk + 262,144 x 128-bit (4 MiB，完整覆盖 slot 0..2)
    assign ddr2_addr  = 13'd0;
    assign ddr2_ba    = 3'd0;
    assign ddr2_cas_n = 1'b1;
    assign ddr2_ck_n  = 1'b1;
    assign ddr2_ck_p  = 1'b0;
    assign ddr2_cke   = 1'b0;
    assign ddr2_ras_n = 1'b1;
    assign ddr2_we_n  = 1'b1;
    assign ddr2_cs_n  = 1'b1;
    assign ddr2_dm    = 2'b00;
    assign ddr2_odt   = 1'b0;

    reg        sim_ui_clk = 1'b0;
    reg [3:0]  sim_rst_cnt = 4'd0;
    reg        sim_ui_rst = 1'b1;
    reg        sim_calib  = 1'b0;

    always #6.154 sim_ui_clk = ~sim_ui_clk; // ~81.25 MHz

    always @(posedge sim_ui_clk or negedge mig_sys_rst_n) begin
        if (!mig_sys_rst_n) begin
            sim_rst_cnt <= 4'd0;
            sim_ui_rst  <= 1'b1;
            sim_calib   <= 1'b0;
        end else begin
            if (sim_rst_cnt < 4'd8) begin
                sim_rst_cnt <= sim_rst_cnt + 4'd1;
                sim_ui_rst  <= (sim_rst_cnt < 4'd3);
                sim_calib   <= 1'b0;
            end else begin
                sim_ui_rst  <= 1'b0;
                sim_calib   <= 1'b1;
            end
        end
    end

    assign ui_clk              = sim_ui_clk;
    assign ui_clk_sync_rst     = sim_ui_rst;
    assign init_calib_complete = sim_calib;

    // 行为存储体：按 app_addr[23:3] 索引 2,097,152 个 128-bit 突发字（32 MiB，完整覆盖 16 槽 0..15 零冲突）
    reg [127:0] sim_mem [0:2097151];

    // 4 拍读返回流水线 + 周期性背压模拟真实 MIG 行为
    reg [2:0]   sim_bp_cnt;
    reg [3:0]   sim_rd_vld_pipe;
    reg [127:0] sim_rd_dat_pipe [0:3];
    reg         sim_wr_cmd_pend;
    reg [20:0]  sim_wr_cmd_addr;
    reg         sim_wr_dat_pend;
    reg [127:0] sim_wr_dat_val;

    assign app_rdy           = sim_calib && (sim_bp_cnt != 3'd7);
    assign app_wdf_rdy       = sim_calib && (sim_bp_cnt != 3'd6);
    assign app_rd_data       = sim_rd_dat_pipe[3];
    assign app_rd_data_valid = sim_rd_vld_pipe[3];
    assign app_rd_data_end   = sim_rd_vld_pipe[3];

    wire sim_accept_cmd = app_en && app_rdy;
    wire sim_accept_wdf = app_wdf_wren && app_wdf_rdy;

    always @(posedge sim_ui_clk) begin
        if (sim_ui_rst) begin
            sim_bp_cnt      <= 3'd0;
            sim_rd_vld_pipe <= 4'd0;
            sim_wr_cmd_pend <= 1'b0;
            sim_wr_cmd_addr <= 21'd0;
            sim_wr_dat_pend <= 1'b0;
            sim_wr_dat_val  <= 128'd0;
        end else begin
            sim_bp_cnt <= sim_bp_cnt + 3'd1;

            // 读流水线推进
            sim_rd_vld_pipe    <= {sim_rd_vld_pipe[2:0], (sim_accept_cmd && (app_cmd == 3'b001))};
            sim_rd_dat_pipe[0] <= sim_mem[app_addr[23:3]];
            sim_rd_dat_pipe[1] <= sim_rd_dat_pipe[0];
            sim_rd_dat_pipe[2] <= sim_rd_dat_pipe[1];
            sim_rd_dat_pipe[3] <= sim_rd_dat_pipe[2];

            // 写命令与写数据配对落盘（支持同拍或先后到达）
            if (sim_accept_cmd && (app_cmd == 3'b000) && sim_accept_wdf) begin
                sim_mem[app_addr[23:3]] <= app_wdf_data;
            end else begin
                if (sim_accept_cmd && (app_cmd == 3'b000)) begin
                    if (sim_wr_dat_pend) begin
                        sim_mem[app_addr[23:3]] <= sim_wr_dat_val;
                        sim_wr_dat_pend         <= 1'b0;
                    end else begin
                        sim_wr_cmd_pend <= 1'b1;
                        sim_wr_cmd_addr <= app_addr[23:3];
                    end
                end
                if (sim_accept_wdf) begin
                    if (sim_wr_cmd_pend) begin
                        sim_mem[sim_wr_cmd_addr] <= app_wdf_data;
                        sim_wr_cmd_pend          <= 1'b0;
                    end else begin
                        sim_wr_dat_pend <= 1'b1;
                        sim_wr_dat_val  <= app_wdf_data;
                    end
                end
            end
        end
    end
`endif

    // ========================================================================
    // 2. init_calib_complete & underrun 2-FF 同步至 sys_clk 域
    // ========================================================================
    (* ASYNC_REG = "TRUE" *) reg [1:0] calib_sync;
    (* ASYNC_REG = "TRUE" *) reg [1:0] underrun_sync;
    reg ui_underrun_r;

    always @(posedge sys_clk) begin
        if (sys_rst) begin
            calib_sync    <= 2'b00;
            underrun_sync <= 2'b00;
        end else begin
            calib_sync    <= {calib_sync[0], init_calib_complete};
            underrun_sync <= {underrun_sync[0], ui_underrun_r};
        end
    end

    assign ddr_calib_done = calib_sync[1];
    assign vga_underrun   = underrun_sync[1];

    // ========================================================================
    // 2.5 音频单 Burst 读握手（sys_clk 100 MHz <-> ui_clk 81.25 MHz）
    // ========================================================================
    reg         aud_busy_sys;
    reg         aud_req_tog_sys;
    reg [26:0]  aud_req_addr_sys;
    (* ASYNC_REG = "TRUE" *) reg [2:0] aud_ack_sync;
    reg         aud_ack_tog_ui;
    reg [127:0] aud_rd_data_ui;

    wire aud_ack_pulse_sys = (aud_ack_sync[2] ^ aud_ack_sync[1]);

    always @(posedge sys_clk) begin
        if (sys_rst) begin
            aud_busy_sys     <= 1'b0;
            aud_req_tog_sys  <= 1'b0;
            aud_req_addr_sys <= 27'd0;
            aud_ack_sync     <= 3'b000;
            aud_rd_ack       <= 1'b0;
            aud_rd_data      <= 128'd0;
        end else begin
            aud_ack_sync <= {aud_ack_sync[1:0], aud_ack_tog_ui};
            aud_rd_ack   <= 1'b0;

            if (aud_ack_pulse_sys) begin
                aud_busy_sys <= 1'b0;
                aud_rd_ack   <= 1'b1;
                aud_rd_data  <= aud_rd_data_ui;
            end else if (aud_rd_req && !aud_busy_sys && ddr_calib_done) begin
                aud_busy_sys     <= 1'b1;
                aud_req_addr_sys <= aud_rd_addr;
                aud_req_tog_sys  <= ~aud_req_tog_sys;
            end
        end
    end

    (* ASYNC_REG = "TRUE" *) reg [2:0] aud_req_sync;
    wire aud_req_pulse_ui = (aud_req_sync[2] ^ aud_req_sync[1]);

    // ========================================================================
    // 3. 64x155 格雷码异步写 FIFO（sys_clk 100 MHz -> ui_clk 81.25 MHz）
    // ========================================================================
    (* ram_style = "block" *) reg [154:0] wfifo_mem [0:63];

    reg [6:0] wptr_bin, wptr_gray;
    reg [6:0] rptr_bin, rptr_gray;

    (* ASYNC_REG = "TRUE" *) reg [6:0] rptr_gray_sync1, rptr_gray_sync2;
    (* ASYNC_REG = "TRUE" *) reg [6:0] wptr_gray_sync1, wptr_gray_sync2;

    wire [6:0] wptr_bin_next  = wptr_bin + 7'd1;
    wire [6:0] wptr_gray_next = (wptr_bin_next >> 1) ^ wptr_bin_next;
    assign wr_full = (wptr_gray_next == {~rptr_gray_sync2[6:5], rptr_gray_sync2[4:0]});

    wire wfifo_push = wr_en && !wr_full;

    always @(posedge sys_clk) begin
        if (sys_rst) begin
            wptr_bin        <= 7'd0;
            wptr_gray       <= 7'd0;
            rptr_gray_sync1 <= 7'd0;
            rptr_gray_sync2 <= 7'd0;
        end else begin
            rptr_gray_sync1 <= rptr_gray;
            rptr_gray_sync2 <= rptr_gray_sync1;
            if (wfifo_push) begin
                wfifo_mem[wptr_bin[5:0]] <= {wr_addr, wr_data};
                wptr_bin                 <= wptr_bin_next;
                wptr_gray                <= wptr_gray_next;
            end
        end
    end

    wire       wfifo_empty = (rptr_gray == wptr_gray_sync2);
    reg        wfifo_pop;
    reg [154:0] wfifo_dout;

    wire [6:0] rptr_bin_next  = rptr_bin + 7'd1;
    wire [6:0] rptr_gray_next = (rptr_bin_next >> 1) ^ rptr_bin_next;

    always @(posedge ui_clk) begin
        if (ui_clk_sync_rst) begin
            rptr_bin        <= 7'd0;
            rptr_gray       <= 7'd0;
            wptr_gray_sync1 <= 7'd0;
            wptr_gray_sync2 <= 7'd0;
            wfifo_dout      <= 155'd0;
        end else begin
            wptr_gray_sync1 <= wptr_gray;
            wptr_gray_sync2 <= wptr_gray_sync1;
            if (wfifo_pop && !wfifo_empty) begin
                wfifo_dout <= wfifo_mem[rptr_bin[5:0]];
                rptr_bin   <= rptr_bin_next;
                rptr_gray  <= rptr_gray_next;
            end
        end
    end

    // ========================================================================
    // 4. VGA 扫描行预取请求（pix_clk 74.25 MHz -> ui_clk 81.25 MHz）
    //    在 y = 103..vga_g_bot-2 的 x==0 处预取下一行 next_y = y+1
    //    零乘法器地址在 pix_clk 侧寄存后跨越时钟域，保证纯 FF->FF 无 CDC-10
    // ========================================================================
    reg        req_toggle_pix;
    reg [26:0] req_line_addr_pix;
    reg        req_bank_pix;

    wire [9:0]  next_src_y_w  = (vga_g_bot == 10'd672) ? (vga_y - 10'd103) : (vga_y - 10'd53);
    wire        need_prefetch = vga_rd_en && (vga_x == 11'd0) &&
                                (vga_y >= 10'd103) && (vga_y < (vga_g_bot - 10'd1));

    // slot_base(s) = s * 0xA0000 = (s<<19) + (s<<17)
    // row_off(sy)  = sy * 1128   = (sy<<10)+(sy<<6)+(sy<<5)+(sy<<3)
    wire [26:0] req_slot_base = {1'b0, vga_frame_slot, 19'd0} + {3'b0, vga_frame_slot, 17'd0};
    wire [26:0] req_row_off   = {7'd0, next_src_y_w, 10'd0} +
                                {11'd0, next_src_y_w, 6'd0} +
                                {12'd0, next_src_y_w, 5'd0} +
                                {14'd0, next_src_y_w, 3'd0};
    wire [26:0] req_line_addr_w = req_slot_base + req_row_off;

    always @(posedge pix_clk) begin
        if (pix_rst) begin
            req_toggle_pix    <= 1'b0;
            req_line_addr_pix <= 27'd0;
            req_bank_pix      <= 1'b0;
        end else if (need_prefetch) begin
            req_toggle_pix    <= ~req_toggle_pix;
            req_line_addr_pix <= req_line_addr_w;
            req_bank_pix      <= ~vga_y[0]; // next_y = y + 1 -> next_y[0] = ~y[0]
        end
    end

    (* ASYNC_REG = "TRUE" *) reg [2:0] ui_req_sync;
    wire ui_req_pulse = (ui_req_sync[2] ^ ui_req_sync[1]);

    // ========================================================================
    // 5. 8-Lane 乒乓行缓存（ui_clk 写 128-bit -> pix_clk 读 16-bit，2 拍延迟）
    //    每 Lane 512x16-bit（高位 bank 选乒乓，低 8 位 0..140 存突发序号）
    // ========================================================================
    (* ram_style = "block" *) reg [15:0] lb_lane0 [0:511];
    (* ram_style = "block" *) reg [15:0] lb_lane1 [0:511];
    (* ram_style = "block" *) reg [15:0] lb_lane2 [0:511];
    (* ram_style = "block" *) reg [15:0] lb_lane3 [0:511];
    (* ram_style = "block" *) reg [15:0] lb_lane4 [0:511];
    (* ram_style = "block" *) reg [15:0] lb_lane5 [0:511];
    (* ram_style = "block" *) reg [15:0] lb_lane6 [0:511];
    (* ram_style = "block" *) reg [15:0] lb_lane7 [0:511];

    // Stage 0 -> Stage 1 -> Stage 2 像素读流水线（精准对齐 vga_render_home_scene Stage 2）
    // 支持 60 fps 扫描线水平水波纹折射偏移（零额外 DDR2 带宽与 BRAM，边界钳位 0..1127）
    wire [10:0]        gx_off_raw = (vga_x >= 11'd76) ? (vga_x - 11'd76) : 11'd0;
    wire signed [11:0] gx_rip_s   = $signed({1'b0, gx_off_raw}) + {{9{vga_ripple_dx[2]}}, vga_ripple_dx};
    wire [10:0]        gx_off     = (gx_rip_s < 12'sd0)    ? 11'd0    :
                                    (gx_rip_s > 12'sd1127) ? 11'd1127 : gx_rip_s[10:0];

    reg [8:0]  rd_addr_s1;
    reg [2:0]  rd_lane_s1;
    reg [2:0]  rd_lane_s2;

    reg [15:0] lane0_q_s2, lane1_q_s2, lane2_q_s2, lane3_q_s2;
    reg [15:0] lane4_q_s2, lane5_q_s2, lane6_q_s2, lane7_q_s2;

    always @(posedge pix_clk) begin
        if (pix_rst) begin
            rd_addr_s1 <= 9'd0;
            rd_lane_s1 <= 3'd0;
            rd_lane_s2 <= 3'd0;
        end else begin
            rd_addr_s1 <= {vga_y[0], gx_off[10:3]};
            rd_lane_s1 <= gx_off[2:0];
            rd_lane_s2 <= rd_lane_s1;
        end
    end

    always @(posedge pix_clk) begin
        lane0_q_s2 <= lb_lane0[rd_addr_s1];
        lane1_q_s2 <= lb_lane1[rd_addr_s1];
        lane2_q_s2 <= lb_lane2[rd_addr_s1];
        lane3_q_s2 <= lb_lane3[rd_addr_s1];
        lane4_q_s2 <= lb_lane4[rd_addr_s1];
        lane5_q_s2 <= lb_lane5[rd_addr_s1];
        lane6_q_s2 <= lb_lane6[rd_addr_s1];
        lane7_q_s2 <= lb_lane7[rd_addr_s1];
    end

    always @(*) begin
        case (rd_lane_s2)
            3'd0:    vga_rd_pixel_s2 = lane0_q_s2;
            3'd1:    vga_rd_pixel_s2 = lane1_q_s2;
            3'd2:    vga_rd_pixel_s2 = lane2_q_s2;
            3'd3:    vga_rd_pixel_s2 = lane3_q_s2;
            3'd4:    vga_rd_pixel_s2 = lane4_q_s2;
            3'd5:    vga_rd_pixel_s2 = lane5_q_s2;
            3'd6:    vga_rd_pixel_s2 = lane6_q_s2;
            default: vga_rd_pixel_s2 = lane7_q_s2;
        endcase
    end

    // ========================================================================
    // 6. MIG Native UI 读优先仲裁状态机（ui_clk 81.25 MHz）
    //    每行固定 141 个 128-bit 突发（141 * 8 = 1128 像素）
    // ========================================================================
    localparam [7:0] BURSTS_PER_LINE = 8'd141;

    localparam [2:0] ARB_IDLE     = 3'd0;
    localparam [2:0] ARB_RD_CMD   = 3'd1;
    localparam [2:0] ARB_RD_WAIT  = 3'd2;
    localparam [2:0] ARB_WR_FETCH = 3'd3;
    localparam [2:0] ARB_WR_ISSUE = 3'd4;
    localparam [2:0] ARB_AUD_CMD  = 3'd5;
    localparam [2:0] ARB_AUD_WAIT = 3'd6;

    reg [2:0]  arb_state;
    reg        ui_bank_r;
    reg [26:0] rd_cur_addr;
    reg [7:0]  rd_cmd_cnt;
    reg [7:0]  rd_data_cnt;
    reg        rd_pend_req;
    reg [26:0] rd_pend_addr;
    reg        rd_pend_bank;

    reg        aud_pend_req;
    reg [26:0] aud_pend_addr;

    reg        wr_cmd_sent;
    reg        wr_wdf_sent;

    // 读回数据写入 8-Lane 乒乓行缓存
    wire lb_wr_en = (arb_state == ARB_RD_CMD || arb_state == ARB_RD_WAIT) &&
                    app_rd_data_valid && (rd_data_cnt < BURSTS_PER_LINE);
    wire [8:0] lb_wr_addr = {ui_bank_r, rd_data_cnt};

    always @(posedge ui_clk) begin
        if (lb_wr_en) begin
            lb_lane0[lb_wr_addr] <= app_rd_data[15:0];
            lb_lane1[lb_wr_addr] <= app_rd_data[31:16];
            lb_lane2[lb_wr_addr] <= app_rd_data[47:32];
            lb_lane3[lb_wr_addr] <= app_rd_data[63:48];
            lb_lane4[lb_wr_addr] <= app_rd_data[79:64];
            lb_lane5[lb_wr_addr] <= app_rd_data[95:80];
            lb_lane6[lb_wr_addr] <= app_rd_data[111:96];
            lb_lane7[lb_wr_addr] <= app_rd_data[127:112];
        end
    end

    always @(posedge ui_clk) begin
        if (ui_clk_sync_rst) begin
            ui_req_sync    <= 3'b000;
            aud_req_sync   <= 3'b000;
            aud_pend_req   <= 1'b0;
            aud_pend_addr  <= 27'd0;
            aud_ack_tog_ui <= 1'b0;
            aud_rd_data_ui <= 128'd0;
            arb_state      <= ARB_IDLE;
            ui_bank_r      <= 1'b0;
            rd_cur_addr    <= 27'd0;
            rd_cmd_cnt     <= 8'd0;
            rd_data_cnt    <= 8'd0;
            rd_pend_req    <= 1'b0;
            rd_pend_addr   <= 27'd0;
            rd_pend_bank   <= 1'b0;
            wr_cmd_sent    <= 1'b0;
            wr_wdf_sent    <= 1'b0;
            wfifo_pop      <= 1'b0;
            app_en         <= 1'b0;
            app_cmd        <= 3'b001;
            app_addr       <= 27'd0;
            app_wdf_wren   <= 1'b0;
            app_wdf_end    <= 1'b0;
            app_wdf_data   <= 128'd0;
            ui_underrun_r  <= 1'b0;
        end else begin
            ui_req_sync  <= {ui_req_sync[1:0], req_toggle_pix};
            aud_req_sync <= {aud_req_sync[1:0], aud_req_tog_sys};
            wfifo_pop    <= 1'b0;

            // 锁存异步行预取请求（若正在读前一行则标记 underrun 并排队）
            if (ui_req_pulse && init_calib_complete) begin
                if (arb_state == ARB_RD_CMD || arb_state == ARB_RD_WAIT)
                    ui_underrun_r <= 1'b1;
                rd_pend_req  <= 1'b1;
                rd_pend_addr <= req_line_addr_pix;
                rd_pend_bank <= req_bank_pix;
            end

            // 锁存异步音频单 Burst 读请求
            if (aud_req_pulse_ui && init_calib_complete) begin
                aud_pend_req  <= 1'b1;
                aud_pend_addr <= aud_req_addr_sys;
            end

            // 读返回计数器
            if (lb_wr_en) begin
                rd_data_cnt <= rd_data_cnt + 8'd1;
            end

            case (arb_state)
                ARB_IDLE: begin
                    app_en       <= 1'b0;
                    app_wdf_wren <= 1'b0;
                    app_wdf_end  <= 1'b0;
                    if (init_calib_complete) begin
                        if (rd_pend_req) begin
                            // 优先级 1：VGA 扫描行预取（141 突发整行）
                            rd_pend_req <= 1'b0;
                            ui_bank_r   <= rd_pend_bank;
                            rd_cur_addr <= rd_pend_addr;
                            rd_cmd_cnt  <= 8'd0;
                            rd_data_cnt <= 8'd0;
                            app_en      <= 1'b1;
                            app_cmd     <= 3'b001; // READ
                            app_addr    <= rd_pend_addr;
                            arb_state   <= ARB_RD_CMD;
                        end else if (aud_pend_req && !ui_req_pulse) begin
                            // 优先级 2：音频单 Burst 读（16 字节，极短不阻塞 VGA）
                            aud_pend_req <= 1'b0;
                            app_en       <= 1'b1;
                            app_cmd      <= 3'b001; // READ
                            app_addr     <= aud_pend_addr;
                            arb_state    <= ARB_AUD_CMD;
                        end else if (!wfifo_empty && !ui_req_pulse) begin
                            // 优先级 3：TF 卡写 FIFO
                            wfifo_pop   <= 1'b1;
                            arb_state   <= ARB_WR_FETCH;
                        end
                    end
                end

                ARB_RD_CMD: begin
                    if (app_en && app_rdy) begin
                        if (rd_cmd_cnt == (BURSTS_PER_LINE - 8'd1)) begin
                            app_en    <= 1'b0;
                            arb_state <= ARB_RD_WAIT;
                        end else begin
                            rd_cmd_cnt  <= rd_cmd_cnt + 8'd1;
                            rd_cur_addr <= rd_cur_addr + 27'd8;
                            app_addr    <= rd_cur_addr + 27'd8;
                        end
                    end
                end

                ARB_RD_WAIT: begin
                    app_en <= 1'b0;
                    if ((rd_data_cnt == BURSTS_PER_LINE) ||
                        (lb_wr_en && (rd_data_cnt == (BURSTS_PER_LINE - 8'd1)))) begin
                        arb_state <= ARB_IDLE;
                    end
                end

                ARB_WR_FETCH: begin
                    // 等 wfifo_pop 在本拍将 wfifo_mem 读入 wfifo_dout，下一拍再同步发出写命令与写数据
                    if (!wfifo_pop) begin
                        app_en       <= 1'b1;
                        app_cmd      <= 3'b000; // WRITE
                        app_addr     <= wfifo_dout[154:128];
                        app_wdf_wren <= 1'b1;
                        app_wdf_end  <= 1'b1;
                        app_wdf_data <= wfifo_dout[127:0];
                        wr_cmd_sent  <= 1'b0;
                        wr_wdf_sent  <= 1'b0;
                        arb_state    <= ARB_WR_ISSUE;
                    end
                end

                ARB_WR_ISSUE: begin
                    if (app_en && app_rdy) begin
                        app_en      <= 1'b0;
                        wr_cmd_sent <= 1'b1;
                    end
                    if (app_wdf_wren && app_wdf_rdy) begin
                        app_wdf_wren <= 1'b0;
                        app_wdf_end  <= 1'b0;
                        wr_wdf_sent  <= 1'b1;
                    end
                    if ((wr_cmd_sent || (app_en && app_rdy)) &&
                        (wr_wdf_sent || (app_wdf_wren && app_wdf_rdy))) begin
                        arb_state <= ARB_IDLE;
                    end
                end

                ARB_AUD_CMD: begin
                    if (app_en && app_rdy) begin
                        app_en    <= 1'b0;
                        arb_state <= ARB_AUD_WAIT;
                    end
                end

                ARB_AUD_WAIT: begin
                    app_en <= 1'b0;
                    if (app_rd_data_valid) begin
                        aud_rd_data_ui <= app_rd_data;
                        aud_ack_tog_ui <= ~aud_ack_tog_ui;
                        arb_state      <= ARB_IDLE;
                    end
                end

                default: begin
                    arb_state <= ARB_IDLE;
                end
            endcase
        end
    end

endmodule

`default_nettype wire

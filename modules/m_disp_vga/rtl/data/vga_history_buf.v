// ============================================================================
//  modules/m_disp_vga/rtl/data/vga_history_buf.v
//  3 通道 x 256 点 x 8-bit 环形波形缓冲 + 实时 MIN/MAX 统计 + 区间限值量化
//
//  运行于 74.25 MHz 像素时钟域：
//    - 零除法移位缩放至 [0..255]：
//        TEMP [-10.0..+55.0 C] -> ((v + 100) * 201) >> 9
//        HUMI [0..100.0 %]     -> (v * 262) >> 10
//        LUX  [0..1000 lx]     -> (v * 262) >> 10
//    - 首个有效采样到来时在场消隐内用 256 拍快速预填全表（消除开机 0 基线阶跃）；
//    - 1 拍同步读出 cur / prev 两点，与渲染器 Stage 1 严格对齐。
// ============================================================================
`default_nettype none

module vga_history_buf #(
    parameter integer SAMPLE_FRAMES = 30
) (
    input  wire               pix_clk,
    input  wire               pix_rst,
    input  wire               frame_start,

    input  wire signed [15:0] temp_x10,
    input  wire        [15:0] humi_x10,
    input  wire        [15:0] lux,
    input  wire signed [15:0] t_min_x10,
    input  wire signed [15:0] t_max_x10,
    input  wire        [15:0] h_min_x10,
    input  wire        [15:0] h_max_x10,
    input  wire        [15:0] l_min,
    input  wire        [15:0] l_max,
    input  wire               temp_ok,
    input  wire               humi_ok,
    input  wire               lux_ok,

    // Stage 0 读地址 (0=最旧 .. 255=最新) -> Stage 1 同步读出
    input  wire        [7:0]  rd_idx,
    output reg         [7:0]  t_cur_q,
    output reg         [7:0]  t_prev_q,
    output reg         [7:0]  h_cur_q,
    output reg         [7:0]  h_prev_q,
    output reg         [7:0]  l_cur_q,
    output reg         [7:0]  l_prev_q,

    // 量化后的实时值与 6 路警戒线 (0..255)
    output reg         [7:0]  q_t_live,
    output reg         [7:0]  q_h_live,
    output reg         [7:0]  q_l_live,
    output reg         [7:0]  q_t_min,
    output reg         [7:0]  q_t_max,
    output reg         [7:0]  q_h_min,
    output reg         [7:0]  q_h_max,
    output reg         [7:0]  q_l_min,
    output reg         [7:0]  q_l_max,

    // 运行统计极值
    output reg  signed [15:0] stat_t_min,
    output reg  signed [15:0] stat_t_max,
    output reg         [15:0] stat_h_min,
    output reg         [15:0] stat_h_max,
    output reg         [15:0] stat_l_min,
    output reg         [15:0] stat_l_max
);

    // 量化函数：TEMP [-100..550] -> [0..255]
    // u * 201 = u * (128 + 64 + 8 + 1)，零 DSP
    function [7:0] quant_temp;
        input signed [15:0] val;
        reg signed [15:0] cl;
        reg        [10:0] u;
        reg        [18:0] prod;
        begin
            if (val < -16'sd100)      cl = -16'sd100;
            else if (val > 16'sd550)  cl = 16'sd550;
            else                      cl = val;
            u    = cl + 16'sd100;
            prod = {u, 7'b0} + {1'b0, u, 6'b0} + {4'b0, u, 3'b0} + {7'b0, u};
            quant_temp = (prod[18:9] > 10'd255) ? 8'd255 : prod[16:9];
        end
    endfunction

    // 量化函数：[0..1000] -> [0..255]
    // u * 262 = u * (256 + 4 + 2)，零 DSP
    function [7:0] quant_1000;
        input [15:0] val;
        reg [10:0] u;
        reg [19:0] prod;
        begin
            u    = (val > 16'd1000) ? 11'd1000 : val[10:0];
            prod = {1'b0, u, 8'b0} + {7'b0, u, 2'b0} + {8'b0, u, 1'b0};
            quant_1000 = (prod[19:10] > 10'd255) ? 8'd255 : prod[17:10];
        end
    endfunction

    // 6 个小型 256x8 分布式 RAM（cur/prev 双副本同步写入，1 拍同步读出，0 BRAM）
    (* ram_style = "distributed" *) reg [7:0] t_ram_cur  [0:255];
    (* ram_style = "distributed" *) reg [7:0] t_ram_prev [0:255];
    (* ram_style = "distributed" *) reg [7:0] h_ram_cur  [0:255];
    (* ram_style = "distributed" *) reg [7:0] h_ram_prev [0:255];
    (* ram_style = "distributed" *) reg [7:0] l_ram_cur  [0:255];
    (* ram_style = "distributed" *) reg [7:0] l_ram_prev [0:255];

    reg [7:0]  wr_ptr;
    reg [7:0]  frame_div;
    reg        t_seeded,  h_seeded,  l_seeded;
    reg        t_seeding, h_seeding, l_seeding;
    reg [7:0]  t_seed_addr, h_seed_addr, l_seed_addr;
    reg [7:0]  t_seed_val,  h_seed_val,  l_seed_val;

    wire [7:0] qt_now = quant_temp(temp_x10);
    wire [7:0] qh_now = quant_1000(humi_x10);
    wire [7:0] ql_now = quant_1000(lux);

    wire [7:0] rd_idx_prev = (rd_idx == 8'd0) ? 8'd0 : (rd_idx - 8'd1);
    wire [7:0] rd_addr_cur  = wr_ptr + rd_idx;
    wire [7:0] rd_addr_prev = wr_ptr + rd_idx_prev;

    // 同步读出 (Stage 0 -> Stage 1)
    always @(posedge pix_clk) begin
        t_cur_q  <= t_ram_cur[rd_addr_cur];
        t_prev_q <= t_ram_prev[rd_addr_prev];
        h_cur_q  <= h_ram_cur[rd_addr_cur];
        h_prev_q <= h_ram_prev[rd_addr_prev];
        l_cur_q  <= l_ram_cur[rd_addr_cur];
        l_prev_q <= l_ram_prev[rd_addr_prev];
    end

    // 写入地址与使能（三路完全独立，单路离线绝不冻结另两路波形采样）
    reg       t_we, h_we, l_we;
    reg [7:0] t_waddr, t_wdata;
    reg [7:0] h_waddr, h_wdata;
    reg [7:0] l_waddr, l_wdata;

    always @(posedge pix_clk) begin
        if (t_we) begin
            t_ram_cur[t_waddr]  <= t_wdata;
            t_ram_prev[t_waddr] <= t_wdata;
        end
        if (h_we) begin
            h_ram_cur[h_waddr]  <= h_wdata;
            h_ram_prev[h_waddr] <= h_wdata;
        end
        if (l_we) begin
            l_ram_cur[l_waddr]  <= l_wdata;
            l_ram_prev[l_waddr] <= l_wdata;
        end
    end

    always @(posedge pix_clk) begin
        if (pix_rst) begin
            wr_ptr        <= 8'd0;
            frame_div     <= 8'd0;
            t_seeded      <= 1'b0; h_seeded    <= 1'b0; l_seeded    <= 1'b0;
            t_seeding     <= 1'b0; h_seeding   <= 1'b0; l_seeding   <= 1'b0;
            t_seed_addr   <= 8'd0; h_seed_addr <= 8'd0; l_seed_addr <= 8'd0;
            t_seed_val    <= 8'd138;
            h_seed_val    <= 8'd140;
            l_seed_val    <= 8'd82;
            t_we          <= 1'b0; h_we        <= 1'b0; l_we        <= 1'b0;
            t_waddr       <= 8'd0; t_wdata     <= 8'd0;
            h_waddr       <= 8'd0; h_wdata     <= 8'd0;
            l_waddr       <= 8'd0; l_wdata     <= 8'd0;
            q_t_live      <= 8'd138;
            q_h_live      <= 8'd140;
            q_l_live      <= 8'd82;
            q_t_min       <= 8'd109;
            q_t_max       <= 8'd157;
            q_h_min       <= 8'd89;
            q_h_max       <= 8'd191;
            q_l_min       <= 8'd20;
            q_l_max       <= 8'd166;
            stat_t_min    <= 16'sd250;
            stat_t_max    <= 16'sd250;
            stat_h_min    <= 16'd550;
            stat_h_max    <= 16'd550;
            stat_l_min    <= 16'd320;
            stat_l_max    <= 16'd320;
        end else begin
            t_we <= 1'b0;
            h_we <= 1'b0;
            l_we <= 1'b0;

            // 首帧快速 256 拍独立预填（在场消隐 49500 拍内瞬时完成）
            if (t_seeding) begin
                t_we    <= 1'b1;
                t_waddr <= t_seed_addr;
                t_wdata <= t_seed_val;
                if (t_seed_addr == 8'd255) begin
                    t_seeding <= 1'b0;
                    t_seeded  <= 1'b1;
                end else begin
                    t_seed_addr <= t_seed_addr + 8'd1;
                end
            end

            if (h_seeding) begin
                h_we    <= 1'b1;
                h_waddr <= h_seed_addr;
                h_wdata <= h_seed_val;
                if (h_seed_addr == 8'd255) begin
                    h_seeding <= 1'b0;
                    h_seeded  <= 1'b1;
                end else begin
                    h_seed_addr <= h_seed_addr + 8'd1;
                end
            end

            if (l_seeding) begin
                l_we    <= 1'b1;
                l_waddr <= l_seed_addr;
                l_wdata <= l_seed_val;
                if (l_seed_addr == 8'd255) begin
                    l_seeding <= 1'b0;
                    l_seeded  <= 1'b1;
                end else begin
                    l_seed_addr <= l_seed_addr + 8'd1;
                end
            end

            if (frame_start) begin
                // 每帧更新 6 路警戒线与实时值量化结果
                q_t_live <= qt_now;
                q_h_live <= qh_now;
                q_l_live <= ql_now;
                q_t_min  <= quant_temp(t_min_x10);
                q_t_max  <= quant_temp(t_max_x10);
                q_h_min  <= quant_1000(h_min_x10);
                q_h_max  <= quant_1000(h_max_x10);
                q_l_min  <= quant_1000(l_min);
                q_l_max  <= quant_1000(l_max);

                // 三路统计极值与首次预填完全独立
                if (temp_ok) begin
                    if (!t_seeded && !t_seeding) begin
                        stat_t_min  <= temp_x10;
                        stat_t_max  <= temp_x10;
                        t_seeding   <= 1'b1;
                        t_seed_addr <= 8'd0;
                        t_seed_val  <= qt_now;
                    end else if (t_seeded) begin
                        if (temp_x10 < stat_t_min) stat_t_min <= temp_x10;
                        if (temp_x10 > stat_t_max) stat_t_max <= temp_x10;
                    end
                end

                if (humi_ok) begin
                    if (!h_seeded && !h_seeding) begin
                        stat_h_min  <= humi_x10;
                        stat_h_max  <= humi_x10;
                        h_seeding   <= 1'b1;
                        h_seed_addr <= 8'd0;
                        h_seed_val  <= qh_now;
                    end else if (h_seeded) begin
                        if (humi_x10 < stat_h_min) stat_h_min <= humi_x10;
                        if (humi_x10 > stat_h_max) stat_h_max <= humi_x10;
                    end
                end

                if (lux_ok) begin
                    if (!l_seeded && !l_seeding) begin
                        stat_l_min  <= lux;
                        stat_l_max  <= lux;
                        l_seeding   <= 1'b1;
                        l_seed_addr <= 8'd0;
                        l_seed_val  <= ql_now;
                    end else if (l_seeded) begin
                        if (lux < stat_l_min) stat_l_min <= lux;
                        if (lux > stat_l_max) stat_l_max <= lux;
                    end
                end

                // 按 SAMPLE_FRAMES 节拍推进环形缓冲写指针
                if (frame_div >= (SAMPLE_FRAMES - 1)) begin
                    frame_div <= 8'd0;
                    if (t_seeded || h_seeded || l_seeded) begin
                        if (t_seeded && temp_ok) begin
                            t_we    <= 1'b1;
                            t_waddr <= wr_ptr;
                            t_wdata <= qt_now;
                        end
                        if (h_seeded && humi_ok) begin
                            h_we    <= 1'b1;
                            h_waddr <= wr_ptr;
                            h_wdata <= qh_now;
                        end
                        if (l_seeded && lux_ok) begin
                            l_we    <= 1'b1;
                            l_waddr <= wr_ptr;
                            l_wdata <= ql_now;
                        end
                        wr_ptr <= wr_ptr + 8'd1;
                    end
                end else begin
                    frame_div <= frame_div + 8'd1;
                end
            end
        end
    end

endmodule

`default_nettype wire

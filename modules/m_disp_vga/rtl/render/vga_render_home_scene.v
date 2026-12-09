// ============================================================================
//  modules/m_disp_vga/rtl/render/vga_render_home_scene.v
//  界面 1 (01 HOME) 双生态箱视窗混合渲染器（BOX-01 海岛箱 / BOX-02 植物玻璃箱）
//
//  架构（严格 3 级像素流水线，对齐 vga_disp 第 4 级寄存输出）：
//    - 底层：实时气候天空/温室玻璃背景 + 太阳/弯月/星空/极光/飘云/顶棚 LED 光锥
//    - 中层：288x144x2 4-bit 语义索引 Tile ROM (4x 缩放) + 气候实时重着色调色板
//    - 动效层：风电三叶轮、灯塔探照光、连续海平面/水下小鱼/浮沉小船、蓄水层水位、
//              右壁加湿喷雾/润雨、左壁风扇气流、暴雨/闪电、飘雪/霜花、萤火虫
//    - 顶层：128x32 Doom 过热火焰元胞机 + 顶部斜纹警戒横幅
// ============================================================================
`default_nettype none

module vga_render_home_scene (
    input  wire        pix_clk,
    input  wire        pix_rst,
    input  wire [10:0] x,
    input  wire [9:0]  y,
    input  wire        frame_load,
    input  wire        frame_start,
    input  wire [5:0]  frame_cnt,
    input  wire        page_is_home,     // 1 = 当前处于 01 HOME 页
    input  wire        home_box_id,      // 0 = BOX-01 Island, 1 = BOX-02 Bio-Dome
    input  wire        home_hud_compact, // 0 = g_bot 622, 1 = g_bot 672
    input  wire        lang_zh,          // 0 = EN, 1 = ZH
    input  wire [2:0]  fault_detail,     // {lux_fault, humi_fault, temp_fault}
    input  wire [5:0]  alarm_detail,     // {l_low, l_high, h_low, h_high, t_low, t_high}
    input  wire [7:0]  q_h_live,         // 0..255 归一化湿度
    input  wire [7:0]  q_l_live,         // 0..255 归一化光照
    input  wire signed [15:0] temp_x10,  // 0.1 C 有符号实时温度
    input  wire [15:0] lux,
    input  wire        led_on,
    input  wire        fan_on,
    input  wire        humid_on,
    input  wire [6:0]  humid_lvl,
    // 来自 74.25 MHz 邮箱的 DDR2 静态母版场景元数据（12 槽位：slot == ddr_scene_id）
    input  wire        ddr_scene_ready,
    input  wire [3:0]  ddr_scene_id,
    // 来自 ddr2_frame_hub 的 Stage 2 对齐 16-bit RGB565 像素
    input  wire [15:0] ddr_pix_s2,
    // 输出给 ddr2_frame_hub 的行预取与扫描线水波纹控制
    output wire        ddr_rd_en,
    output wire [6:0]  ddr_frame_slot,
    output wire [9:0]  ddr_g_bot,
    output wire signed [2:0] ddr_ripple_dx,
    output wire        tf_art_active_out,
    // 过热警戒横幅共享 2-bit AA + 16x16 中文字库接口
    output wire        haz_font_en_s1,
    output wire [7:0]  haz_font_ch_s1,
    output wire [4:0]  haz_font_row_s1,
    output wire        haz_zh_en_s1,
    output wire [8:0]  haz_zh_id_s1,
    output wire [3:0]  haz_zh_row_s1,
    input  wire [15:0] font_sm_s2,
    input  wire [15:0] font_zh_s2,
    output wire [11:0] scene_rgb
);

    `include "../data/vga_zh_ids.vh"

    // ------------------------------------------------------------------------
    // 0. DDR2 12 槽静态母版帧首同步（0 ms 瞬切，动效全由 60 fps 硬件 2D PPU 渲染）
    // ------------------------------------------------------------------------
    reg       ddr_art_active;
    reg [3:0] ddr_slot_r;

    always @(posedge pix_clk) begin
        if (pix_rst) begin
            ddr_art_active <= 1'b0;
            ddr_slot_r     <= 4'd0;
        end else if (frame_start) begin
            ddr_art_active <= ddr_scene_ready;
            ddr_slot_r     <= ddr_scene_id;
        end
    end

    assign tf_art_active_out = ddr_art_active;
    assign ddr_rd_en         = page_is_home && ddr_art_active;
    assign ddr_frame_slot    = {3'd0, ddr_slot_r};

    // ------------------------------------------------------------------------
    // 1. 帧首预计算寄存器（零像素级乘法，降低 74.25 MHz 组合逻辑深度）
    // ------------------------------------------------------------------------
    reg [9:0]  g_bot_r;
    reg [9:0]  island_top_r;
    reg [9:0]  seabed_r;
    reg [9:0]  sea_y_r;
    reg [9:0]  aq_y_r;
    reg [10:0] sun_x_r;
    reg [9:0]  sun_y_r;
    reg        boat_grounded_r;
    reg [9:0]  boat_y_r;
    reg        t_high_r, t_low_r, h_high_r, h_low_r, l_high_r, l_low_r;
    reg        is_night_r, is_dusk_r, bio_glow_r, w_lit_r;
    reg [1:0]  wt_phase_r;
    reg        lt_dir_r;
    reg [10:0] fish1_x_r, fish2_x_r;

    wire t_high_w = !fault_detail[0] && alarm_detail[0];
    wire t_low_w  = !fault_detail[0] && alarm_detail[1];
    wire h_high_w = !fault_detail[1] && alarm_detail[2];
    wire h_low_w  = !fault_detail[1] && alarm_detail[3];
    wire l_high_w = !fault_detail[2] && alarm_detail[4];
    wire l_low_w  = !fault_detail[2] && alarm_detail[5];

    wire [9:0]  g_bot_next      = home_hud_compact ? 10'd672 : 10'd622;
    wire [9:0]  seabed_next     = g_bot_next - 10'd22;
    wire [9:0]  sea_raw         = seabed_next - 10'd8 - {3'd0, q_h_live[7:1]};
    wire [9:0]  sea_min_y       = g_bot_next - 10'd146;
    wire [9:0]  sea_max_y       = seabed_next - 10'd6;
    wire [9:0]  sea_clamped     = (sea_raw < sea_min_y) ? sea_min_y :
                                  (sea_raw > sea_max_y) ? sea_max_y : sea_raw;
    wire [7:0]  l_dist          = (q_l_live >= 8'd128) ? (q_l_live - 8'd128) : (8'd128 - q_l_live);
    wire [10:0] sun_x_raw       = 11'd226 + {1'b0, q_l_live, 2'b00};
    wire        is_night_next   = !fault_detail[2] && (l_low_w || (lux < 16'd80));
    wire        is_dusk_next    = !fault_detail[2] && !is_night_next && (lux < 16'd180);

    always @(posedge pix_clk) begin
        if (pix_rst) begin
            g_bot_r         <= 10'd622;
            island_top_r    <= 10'd468;
            seabed_r        <= 10'd600;
            sea_y_r         <= 10'd528;
            aq_y_r          <= 10'd600;
            sun_x_r         <= 11'd540;
            sun_y_r         <= 10'd168;
            boat_grounded_r <= 1'b0;
            boat_y_r        <= 10'd522;
            t_high_r        <= 1'b0;
            t_low_r         <= 1'b0;
            h_high_r        <= 1'b0;
            h_low_r         <= 1'b0;
            l_high_r        <= 1'b0;
            l_low_r         <= 1'b0;
            is_night_r      <= 1'b0;
            is_dusk_r       <= 1'b0;
            bio_glow_r      <= 1'b0;
            w_lit_r         <= 1'b0;
            wt_phase_r      <= 2'd0;
            lt_dir_r        <= 1'b0;
            fish1_x_r       <= 11'd140;
            fish2_x_r       <= 11'd940;
        end else if (frame_start) begin
            g_bot_r         <= g_bot_next;
            island_top_r    <= g_bot_next - 10'd154;
            seabed_r        <= seabed_next;
            sea_y_r         <= sea_clamped;
            aq_y_r          <= g_bot_next - 10'd6 - {5'd0, q_h_live[7:3]};
            sun_x_r         <= (sun_x_raw > 11'd1040) ? 11'd1040 : sun_x_raw;
            sun_y_r         <= 10'd150 + {3'd0, l_dist[7:1]};
            boat_grounded_r <= (sea_clamped > (seabed_next - 10'd26));
            boat_y_r        <= (sea_clamped > (seabed_next - 10'd26))
                               ? (seabed_next - 10'd14)
                               : (sea_clamped - 10'd6 + {8'd0, frame_cnt[4], 1'b0});
            t_high_r        <= t_high_w;
            t_low_r         <= t_low_w;
            h_high_r        <= h_high_w;
            h_low_r         <= h_low_w;
            l_high_r        <= l_high_w;
            l_low_r         <= l_low_w;
            is_night_r      <= is_night_next;
            is_dusk_r       <= is_dusk_next;
            bio_glow_r      <= home_box_id && is_night_next && !led_on;
            w_lit_r         <= is_night_next || h_high_w || led_on;
            wt_phase_r      <= fan_on ? frame_cnt[2:1] : frame_cnt[4:3];
            lt_dir_r        <= frame_cnt[5];
            fish1_x_r       <= 11'd116 + {4'd0, frame_cnt, 1'b0};
            fish2_x_r       <= 11'd1040 - {4'd0, frame_cnt, 1'b0};
        end
    end

    // ------------------------------------------------------------------------
    // 2. 子模块：4-bit Tile ROM + Doom 火焰元胞机 + 过热横幅字库
    // ------------------------------------------------------------------------
    wire        fire_en_s3;
    wire [11:0] fire_rgb_s3;

    vga_render_doom_fire u_doom_fire (
        .pix_clk     (pix_clk),
        .pix_rst     (pix_rst),
        .x           (x),
        .y           (y),
        .frame_start (frame_start),
        .g_bot       (g_bot_r),
        .fire_active (t_high_r),
        .fire_en_s3  (fire_en_s3),
        .fire_rgb_s3 (fire_rgb_s3)
    );

    // Stage 0 组合计算：ROM 地址、背景、动态粒子、水体、过热横幅
    assign ddr_g_bot = g_bot_r;

    wire        in_glass_w = (x >= 11'd76) && (x < 11'd1204) && (y >= 10'd104) && (y < g_bot_r);
    wire [10:0] gx_off     = x - 11'd76;
    wire [9:0]  gy_off     = y - 10'd104;
    wire [8:0]  sx_w       = gx_off[10:2];
    wire [7:0]  sy_raw_w   = gy_off[9:2];
    wire [7:0]  sy_rom_w   = home_hud_compact ? sy_raw_w :
                             ((sy_raw_w <= 8'd129) ? (sy_raw_w + 8'd12) : 8'd141);
    wire [13:0] rom_base_w = home_box_id ? 14'd5184 : 14'd0;
    // 36 * sy + sx[8:3] = (sy << 5) + (sy << 2) + sx[8:3]
    wire [13:0] rom_addr_w = rom_base_w + {1'b0, sy_rom_w, 5'd0} + {4'd0, sy_rom_w, 2'd0} + {8'd0, sx_w[8:3]};

    // 过热顶部警戒横幅 (y = 104..127, t_high_r == 1, 中文 16x16 / 英文 8x12 2-bit AA)
    reg         in_haz_w;
    reg [11:0]  haz_bg_w;
    reg         haz_txt_en_w;
    reg         haz_zh_en_w;
    reg [7:0]   haz_ch_w;
    reg [8:0]   haz_zh_id_w;
    reg [3:0]   haz_frow_w;
    reg [3:0]   haz_zh_row_w;
    reg [2:0]   haz_fcol_w;
    reg [3:0]   haz_zh_col_w;

    reg [10:0]  hdx;
    reg [5:0]   hcpos;
    always @(*) begin
        in_haz_w     = 1'b0;
        haz_bg_w     = 12'hD11;
        haz_txt_en_w = 1'b0;
        haz_zh_en_w  = 1'b0;
        haz_ch_w     = 8'h20;
        haz_zh_id_w  = ZH_NONE;
        haz_frow_w   = 4'd0;
        haz_zh_row_w = 4'd0;
        haz_fcol_w   = 3'd0;
        haz_zh_col_w = 4'd0;
        hdx          = 11'd0;
        hcpos        = 6'd0;

        if (in_glass_w && t_high_r && (y < 10'd128)) begin
            in_haz_w = 1'b1;
            haz_bg_w = ((x[4:0] + y[4:0]) & 5'h10) ? 12'hD11 : 12'h300;
            if (lang_zh) begin
                // 中文居中: "高温过热告警·自动散热已启动" (14 字 x 16 = 224px -> x = 528..751, y = 108..123)
                if ((y >= 10'd108) && (y < 10'd124) && (x >= 11'd528) && (x < 11'd752)) begin
                    hdx          = x - 11'd528;
                    haz_zh_col_w = hdx[3:0];
                    haz_zh_row_w = y - 10'd108;
                    haz_zh_en_w  = 1'b1;
                    case (hdx[7:4])
                        4'd0:  haz_zh_id_w = ZH_GAO2;  4'd1:  haz_zh_id_w = ZH_WEN2;
                        4'd2:  haz_zh_id_w = ZH_GUO;   4'd3:  haz_zh_id_w = ZH_RE;
                        4'd4:  haz_zh_id_w = ZH_GAO;   4'd5:  haz_zh_id_w = ZH_JING3;
                        4'd6:  haz_zh_id_w = ZH_DIAN;  4'd7:  haz_zh_id_w = ZH_ZI;
                        4'd8:  haz_zh_id_w = ZH_DONG;  4'd9:  haz_zh_id_w = ZH_SAN;
                        4'd10: haz_zh_id_w = ZH_RE;    4'd11: haz_zh_id_w = ZH_YI2;
                        4'd12: haz_zh_id_w = ZH_QI;    4'd13: haz_zh_id_w = ZH_DONG;
                        default: haz_zh_id_w = ZH_NONE;
                    endcase
                end
            end else if ((y >= 10'd110) && (y < 10'd122) && (x >= 11'd480) && (x < 11'd800)) begin
                // 英文居中 (40 字符 x 8 = 320px -> x = 480..799, y = 110..121)
                hdx          = x - 11'd480;
                hcpos        = hdx[8:3];
                haz_fcol_w   = hdx[2:0];
                haz_frow_w   = y - 10'd110;
                haz_txt_en_w = 1'b1;
                case (hcpos) // "!! OVERHEAT DETECTED - COOLING ACTIVE !!"
                    6'd0:  haz_ch_w="!"; 6'd1:  haz_ch_w="!"; 6'd2:  haz_ch_w=" "; 6'd3:  haz_ch_w="O";
                    6'd4:  haz_ch_w="V"; 6'd5:  haz_ch_w="E"; 6'd6:  haz_ch_w="R"; 6'd7:  haz_ch_w="H";
                    6'd8:  haz_ch_w="E"; 6'd9:  haz_ch_w="A"; 6'd10: haz_ch_w="T"; 6'd11: haz_ch_w=" ";
                    6'd12: haz_ch_w="D"; 6'd13: haz_ch_w="E"; 6'd14: haz_ch_w="T"; 6'd15: haz_ch_w="E";
                    6'd16: haz_ch_w="C"; 6'd17: haz_ch_w="T"; 6'd18: haz_ch_w="E"; 6'd19: haz_ch_w="D";
                    6'd20: haz_ch_w=" "; 6'd21: haz_ch_w="-"; 6'd22: haz_ch_w=" "; 6'd23: haz_ch_w="C";
                    6'd24: haz_ch_w="O"; 6'd25: haz_ch_w="O"; 6'd26: haz_ch_w="L"; 6'd27: haz_ch_w="I";
                    6'd28: haz_ch_w="N"; 6'd29: haz_ch_w="G"; 6'd30: haz_ch_w=" "; 6'd31: haz_ch_w="A";
                    6'd32: haz_ch_w="C"; 6'd33: haz_ch_w="T"; 6'd34: haz_ch_w="I"; 6'd35: haz_ch_w="V";
                    6'd36: haz_ch_w="E"; 6'd37: haz_ch_w=" "; 6'd38: haz_ch_w="!"; 6'd39: haz_ch_w="!";
                    default: haz_ch_w=" ";
                endcase
            end
        end
    end

    // Stage 0 组合计算：天空/温室背景 + 水体 + 动态元素 + 执行器实时叠加 + 半透明光效标志
    reg [11:0] bg_rgb_w;
    reg        in_water_w;
    reg [11:0] water_rgb_w;
    reg        dyn_en_w;
    reg [11:0] dyn_rgb_w;
    reg        act_dyn_en_w;
    reg [11:0] act_dyn_rgb_w;
    reg        tf_tint_en_w;
    reg [11:0] tf_tint_rgb_w;

    reg [10:0] cone_l, cone_r;
    reg [10:0] cl_x;
    reg signed [10:0] wdx, wdy;
    reg [9:0]  wtx_px, wty_px;
    reg [9:0]  ltx_px, lty_px;
    reg [10:0] bx_diff;
    reg [9:0]  by_diff;
    reg [9:0]  fan_cy;
    reg [10:0] diag_sum;
    reg [7:0]  star_h;

    always @(*) begin
        bg_rgb_w      = 12'h135;
        in_water_w    = 1'b0;
        water_rgb_w   = 12'h16A;
        dyn_en_w      = 1'b0;
        dyn_rgb_w     = 12'hFFF;
        act_dyn_en_w  = 1'b0;
        act_dyn_rgb_w = 12'hFFF;
        tf_tint_en_w  = 1'b0;
        tf_tint_rgb_w = 12'hFE8;

        cone_l   = 11'd420;
        cone_r   = 11'd860;
        cl_x     = 11'd0;
        wdx      = 11'sd0;
        wdy      = 11'sd0;
        wtx_px   = 10'd664;
        wty_px   = island_top_r - 10'd96;
        ltx_px   = 10'd832;
        lty_px   = island_top_r - 10'd96;
        bx_diff  = 11'd0;
        by_diff  = 10'd0;
        fan_cy   = 10'd446;
        diag_sum = 11'd0;
        star_h   = 8'd0;

        if (in_glass_w) begin
            // 顶部 LED 光锥边界 (从 x=420..860 向下扩散)
            cone_l = (11'd420 > {2'd0, gy_off[9:1]}) ? (11'd420 - {2'd0, gy_off[9:1]}) : 11'd76;
            cone_r = 11'd860 + {2'd0, gy_off[9:1]};
            if (led_on && (x >= cone_l) && (x < cone_r)) begin
                tf_tint_en_w  = 1'b1;
                tf_tint_rgb_w = home_box_id ? 12'hE7F : 12'hFE8;
            end

            if (!home_box_id) begin
                // ============================================================
                // BOX-01 海岛微生态箱背景与动效
                // ============================================================
                // 1) 3 段天空渐变
                if (t_high_r) begin
                    bg_rgb_w = (gy_off < 10'd120) ? 12'h511 :
                               (gy_off < 10'd260) ? 12'hB31 : 12'hFA3;
                end else if (h_high_r) begin
                    bg_rgb_w = (gy_off < 10'd120) ? 12'h123 :
                               (gy_off < 10'd260) ? 12'h245 : 12'h357;
                end else if (t_low_r) begin
                    bg_rgb_w = (gy_off < 10'd120) ? 12'h136 :
                               (gy_off < 10'd260) ? 12'h47A : 12'hBEF;
                end else if (is_night_r) begin
                    bg_rgb_w = (gy_off < 10'd120) ? 12'h012 :
                               (gy_off < 10'd260) ? 12'h124 : 12'h136;
                end else if (is_dusk_r) begin
                    bg_rgb_w = (gy_off < 10'd120) ? 12'h225 :
                               (gy_off < 10'd260) ? 12'h536 : 12'hE74;
                end else begin
                    bg_rgb_w = (gy_off < 10'd120) ? 12'h15A :
                               (gy_off < 10'd260) ? 12'h4AE : 12'hAEF;
                end

                // 顶棚 LED 暖黄光锥叠加
                if (led_on && (x >= cone_l) && (x < cone_r) && !y[2]) begin
                    bg_rgb_w = { (bg_rgb_w[11:8] < 4'hE) ? (bg_rgb_w[11:8] + 4'h2) : 4'hF,
                                 (bg_rgb_w[7:4]  < 4'hE) ? (bg_rgb_w[7:4]  + 4'h2) : 4'hF,
                                 bg_rgb_w[3:0] };
                end

                // 极光带 (暗夜或霜寒)
                if ((t_low_r || is_night_r) && (gy_off >= 10'd36) && (gy_off < 10'd92)) begin
                    if (gy_off[5:3] == (x[7:5] ^ frame_cnt[4:2]))
                        bg_rgb_w = 12'h3FB;
                    else if (gy_off[5:3] == ((x[7:5] + 3'd2) ^ frame_cnt[4:2]))
                        bg_rgb_w = 12'h95E;
                end

                // 星空 (暗夜且非过热)
                if (is_night_r && !t_high_r && (gy_off < 10'd210)) begin
                    star_h = (x[9:2] ^ {y[6:2], 3'b101}) + (x[7:0] ^ y[7:0]);
                    if ((star_h == 8'h3A) && (x[1:0] == 2'd0) && (y[1:0] == 2'd0))
                        bg_rgb_w = (frame_cnt[4] ^ x[4]) ? 12'hFFF : 12'h8BD;
                end

                // 弯月或太阳
                if (is_night_r && !t_high_r) begin
                    if ((x >= 11'd972) && (x < 11'd1020) && (y >= 10'd154) && (y < 10'd202)) begin
                        if (!((x >= 11'd988) && (y < 10'd188)))
                            bg_rgb_w = 12'hFE9;
                    end
                end else if (!h_high_r) begin
                    if ((x + 11'd34 >= sun_x_r) && (x < sun_x_r + 11'd34) &&
                        (y + 10'd34 >= sun_y_r) && (y < sun_y_r + 10'd34)) begin
                        bg_rgb_w = t_high_r ? 12'hF30 : 12'hFA0;
                    end
                    if ((x + 11'd26 >= sun_x_r) && (x < sun_x_r + 11'd26) &&
                        (y + 10'd26 >= sun_y_r) && (y < sun_y_r + 10'd26)) begin
                        bg_rgb_w = l_high_r ? 12'hFFF : 12'hFD4;
                    end
                end

                // 3 朵飘动像素云 (随 frame_cnt 水平移动)
                cl_x = 11'd120 + {4'd0, frame_cnt, 1'b0};
                if ((y >= 10'd140) && (y < 10'd166) && (x >= cl_x) && (x < cl_x + 11'd104))
                    bg_rgb_w = h_high_r ? 12'h456 : (is_night_r ? 12'h235 : 12'hEFF);
                cl_x = 11'd520 + {5'd0, frame_cnt};
                if ((y >= 10'd172) && (y < 10'd196) && (x >= cl_x) && (x < cl_x + 11'd120))
                    bg_rgb_w = h_high_r ? 12'h345 : (is_night_r ? 12'h124 : 12'hDEF);
                cl_x = 11'd880 + {5'd0, frame_cnt};
                if ((y >= 10'd148) && (y < 10'd172) && (x >= cl_x) && (x < cl_x + 11'd96))
                    bg_rgb_w = h_high_r ? 12'h456 : (is_night_r ? 12'h235 : 12'hFFF);

                // 2) 立体半透明海水区 (y >= sea_y_r)
                if (y >= sea_y_r) begin
                    in_water_w  = 1'b1;
                    water_rgb_w = t_high_r   ? 12'hA21 :
                                  is_night_r ? 12'h125 : 12'h18C;
                    // 海面波浪线或极寒冰盖
                    if (y < sea_y_r + 10'd4) begin
                        dyn_en_w  = 1'b1;
                        dyn_rgb_w = t_low_r ? 12'hEFF :
                                    ((x[3] ^ frame_cnt[3]) ? 12'hBFF : 12'h6CE);
                    end else if (t_low_r && (y < sea_y_r + 10'd8)) begin
                        dyn_en_w  = 1'b1;
                        dyn_rgb_w = 12'hBDF;
                    end
                    // 水下 2 条迷你像素小鱼
                    if ((sea_y_r + 10'd24 < seabed_r) &&
                        (y >= sea_y_r + 10'd16) && (y < sea_y_r + 10'd24) &&
                        (x >= fish1_x_r) && (x < fish1_x_r + 11'd16)) begin
                        dyn_en_w  = 1'b1;
                        dyn_rgb_w = 12'hFA3;
                    end
                    if ((sea_y_r + 10'd34 < seabed_r) &&
                        (y >= sea_y_r + 10'd26) && (y < sea_y_r + 10'd34) &&
                        (x >= fish2_x_r) && (x < fish2_x_r + 11'd16)) begin
                        dyn_en_w  = 1'b1;
                        dyn_rgb_w = 12'h5EF;
                    end
                end

                // 3) 随水位浮沉/搁浅的小木船 (x = 170..222, y = boat_y_r-26 .. boat_y_r+14)
                if ((x >= 11'd170) && (x < 11'd222) && (y + 10'd26 >= boat_y_r) && (y < boat_y_r + 10'd16)) begin
                    bx_diff = x - 11'd170; // 0..51
                    if (y >= boat_y_r) begin
                        by_diff = y - boat_y_r;
                        if (by_diff < 10'd10) begin
                            dyn_en_w  = 1'b1;
                            dyn_rgb_w = (by_diff < 10'd4) ? 12'hA63 : 12'h742;
                        end else if ((bx_diff >= 11'd6) && (bx_diff < 11'd46)) begin
                            dyn_en_w  = 1'b1;
                            dyn_rgb_w = 12'h631;
                        end
                    end else begin
                        // 桅杆与白帆
                        if ((bx_diff >= 11'd24) && (bx_diff < 11'd27)) begin
                            dyn_en_w  = 1'b1;
                            dyn_rgb_w = 12'hDDE;
                        end else if ((bx_diff >= 11'd27) && (bx_diff < 11'd45) &&
                                     (y + 10'd24 >= boat_y_r) && (y + 10'd8 < boat_y_r)) begin
                            dyn_en_w  = 1'b1;
                            dyn_rgb_w = 12'hFFF;
                        end
                    end
                end

                // 4) 风电三叶轮 (4 相位旋转, 中心对齐 HTML 塔杆 wtx_px=662, wty_px=island_top_r-96)
                wtx_px = 10'd662;
                wty_px = island_top_r - 10'd96;
                if ((x + 11'd44 >= {1'b0, wtx_px}) && (x < {1'b0, wtx_px} + 11'd44) &&
                    (y + 10'd44 >= wty_px) && (y < wty_px + 10'd44)) begin
                    wdx = $signed(x) - $signed({1'b0, wtx_px});
                    wdy = $signed({1'b0, y}) - $signed({1'b0, wty_px});
                    if ((wdx >= -11'sd5) && (wdx <= 11'sd5) && (wdy >= -11'sd5) && (wdy <= 11'sd5)) begin
                        dyn_en_w  = 1'b1;
                        dyn_rgb_w = fan_on ? 12'h3BF : 12'h3D9;
                    end else begin
                        case (wt_phase_r)
                            2'd0: if (((wdx >= -11'sd2) && (wdx <= 11'sd2) && (wdy < 11'sd0)) ||
                                      ((wdy >= 11'sd0) && (wdx - wdy >= -11'sd3) && (wdx - wdy <= 11'sd3)) ||
                                      ((wdy >= 11'sd0) && (wdx + wdy >= -11'sd3) && (wdx + wdy <= 11'sd3))) begin
                                      dyn_en_w = 1'b1; dyn_rgb_w = 12'hFFF;
                                  end
                            2'd1: if (((wdy >= -11'sd2) && (wdy <= 11'sd2) && (wdx > 11'sd0)) ||
                                      ((wdx <= 11'sd0) && (wdx - wdy >= -11'sd3) && (wdx - wdy <= 11'sd3)) ||
                                      ((wdx <= 11'sd0) && (wdx + wdy >= -11'sd3) && (wdx + wdy <= 11'sd3))) begin
                                      dyn_en_w = 1'b1; dyn_rgb_w = 12'hFFF;
                                  end
                            2'd2: if (((wdx >= -11'sd2) && (wdx <= 11'sd2) && (wdy > 11'sd0)) ||
                                      ((wdy <= 11'sd0) && (wdx - wdy >= -11'sd3) && (wdx - wdy <= 11'sd3)) ||
                                      ((wdy <= 11'sd0) && (wdx + wdy >= -11'sd3) && (wdx + wdy <= 11'sd3))) begin
                                      dyn_en_w = 1'b1; dyn_rgb_w = 12'hFFF;
                                  end
                            default: if (((wdy >= -11'sd2) && (wdy <= 11'sd2) && (wdx < 11'sd0)) ||
                                         ((wdx >= 11'sd0) && (wdx - wdy >= -11'sd3) && (wdx - wdy <= 11'sd3)) ||
                                         ((wdx >= 11'sd0) && (wdx + wdy >= -11'sd3) && (wdx + wdy <= 11'sd3))) begin
                                         dyn_en_w = 1'b1; dyn_rgb_w = 12'hFFF;
                                     end
                        endcase
                    end
                end

                // 5) 灯塔旋转探照光束 (仅无卡 ROM 兜底模式；DDR2 动效模式下由高清帧自带真实探照光束)
                ltx_px = 10'd832;
                lty_px = island_top_r - 10'd96;
                if (!ddr_art_active && (w_lit_r || l_low_r) && (y + 10'd24 >= lty_px) && (y < lty_px + 10'd24)) begin
                    if ((lt_dir_r && (x > {1'b0, ltx_px}) && (x < {1'b0, ltx_px} + 11'd180)) ||
                        (!lt_dir_r && (x < {1'b0, ltx_px}) && (x + 11'd180 > {1'b0, ltx_px}))) begin
                        if ((x[1:0] == 2'd0) && (y[1:0] == 2'd0)) begin
                            dyn_en_w  = 1'b1;
                            dyn_rgb_w = 12'hFF8;
                        end
                    end
                end
            end else begin
                // ============================================================
                // BOX-02 赛博玻璃植物生态箱背景与动效
                // ============================================================
                if (t_high_r)
                    bg_rgb_w = (gy_off < 10'd260) ? 12'h411 : 12'h200;
                else if (bio_glow_r)
                    bg_rgb_w = (gy_off < 10'd260) ? 12'h012 : 12'h113;
                else if (t_low_r)
                    bg_rgb_w = (gy_off < 10'd260) ? 12'h135 : 12'h246;
                else
                    bg_rgb_w = (gy_off < 10'd220) ? 12'h144 :
                               (gy_off < 10'd380) ? 12'h133 : 12'h122;

                // 温室竖向玻璃桁架筋条 (每 140px 一根)
                if ((x == 11'd216) || (x == 11'd356) || (x == 11'd496) ||
                    (x == 11'd636) || (x == 11'd776) || (x == 11'd916) || (x == 11'd1056)) begin
                    bg_rgb_w = { bg_rgb_w[11:8] + 4'h1, bg_rgb_w[7:4] + 4'h2, bg_rgb_w[3:0] + 4'h2 };
                end

                // 斜向通透玻璃高光带
                diag_sum = gx_off + {1'b0, gy_off[9:1]};
                if (((diag_sum >= 11'd120) && (diag_sum < 11'd210)) ||
                    ((diag_sum >= 11'd250) && (diag_sum < 11'd286))) begin
                    bg_rgb_w = { (bg_rgb_w[11:8] < 4'hE) ? (bg_rgb_w[11:8] + 4'h1) : 4'hF,
                                 (bg_rgb_w[7:4]  < 4'hE) ? (bg_rgb_w[7:4]  + 4'h1) : 4'hF,
                                 (bg_rgb_w[3:0]  < 4'hE) ? (bg_rgb_w[3:0]  + 4'h1) : 4'hF };
                end

                // 顶棚 LED 光谱光锥 (补光时紫粉，常态暖日光)
                if ((led_on || (!bio_glow_r && !l_low_r)) && (x >= cone_l) && (x < cone_r) && !y[2]) begin
                    if (led_on) begin
                        bg_rgb_w = { (bg_rgb_w[11:8] < 4'hC) ? (bg_rgb_w[11:8] + 4'h3) : 4'hF,
                                     (bg_rgb_w[7:4]  < 4'hE) ? (bg_rgb_w[7:4]  + 4'h1) : 4'hF,
                                     (bg_rgb_w[3:0]  < 4'hC) ? (bg_rgb_w[3:0]  + 4'h3) : 4'hF };
                    end else begin
                        bg_rgb_w = { (bg_rgb_w[11:8] < 4'hE) ? (bg_rgb_w[11:8] + 4'h1) : 4'hF,
                                     (bg_rgb_w[7:4]  < 4'hD) ? (bg_rgb_w[7:4]  + 4'h2) : 4'hF,
                                     bg_rgb_w[3:0] };
                    end
                end

                // 底层陶粒蓄水排水层连续水位
                if (y >= aq_y_r) begin
                    in_water_w  = 1'b1;
                    water_rgb_w = t_low_r ? 12'hBEF : 12'h2AD;
                    if (y < aq_y_r + 10'd2) begin
                        dyn_en_w  = 1'b1;
                        dyn_rgb_w = 12'hAFF;
                    end
                end

                // 暗夜荧光孢子 / 萤火虫（离散光点，避免斜线伪影）
                if (!t_high_r && (gy_off >= 10'd40) && (gy_off < 10'd340)) begin
                    if ((((x[7:2] == (frame_cnt[5:0] ^ 6'h15)) && (y[7:2] == (frame_cnt[5:0] ^ 6'h2A))) ||
                         ((x[7:2] == (frame_cnt[5:0] + 6'd19)) && (y[7:2] == (frame_cnt[5:0] ^ 6'h0D))) ||
                         (bio_glow_r && (x[6:2] == (frame_cnt[4:0] ^ 5'h0B)) && (y[6:2] == (frame_cnt[4:0] + 5'd9)))) &&
                        (x[1:0] < 2'd3) && (y[1:0] < 2'd3)) begin
                        dyn_en_w  = 1'b1;
                        dyn_rgb_w = bio_glow_r ? (x[4] ? 12'hDF5 : 12'h4FF) : 12'hBF6;
                    end
                end
            end

            // ================================================================
            // 公共执行器与气候粒子叠加层（两箱通用）
            // ================================================================
            // 1) 右壁加湿器喷雾云团 (从 x=1190, y=352/388 向左扩散)
            if (humid_on && (x >= 11'd720) && (y >= 10'd220) && (y < 10'd430)) begin
                if (((x[5:3] + frame_cnt[3:1]) == 3'd2) && ((y[5:3] ^ x[7:5]) == 3'd3)) begin
                    dyn_en_w      = 1'b1;
                    dyn_rgb_w     = 12'hCFE;
                    act_dyn_en_w  = 1'b1;
                    act_dyn_rgb_w = 12'hCFE;
                end
            end
            // 加湿高功率润雨
            if (humid_on && (humid_lvl >= 7'd50) && (x >= 11'd300) && (x < 11'd1060) && (y >= 10'd200)) begin
                if (((x[5:0] == 6'd11) || (x[5:0] == 6'd43)) && (((y[4:0] - frame_cnt[4:0]) & 5'h18) == 5'h00)) begin
                    dyn_en_w      = 1'b1;
                    dyn_rgb_w     = 12'h9FE;
                    act_dyn_en_w  = 1'b1;
                    act_dyn_rgb_w = 12'h9FE;
                end
            end

            // 2) 左壁风扇强气流线 (从 x=76 向右吹入)
            if (fan_on && (x < 11'd520) && (y >= fan_cy - 10'd28) && (y < fan_cy + 10'd28)) begin
                if ((y[3:0] < 4'd3) && (((x[6:2] - frame_cnt[4:0]) & 5'h18) == 5'h00)) begin
                    dyn_en_w      = 1'b1;
                    dyn_rgb_w     = 12'h8EF;
                    act_dyn_en_w  = 1'b1;
                    act_dyn_rgb_w = 12'h8EF;
                end
            end

            // 3) 高湿暴雨斜雨线
            if (h_high_r) begin
                if ((((x[5:0] + y[5:0] - {frame_cnt[3:0], 2'b00}) & 6'h3F) < 6'd2) && (y[3:0] < 4'd9)) begin
                    dyn_en_w  = 1'b1;
                    dyn_rgb_w = 12'h7EF;
                end
            end

            // 4) 过冷飘雪 + 玻璃左上/右上四角霜花
            if (t_low_r && !h_high_r) begin
                if (((x[5:0] == 6'd19) || (x[5:0] == 6'd51)) && (((y[5:0] - frame_cnt[5:0]) & 6'h1F) < 6'd3)) begin
                    dyn_en_w  = 1'b1;
                    dyn_rgb_w = 12'hFFF;
                end
                if ((y < 10'd164) && ((x < 11'd136) || (x >= 11'd1144))) begin
                    if ((y < 10'd110) || (x < 11'd82) || (x >= 11'd1198)) begin
                        if (x[2] ^ y[2]) begin
                            dyn_en_w  = 1'b1;
                            dyn_rgb_w = 12'hDFF;
                        end
                    end
                end
            end
        end
    end

    // ------------------------------------------------------------------------
    // 3. Stage 1 寄存 -> Stage 2 ROM/字库同步读出 -> Stage 3 合成输出
    // ------------------------------------------------------------------------
    reg [13:0] rom_addr_s1;
    reg [2:0]  sx_sub_s1, sx_sub_s2;
    reg        in_glass_s1, in_glass_s2;
    reg [11:0] bg_rgb_s1, bg_rgb_s2;
    reg        in_water_s1, in_water_s2;
    reg [11:0] water_rgb_s1, water_rgb_s2;
    reg        dyn_en_s1, dyn_en_s2;
    reg [11:0] dyn_rgb_s1, dyn_rgb_s2;
    reg        act_dyn_en_s1, act_dyn_en_s2;
    reg [11:0] act_dyn_rgb_s1, act_dyn_rgb_s2;
    reg        tf_tint_en_s1, tf_tint_en_s2;
    reg [11:0] tf_tint_rgb_s1, tf_tint_rgb_s2;
    reg [1:0]  x_lsb_s1, x_lsb_s2;
    reg [1:0]  y_lsb_s1, y_lsb_s2;
    reg        in_haz_s1, in_haz_s2, in_haz_s3;
    reg [11:0] haz_bg_s1, haz_bg_s2;
    reg        haz_txt_en_s1, haz_txt_en_s2;
    reg        haz_zh_en_s1_r, haz_zh_en_s2;
    reg [7:0]  haz_ch_s1;
    reg [8:0]  haz_zh_id_s1_r;
    reg [3:0]  haz_frow_s1;
    reg [3:0]  haz_zh_row_s1_r;
    reg [2:0]  haz_fcol_s1, haz_fcol_s2;
    reg [3:0]  haz_zh_col_s1, haz_zh_col_s2;

    wire [31:0] rom_word_s2;

    vga_scene_rom u_scene_rom (
        .pix_clk (pix_clk),
        .addr    (rom_addr_s1),
        .data    (rom_word_s2)
    );

    assign haz_font_en_s1  = haz_txt_en_s1;
    assign haz_font_ch_s1  = haz_ch_s1;
    assign haz_font_row_s1 = {1'b0, haz_frow_s1};
    assign haz_zh_en_s1    = haz_zh_en_s1_r;
    assign haz_zh_id_s1    = haz_zh_id_s1_r;
    assign haz_zh_row_s1   = haz_zh_row_s1_r;

    wire [1:0] haz_aa_s2 = haz_zh_en_s2  ? (font_zh_s2[4'd15 - haz_zh_col_s2] ? 2'd3 : 2'd0) :
                           haz_txt_en_s2 ? font_sm_s2[{3'd7 - haz_fcol_s2, 1'b0} +: 2] : 2'd0;
    function [11:0] haz_blend_aa;
        input [11:0] bg;
        input [1:0]  aa;
        reg [5:0] rr, gg, bb;
        begin
            case (aa)
                2'd0: haz_blend_aa = bg;
                2'd1: begin
                    rr = {1'b0, bg[11:8], 1'b0} + {2'd0, bg[11:8]} + 6'd15;
                    gg = {1'b0, bg[7:4],  1'b0} + {2'd0, bg[7:4]}  + 6'd15;
                    bb = {1'b0, bg[3:0],  1'b0} + {2'd0, bg[3:0]}  + 6'd15;
                    haz_blend_aa = {rr[5:2], gg[5:2], bb[5:2]};
                end
                2'd2: begin
                    rr = {2'd0, bg[11:8]} + 6'd45;
                    gg = {2'd0, bg[7:4]}  + 6'd45;
                    bb = {2'd0, bg[3:0]}  + 6'd45;
                    haz_blend_aa = {rr[5:2], gg[5:2], bb[5:2]};
                end
                default: haz_blend_aa = 12'hFFF;
            endcase
        end
    endfunction

    // Stage 2 提取 4-bit 像素语义索引并通过气候动态调色板映射到 RGB444
    wire [3:0] pix_idx_s2 = rom_word_s2[{sx_sub_s2, 2'b00} +: 4];

    reg [11:0] rom_rgb_s2;
    always @(*) begin
        if (!home_box_id) begin
            // BOX-01 语义调色板（实时响应干涸/霜寒/暗夜/过热）
            case (pix_idx_s2)
                4'd1:  rom_rgb_s2 = t_high_r ? 12'h621 : (is_night_r ? 12'h124 : 12'h368);
                4'd2:  rom_rgb_s2 = h_low_r  ? 12'h974 : 12'hB96;
                4'd3:  rom_rgb_s2 = h_low_r  ? 12'h653 : 12'h864;
                4'd4:  rom_rgb_s2 = 12'h456;
                4'd5:  rom_rgb_s2 = 12'h678;
                4'd6:  rom_rgb_s2 = t_low_r  ? 12'hBDE : (h_low_r ? 12'h863 : (is_night_r ? 12'h142 : 12'h263));
                4'd7:  rom_rgb_s2 = t_low_r  ? 12'hEFF : (h_low_r ? 12'hA83 : (is_night_r ? 12'h263 : 12'h394));
                4'd8:  rom_rgb_s2 = 12'hDEF;
                4'd9:  rom_rgb_s2 = 12'hD32;
                4'd10: rom_rgb_s2 = 12'h742;
                4'd11: rom_rgb_s2 = w_lit_r  ? 12'hFE5 : 12'h369;
                4'd12: rom_rgb_s2 = t_high_r ? 12'hF84 : 12'hEFF;
                4'd13: rom_rgb_s2 = 12'h467;
                4'd14: rom_rgb_s2 = 12'hF75;
                4'd15: rom_rgb_s2 = 12'h234;
                default: rom_rgb_s2 = 12'h000;
            endcase
        end else begin
            // BOX-02 语义调色板（暗夜无补光切荧光青蓝态，干涸转枯黄，过冷转冰蓝）
            case (pix_idx_s2)
                4'd1:  rom_rgb_s2 = bio_glow_r ? 12'h034 : (t_low_r ? 12'h357 : (h_low_r ? 12'h531 : 12'h132));
                4'd2:  rom_rgb_s2 = bio_glow_r ? 12'h067 : (t_low_r ? 12'h589 : (h_low_r ? 12'h862 : 12'h173));
                4'd3:  rom_rgb_s2 = bio_glow_r ? 12'h1BC : (t_low_r ? 12'h8BD : (h_low_r ? 12'hB83 : 12'h3B5));
                4'd4:  rom_rgb_s2 = bio_glow_r ? 12'h4FE : (t_low_r ? 12'hCEF : (h_low_r ? 12'hEB4 : 12'h7E6));
                4'd5:  rom_rgb_s2 = bio_glow_r ? 12'hBFF : (t_low_r ? 12'hFFF : (h_low_r ? 12'hFD7 : 12'hCF8));
                4'd6:  rom_rgb_s2 = bio_glow_r ? 12'h134 : 12'h321;
                4'd7:  rom_rgb_s2 = bio_glow_r ? 12'h3AB : 12'h864;
                4'd8:  rom_rgb_s2 = h_low_r    ? 12'h753 : 12'h532;
                4'd9:  rom_rgb_s2 = bio_glow_r ? (frame_cnt[4] ? 12'h9FF : 12'h3DF) : 12'h975;
                4'd10: rom_rgb_s2 = 12'h233;
                4'd11: rom_rgb_s2 = 12'h654;
                4'd12: rom_rgb_s2 = 12'h987;
                4'd13: rom_rgb_s2 = bio_glow_r ? 12'h3FF : 12'hFE8;
                4'd14: rom_rgb_s2 = bio_glow_r ? 12'h4FC : 12'hEDB;
                4'd15: rom_rgb_s2 = 12'h223;
                default: rom_rgb_s2 = 12'h000;
            endcase
        end
    end

    // 半透明水体 50/50 混合（无卡 ROM 模式）与 75/25 柔光混合（TF 高清模式，零乘法器）
    wire [11:0] base_rgb_s2 = (pix_idx_s2 != 4'd0) ? rom_rgb_s2 : bg_rgb_s2;
    wire [4:0]  wr_sum = {1'b0, base_rgb_s2[11:8]} + {1'b0, water_rgb_s2[11:8]};
    wire [4:0]  wg_sum = {1'b0, base_rgb_s2[7:4]}  + {1'b0, water_rgb_s2[7:4]};
    wire [4:0]  wb_sum = {1'b0, base_rgb_s2[3:0]}  + {1'b0, water_rgb_s2[3:0]};
    wire [11:0] water_mix_s2 = {wr_sum[4:1], wg_sum[4:1], wb_sum[4:1]};
    wire [11:0] rom_comp_s2  = dyn_en_s2   ? dyn_rgb_s2   :
                               in_water_s2 ? water_mix_s2 : base_rgb_s2;

    // 1:1 720p DDR2 RGB565 -> 12-bit RGB444 硬件 FRC 空时抖动（消除天空与水面色带）
    wire [4:0] ddr_r5 = ddr_pix_s2[15:11];
    wire [5:0] ddr_g6 = ddr_pix_s2[10:5];
    wire [4:0] ddr_b5 = ddr_pix_s2[4:0];
    wire       frc_d1 = x_lsb_s2[0] ^ y_lsb_s2[0] ^ frame_cnt[0];
    reg  [1:0] bayer2;
    always @(*) begin
        case ({y_lsb_s2[0], x_lsb_s2[0]})
            2'b00:   bayer2 = 2'd0;
            2'b01:   bayer2 = 2'd2;
            2'b10:   bayer2 = 2'd3;
            default: bayer2 = 2'd1;
        endcase
    end
    wire [1:0] frc_d2 = bayer2 ^ frame_cnt[1:0];
    wire [3:0] ddr_r4 = (ddr_r5[4:1] != 4'hF && ddr_r5[0] && frc_d1) ? (ddr_r5[4:1] + 4'd1) : ddr_r5[4:1];
    wire [3:0] ddr_g4 = (ddr_g6[5:2] != 4'hF && (ddr_g6[1:0] > frc_d2)) ? (ddr_g6[5:2] + 4'd1) : ddr_g6[5:2];
    wire [3:0] ddr_b4 = (ddr_b5[4:1] != 4'hF && ddr_b5[0] && frc_d1) ? (ddr_b5[4:1] + 4'd1) : ddr_b5[4:1];
    wire [11:0] ddr_rgb_s2 = {ddr_r4, ddr_g4, ddr_b4};

    // 60 fps 硬件 2D PPU 精灵与扫描线水波纹引擎 + 64x64 炊烟流体元胞机（严格对齐 Stage 0 -> Stage 2）
    wire        smoke_in_s2;
    wire [3:0]  smoke_val_s2;
    wire        smoke_en_w = page_is_home && ddr_art_active && !home_box_id && !t_high_r;
    wire        smoke_windy_w = fan_on || h_high_r || (ddr_slot_r == 4'd4);

    vga_render_smoke u_smoke (
        .pix_clk      (pix_clk),
        .pix_rst      (pix_rst),
        .x            (x),
        .y            (y),
        .frame_start  (frame_start),
        .island_top   (island_top_r),
        .smoke_active (smoke_en_w),
        .is_windy     (smoke_windy_w),
        .smoke_in_s2  (smoke_in_s2),
        .smoke_val_s2 (smoke_val_s2)
    );

    wire [11:0] ppu_comp_s2;

    vga_ppu_sprites u_ppu (
        .pix_clk        (pix_clk),
        .pix_rst        (pix_rst),
        .x              (x),
        .y              (y),
        .frame_start    (frame_start),
        .ddr_art_active (ddr_art_active),
        .ddr_scene_id   (ddr_slot_r),
        .home_box_id    (home_box_id),
        .g_bot_r        (g_bot_r),
        .island_top_r   (island_top_r),
        .seabed_r       (seabed_r),
        .temp_x10       (temp_x10),
        .lux            (lux),
        .t_high_r       (t_high_r),
        .t_low_r        (t_low_r),
        .h_high_r       (h_high_r),
        .h_low_r        (h_low_r),
        .l_high_r       (l_high_r),
        .l_low_r        (l_low_r),
        .is_night_r     (is_night_r),
        .is_dusk_r      (is_dusk_r),
        .bio_glow_r     (bio_glow_r),
        .w_lit_r        (w_lit_r),
        .led_on         (led_on),
        .fan_on         (fan_on),
        .humid_on       (humid_on),
        .humid_lvl      (humid_lvl),
        .smoke_in_s2    (smoke_in_s2),
        .smoke_val_s2   (smoke_val_s2),
        .ddr_rgb_s2     (ddr_rgb_s2),
        .ripple_dx      (ddr_ripple_dx),
        .ppu_comp_s2    (ppu_comp_s2)
    );

    wire [11:0] body_comp_s2 = ddr_art_active ? ppu_comp_s2 : rom_comp_s2;

    reg [11:0] scene_base_s3;
    reg [11:0] haz_rgb_s3;

    always @(posedge pix_clk) begin
        if (pix_rst) begin
            rom_addr_s1    <= 14'd0;
            sx_sub_s1      <= 3'd0;  sx_sub_s2      <= 3'd0;
            in_glass_s1    <= 1'b0;  in_glass_s2    <= 1'b0;
            bg_rgb_s1      <= 12'h0; bg_rgb_s2      <= 12'h0;
            in_water_s1    <= 1'b0;  in_water_s2    <= 1'b0;
            water_rgb_s1   <= 12'h0; water_rgb_s2   <= 12'h0;
            dyn_en_s1      <= 1'b0;  dyn_en_s2      <= 1'b0;
            dyn_rgb_s1     <= 12'h0; dyn_rgb_s2     <= 12'h0;
            act_dyn_en_s1  <= 1'b0;  act_dyn_en_s2  <= 1'b0;
            act_dyn_rgb_s1 <= 12'h0; act_dyn_rgb_s2 <= 12'h0;
            tf_tint_en_s1  <= 1'b0;  tf_tint_en_s2  <= 1'b0;
            tf_tint_rgb_s1 <= 12'h0; tf_tint_rgb_s2 <= 12'h0;
            x_lsb_s1       <= 2'd0;  x_lsb_s2       <= 2'd0;
            y_lsb_s1       <= 2'd0;  y_lsb_s2       <= 2'd0;
            in_haz_s1      <= 1'b0;  in_haz_s2      <= 1'b0; in_haz_s3 <= 1'b0;
            haz_bg_s1      <= 12'h0; haz_bg_s2      <= 12'h0;
            haz_txt_en_s1  <= 1'b0;  haz_txt_en_s2  <= 1'b0;
            haz_zh_en_s1_r <= 1'b0;  haz_zh_en_s2   <= 1'b0;
            haz_ch_s1      <= 8'h20;
            haz_zh_id_s1_r <= 9'd0;
            haz_frow_s1    <= 4'd0;
            haz_zh_row_s1_r<= 4'd0;
            haz_fcol_s1    <= 3'd0;  haz_fcol_s2    <= 3'd0;
            haz_zh_col_s1  <= 4'd0;  haz_zh_col_s2  <= 4'd0;
            scene_base_s3  <= 12'h0;
            haz_rgb_s3     <= 12'h0;
        end else begin
            rom_addr_s1    <= rom_addr_w;
            sx_sub_s1      <= sx_w[2:0];
            in_glass_s1    <= in_glass_w;
            bg_rgb_s1      <= bg_rgb_w;
            in_water_s1    <= in_water_w;
            water_rgb_s1   <= water_rgb_w;
            dyn_en_s1      <= dyn_en_w;
            dyn_rgb_s1     <= dyn_rgb_w;
            act_dyn_en_s1  <= act_dyn_en_w;
            act_dyn_rgb_s1 <= act_dyn_rgb_w;
            tf_tint_en_s1  <= tf_tint_en_w;
            tf_tint_rgb_s1 <= tf_tint_rgb_w;
            x_lsb_s1       <= x[1:0];
            y_lsb_s1       <= y[1:0];
            in_haz_s1      <= in_haz_w;
            haz_bg_s1      <= haz_bg_w;
            haz_txt_en_s1  <= haz_txt_en_w;
            haz_zh_en_s1_r <= haz_zh_en_w;
            haz_ch_s1      <= haz_ch_w;
            haz_zh_id_s1_r <= haz_zh_id_w;
            haz_frow_s1    <= haz_frow_w;
            haz_zh_row_s1_r<= haz_zh_row_w;
            haz_fcol_s1    <= haz_fcol_w;
            haz_zh_col_s1  <= haz_zh_col_w;

            sx_sub_s2      <= sx_sub_s1;
            in_glass_s2    <= in_glass_s1;
            bg_rgb_s2      <= bg_rgb_s1;
            in_water_s2    <= in_water_s1;
            water_rgb_s2   <= water_rgb_s1;
            dyn_en_s2      <= dyn_en_s1;
            dyn_rgb_s2     <= dyn_rgb_s1;
            act_dyn_en_s2  <= act_dyn_en_s1;
            act_dyn_rgb_s2 <= act_dyn_rgb_s1;
            tf_tint_en_s2  <= tf_tint_en_s1;
            tf_tint_rgb_s2 <= tf_tint_rgb_s1;
            x_lsb_s2       <= x_lsb_s1;
            y_lsb_s2       <= y_lsb_s1;
            in_haz_s2      <= in_haz_s1;
            haz_bg_s2      <= haz_bg_s1;
            haz_txt_en_s2  <= haz_txt_en_s1;
            haz_zh_en_s2   <= haz_zh_en_s1_r;
            haz_fcol_s2    <= haz_fcol_s1;
            haz_zh_col_s2  <= haz_zh_col_s1;

            in_haz_s3      <= in_haz_s2;
            haz_rgb_s3     <= haz_blend_aa(haz_bg_s2, haz_aa_s2);
            scene_base_s3  <= in_glass_s2 ? body_comp_s2 : 12'h000;
        end
    end

    // Stage 3 最终合成（与 u_doom_fire 的 fire_en_s3 同拍对齐）
    assign scene_rgb = in_haz_s3  ? haz_rgb_s3  :
                       fire_en_s3 ? fire_rgb_s3 : scene_base_s3;

endmodule

`default_nettype wire

// ============================================================================
//  modules/m_disp_vga/rtl/render/vga_ppu_sprites.v
//  60 fps 硬件 2D PPU 精灵合成与全气候/执行器特效引擎（阶段 6B 全面精修版）
//
//  架构（严格对齐 vga_render_home_scene 3 级像素流水线，0 像素错位，0 乘法器）：
//    - 帧首 (frame_start)：更新 12-bit 帧计数、一阶 IIR 光照平滑、圆日弧线坐标、
//      灯塔 360° 透视旋转长度/闪光标志、4 飘云、16 相风电、3 鱼、3 海鸥、
//      6 团高斯加湿水雾、8 光斑/光尘、5 条 S 型风扇气流相位
//    - 行首 (x == 0)：寄存当前扫描线海面水平折射偏移 ripple_dx (-3..+3 px)
//    - Stage 0：双端口精灵包围盒命中 + 独立灯塔光束 + 3 层视差错相雨雪 + S 型风流 + 喷嘴雾锥
//    - Stage 1：寄存 addr_a/addr_b 与元数据，驱动 vga_sprite_atlas 双端口同步读
//    - Stage 2：单级优先级合成（FX > 烟雾 CA > Port B > 灯塔光束 > Port A > 柔光/倒影）
//               + 单次无乘法器 blend_rgb，严格收紧 74.25 MHz 关键路径
// ============================================================================
`default_nettype none

module vga_ppu_sprites (
    input  wire        pix_clk,
    input  wire        pix_rst,
    input  wire [10:0] x,
    input  wire [9:0]  y,
    input  wire        frame_start,
    input  wire        ddr_art_active,
    input  wire [3:0]  ddr_scene_id,     // 0..15 (16 槽位：BOX-01 0..5,12,14；BOX-02 6..11,13,15)
    input  wire        home_box_id,      // 0 = BOX-01, 1 = BOX-02
    input  wire [9:0]  g_bot_r,          // 622 (标准) 或 672 (紧凑)
    input  wire [9:0]  island_top_r,     // g_bot_r - 154
    input  wire [9:0]  seabed_r,         // g_bot_r - 22
    input  wire signed [15:0] temp_x10,  // 0.1 C 有符号实时温度
    input  wire [15:0] lux,
    input  wire        t_high_r,
    input  wire        t_low_r,
    input  wire        h_high_r,
    input  wire        h_low_r,
    input  wire        l_high_r,
    input  wire        l_low_r,
    input  wire        is_night_r,
    input  wire        is_dusk_r,
    input  wire        bio_glow_r,
    input  wire        w_lit_r,
    input  wire        led_on,
    input  wire        fan_on,
    input  wire        humid_on,
    input  wire [6:0]  humid_lvl,
    // 来自 vga_render_smoke 的 Stage 2 对齐 4-bit 流体烟雾浓度
    input  wire        smoke_in_s2,
    input  wire [3:0]  smoke_val_s2,
    // Stage 2 对齐输入：经硬件 FRC 抖动后的 DDR2 1:1 底图像素
    input  wire [11:0] ddr_rgb_s2,
    // 输出给 ddr2_frame_hub 的扫描线海面水平折射偏移（x==0 寄存，纯 FF 输出）
    output reg  signed [2:0] ripple_dx,
    // Stage 2 对齐输出：60 fps PPU 合成后的 RGB444 像素
    output wire [11:0] ppu_comp_s2
);

    // ========================================================================
    // 1. 辅助查找表（零乘法器）：16 点正弦、64 点太阳弧线、16 点四分之一余弦、Alpha 混合
    // ========================================================================
    function signed [2:0] sin16_s3;
        input [3:0] ph;
        begin
            case (ph)
                4'd0:    sin16_s3 =  3'sd0;
                4'd1:    sin16_s3 =  3'sd1;
                4'd2:    sin16_s3 =  3'sd2;
                4'd3:    sin16_s3 =  3'sd3;
                4'd4:    sin16_s3 =  3'sd3;
                4'd5:    sin16_s3 =  3'sd3;
                4'd6:    sin16_s3 =  3'sd2;
                4'd7:    sin16_s3 =  3'sd1;
                4'd8:    sin16_s3 =  3'sd0;
                4'd9:    sin16_s3 = -3'sd1;
                4'd10:   sin16_s3 = -3'sd2;
                4'd11:   sin16_s3 = -3'sd3;
                4'd12:   sin16_s3 = -3'sd3;
                4'd13:   sin16_s3 = -3'sd3;
                4'd14:   sin16_s3 = -3'sd2;
                default: sin16_s3 = -3'sd1;
            endcase
        end
    endfunction

    // 64 点平滑正弦表 (-12..+12)，供 S 型风扇风带连续 60fps 流动（零分段跳变与台阶撕裂）
    function signed [5:0] sin64_s6;
        input [5:0] idx;
        reg [3:0] q;
        reg [3:0] mag;
        begin
            q = idx[4] ? (4'd15 - idx[3:0]) : idx[3:0];
            case (q)
                4'd0:  mag = 4'd0;
                4'd1:  mag = 4'd1;
                4'd2:  mag = 4'd2;
                4'd3:  mag = 4'd3;
                4'd4:  mag = 4'd5;
                4'd5:  mag = 4'd6;
                4'd6:  mag = 4'd7;
                4'd7:  mag = 4'd8;
                4'd8:  mag = 4'd9;
                4'd9:  mag = 4'd9;
                4'd10: mag = 4'd10;
                4'd11: mag = 4'd11;
                4'd12: mag = 4'd11;
                4'd13: mag = 4'd12;
                4'd14: mag = 4'd12;
                default: mag = 4'd12;
            endcase
            sin64_s6 = idx[5] ? -$signed({2'b00, mag}) : $signed({2'b00, mag});
        end
    endfunction

    // 60 点圆周余弦/正弦表 (-127..+127，每步精确 6°，供 HTML 太阳 12 道 30° 旋转光芒使用)
    function [7:0] cos_q15;
        input [3:0] q;
        begin
            case (q)
                4'd0:  cos_q15 = 8'd127;
                4'd1:  cos_q15 = 8'd126;
                4'd2:  cos_q15 = 8'd124;
                4'd3:  cos_q15 = 8'd121;
                4'd4:  cos_q15 = 8'd116;
                4'd5:  cos_q15 = 8'd110;
                4'd6:  cos_q15 = 8'd103;
                4'd7:  cos_q15 = 8'd94;
                4'd8:  cos_q15 = 8'd85;
                4'd9:  cos_q15 = 8'd75;
                4'd10: cos_q15 = 8'd64;
                4'd11: cos_q15 = 8'd52;
                4'd12: cos_q15 = 8'd39;
                4'd13: cos_q15 = 8'd26;
                4'd14: cos_q15 = 8'd13;
                default: cos_q15 = 8'd0;
            endcase
        end
    endfunction

    function signed [8:0] cos60_s9;
        input [5:0] ang;
        begin
            if (ang < 6'd15)
                cos60_s9 =  $signed({1'b0, cos_q15(ang[3:0])});
            else if (ang < 6'd30)
                cos60_s9 = -$signed({1'b0, cos_q15(6'd30 - ang)});
            else if (ang < 6'd45)
                cos60_s9 = -$signed({1'b0, cos_q15(ang - 6'd30)});
            else
                cos60_s9 =  $signed({1'b0, cos_q15(6'd60 - ang)});
        end
    endfunction

    function signed [8:0] sin60_s9;
        input [5:0] ang;
        reg [5:0] a_sh;
        begin
            a_sh = (ang >= 6'd15) ? (ang - 6'd15) : (ang + 6'd45);
            sin60_s9 = cos60_s9(a_sh);
        end
    endfunction

    // 实时大气调光函数（纯移位加法，低组合深度，支持暗夜压暗/黄昏/湿冷/湿热/强光）
    function [11:0] grade_rgb;
        input [11:0] c;
        input [2:0]  mode;
        input        hot_flag;
        reg [3:0] r, g, b;
        reg [4:0] rt, gt, bt;
        begin
            r = c[11:8]; g = c[7:4]; b = c[3:0];
            case (mode)
                3'd1: begin // BOX-01 暗夜天空强压暗（热+黑保微暗红光，其余压暗为深邃夜蓝）
                    rt = hot_flag ? ({3'd0, r[3:2]} + {4'd0, r[3]}) : {3'd0, r[3:2]};
                    gt = {3'd0, g[3:2]};
                    bt = {3'd0, b[3:2]} + {4'd0, b[3]} + 5'd1;
                    grade_rgb = { (rt > 5'd15) ? 4'hF : rt[3:0],
                                  (gt > 5'd15) ? 4'hF : gt[3:0],
                                  (bt > 5'd15) ? 4'hF : bt[3:0] };
                end
                3'd2: begin // BOX-01 暗夜地面/海床月光压暗（保留干涸/积雪可读性）
                    rt = {2'd0, r[3:1]};
                    gt = {2'd0, g[3:1]};
                    bt = {2'd0, b[3:1]} + 5'd1;
                    grade_rgb = { rt[3:0], gt[3:0], (bt > 5'd15) ? 4'hF : bt[3:0] };
                end
                3'd3: begin // BOX-02 暗夜温室深蓝青压暗
                    rt = {3'd0, r[3:2]};
                    gt = {3'd0, g[3:2]} + {4'd0, g[3]};
                    bt = {2'd0, b[3:1]} + 5'd1;
                    grade_rgb = { rt[3:0], (gt > 5'd15) ? 4'hF : gt[3:0], (bt > 5'd15) ? 4'hF : bt[3:0] };
                end
                3'd4: begin // 黄昏微暗（75% 亮度 + 轻微暖调）
                    rt = {2'd0, r[3:1]} + {3'd0, r[3:2]} + 5'd1;
                    gt = {2'd0, g[3:1]} + {3'd0, g[3:2]};
                    bt = {2'd0, b[3:1]} + {3'd0, b[3:2]};
                    grade_rgb = { (rt > 5'd15) ? 4'hF : rt[3:0], gt[3:0], bt[3:0] };
                end
                3'd5: begin // 湿冷冰蓝冷调
                    rt = {1'b0, r} - {3'd0, r[3:2]};
                    gt = {1'b0, g} + 5'd1;
                    bt = {1'b0, b} + 5'd2;
                    grade_rgb = { rt[3:0], (gt > 5'd15) ? 4'hF : gt[3:0], (bt > 5'd15) ? 4'hF : bt[3:0] };
                end
                3'd6: begin // 湿热暖红热调
                    rt = {1'b0, r} + 5'd3;
                    gt = {1'b0, g};
                    bt = {2'd0, b[3:1]};
                    grade_rgb = { (rt > 5'd15) ? 4'hF : rt[3:0], gt[3:0], bt[3:0] };
                end
                3'd7: begin // 强光天空轻度提亮
                    rt = {1'b0, r} + 5'd1;
                    gt = {1'b0, g} + 5'd1;
                    bt = {1'b0, b} + 5'd1;
                    grade_rgb = { (rt > 5'd15) ? 4'hF : rt[3:0],
                                  (gt > 5'd15) ? 4'hF : gt[3:0],
                                  (bt > 5'd15) ? 4'hF : bt[3:0] };
                end
                default: grade_rgb = c;
            endcase
        end
    endfunction

    // 64 点半正弦太阳高度弧线 round(140 * sin(t * pi / 63)), t in 0..63
    function [7:0] sin_arc64;
        input [5:0] t;
        reg [4:0] idx;
        begin
            idx = t[5] ? (6'd63 - t) : t[4:0];
            case (idx)
                5'd0:  sin_arc64 = 8'd0;
                5'd1:  sin_arc64 = 8'd7;
                5'd2:  sin_arc64 = 8'd14;
                5'd3:  sin_arc64 = 8'd21;
                5'd4:  sin_arc64 = 8'd28;
                5'd5:  sin_arc64 = 8'd35;
                5'd6:  sin_arc64 = 8'd41;
                5'd7:  sin_arc64 = 8'd48;
                5'd8:  sin_arc64 = 8'd54;
                5'd9:  sin_arc64 = 8'd61;
                5'd10: sin_arc64 = 8'd67;
                5'd11: sin_arc64 = 8'd73;
                5'd12: sin_arc64 = 8'd79;
                5'd13: sin_arc64 = 8'd84;
                5'd14: sin_arc64 = 8'd90;
                5'd15: sin_arc64 = 8'd95;
                5'd16: sin_arc64 = 8'd100;
                5'd17: sin_arc64 = 8'd105;
                5'd18: sin_arc64 = 8'd109;
                5'd19: sin_arc64 = 8'd113;
                5'd20: sin_arc64 = 8'd117;
                5'd21: sin_arc64 = 8'd121;
                5'd22: sin_arc64 = 8'd124;
                5'd23: sin_arc64 = 8'd127;
                5'd24: sin_arc64 = 8'd130;
                5'd25: sin_arc64 = 8'd133;
                5'd26: sin_arc64 = 8'd135;
                5'd27: sin_arc64 = 8'd137;
                5'd28: sin_arc64 = 8'd138;
                5'd29: sin_arc64 = 8'd139;
                5'd30: sin_arc64 = 8'd140;
                default: sin_arc64 = 8'd140;
            endcase
        end
    endfunction

    // 四分之一周期余弦幅值 round(127 * cos(q * pi / 32)), q in 0..15
    function [7:0] cos_q16;
        input [3:0] q;
        begin
            case (q)
                4'd0:  cos_q16 = 8'd127;
                4'd1:  cos_q16 = 8'd126;
                4'd2:  cos_q16 = 8'd125;
                4'd3:  cos_q16 = 8'd122;
                4'd4:  cos_q16 = 8'd117;
                4'd5:  cos_q16 = 8'd112;
                4'd6:  cos_q16 = 8'd106;
                4'd7:  cos_q16 = 8'd98;
                4'd8:  cos_q16 = 8'd90;
                4'd9:  cos_q16 = 8'd81;
                4'd10: cos_q16 = 8'd71;
                4'd11: cos_q16 = 8'd60;
                4'd12: cos_q16 = 8'd49;
                4'd13: cos_q16 = 8'd37;
                4'd14: cos_q16 = 8'd25;
                default: cos_q16 = 8'd12;
            endcase
        end
    endfunction

    // alpha: 0=25% fg, 1=50% fg, 2=75% fg, 3=100% fg（纯 2 输入移位加法，压低 Stage 2 组合深度）
    function [11:0] blend_rgb;
        input [11:0] bg;
        input [11:0] fg;
        input [1:0]  alpha;
        reg [4:0] mr, mg, mb;
        reg [4:0] qr, qg, qb;
        begin
            mr = {1'b0, bg[11:8]} + {1'b0, fg[11:8]};
            mg = {1'b0, bg[7:4]}  + {1'b0, fg[7:4]};
            mb = {1'b0, bg[3:0]}  + {1'b0, fg[3:0]};
            case (alpha)
                2'd0: begin // 25% fg ~= (bg + mid) >> 1
                    qr = {1'b0, bg[11:8]} + {1'b0, mr[4:1]};
                    qg = {1'b0, bg[7:4]}  + {1'b0, mg[4:1]};
                    qb = {1'b0, bg[3:0]}  + {1'b0, mb[4:1]};
                    blend_rgb = {qr[4:1], qg[4:1], qb[4:1]};
                end
                2'd1: begin // 50% fg
                    blend_rgb = {mr[4:1], mg[4:1], mb[4:1]};
                end
                2'd2: begin // 75% fg ~= (fg + mid) >> 1
                    qr = {1'b0, fg[11:8]} + {1'b0, mr[4:1]};
                    qg = {1'b0, fg[7:4]}  + {1'b0, mg[4:1]};
                    qb = {1'b0, fg[3:0]}  + {1'b0, mb[4:1]};
                    blend_rgb = {qr[4:1], qg[4:1], qb[4:1]};
                end
                default: blend_rgb = fg;
            endcase
        end
    endfunction

    // 轻量 8-bit 坐标哈希（彻底打散雨雪周期网格）
    function [7:0] hash8;
        input [5:0] a;
        input [5:0] b;
        reg [7:0] t;
        begin
            t = ({a, 2'b01} ^ {2'b10, b}) + {b[3:0], a[3:0]};
            hash8 = t ^ {t[4:0], t[7:5]} ^ 8'hA5;
        end
    endfunction

    // 过热高频 2D 伪随机热颤抖表 (±2..±4 px，每 2 帧跳变 = 30 Hz 剧烈抖动)
    function signed [3:0] heat_jit_x;
        input [2:0] idx;
        begin
            case (idx)
                3'd0:    heat_jit_x =  4'sd4;
                3'd1:    heat_jit_x = -4'sd3;
                3'd2:    heat_jit_x =  4'sd3;
                3'd3:    heat_jit_x = -4'sd4;
                3'd4:    heat_jit_x =  4'sd2;
                3'd5:    heat_jit_x = -4'sd3;
                3'd6:    heat_jit_x = -4'sd2;
                default: heat_jit_x =  4'sd4;
            endcase
        end
    endfunction

    function signed [3:0] heat_jit_y;
        input [2:0] idx;
        begin
            case (idx)
                3'd0:    heat_jit_y = -4'sd3;
                3'd1:    heat_jit_y =  4'sd4;
                3'd2:    heat_jit_y =  4'sd3;
                3'd3:    heat_jit_y = -4'sd2;
                3'd4:    heat_jit_y = -4'sd4;
                3'd5:    heat_jit_y =  4'sd2;
                3'd6:    heat_jit_y =  4'sd4;
                default: heat_jit_y = -4'sd3;
            endcase
        end
    endfunction

    // ========================================================================
    // 2. 60 fps 帧首状态寄存器（每帧推进，零像素级乘除法）
    // ========================================================================
    reg [11:0] anim_frame;

    // 光照平滑与 HTML 太阳弧线 / 温度驱动旋转 / 12 道光芒坐标 / 血月中心 / BOX-02 阳光束
    reg        lux_seeded;
    reg [11:0] lux_smooth;
    reg [10:0] sun_x_r;
    reg [9:0]  sun_y_r;
    reg [5:0]  sun_r_r;
    reg [10:0] moon_x_r;
    reg [9:0]  moon_y_r;
    reg [11:0] sun_rot_acc;     // 0..3839 (= 60*64), 高 6 位为 0..59 (精确 6°/步)
    reg [10:0] ray_x [0:11];
    reg [9:0]  ray_y [0:11];
    reg [10:0] b2_beam_cx_r;
    reg        b2_beam_hi_r;

    // 灯塔 360° 透视旋转状态
    reg        lt_dir_r;       // 1=向右扫, 0=向左扫
    reg [8:0]  lt_len_r;       // 0..254 px 透视投影长度
    reg        lt_flash_r;     // 扫过正面时触发灯室闪光耀斑

    // 4 朵视差飘云（+128 偏移无符号坐标 0..1339）
    reg [10:0] cl0_x, cl1_x, cl2_x, cl3_x;

    // 16 相抗锯齿风电叶片
    reg [3:0]  wt_phase;
    reg [2:0]  wt_div;

    // 3 条水下热带鱼
    reg [10:0] fish0_x, fish1_x, fish2_x;
    reg        fish0_dir, fish1_dir, fish2_dir;

    // 3 只扇翅海鸥（+32 偏移无符号坐标）
    reg [10:0] bird0_x, bird1_x, bird2_x;
    reg [9:0]  bird0_y, bird1_y, bird2_y;

    // 6 团喷嘴高斯加湿水雾（32x32 精灵）
    reg [6:0]  m0_age, m1_age, m2_age, m3_age, m4_age, m5_age;
    reg [10:0] m0_x, m1_x, m2_x, m3_x, m4_x, m5_x;
    reg [9:0]  m0_y, m1_y, m2_y, m3_y, m4_y, m5_y;

    // 5 条风扇 S 型弯曲气流丝带头部位置（0..575）
    reg [9:0]  wf0_head, wf1_head, wf2_head, wf3_head, wf4_head;

    // 静态母版精准海平面与小船 Y
    reg [9:0]  ddr_sea_y_r;
    reg        ddr_boat_grounded_r;
    reg [9:0]  ddr_boat_top_r;

    // 8 个萤火虫 / BOX-02 荧光孢子 / BOX-02 阳光浮尘
    reg [10:0] sp_x0, sp_x1, sp_x2, sp_x3, sp_x4, sp_x5, sp_x6, sp_x7;
    reg [9:0]  sp_y0, sp_y1, sp_y2, sp_y3, sp_y4, sp_y5, sp_y6, sp_y7;

    wire is_b1_dry = h_low_r || (ddr_scene_id == 4'd5) || (ddr_scene_id == 4'd12) || (ddr_scene_id == 4'd14);
    wire is_b1_cld = t_low_r || (ddr_scene_id == 4'd3) || (ddr_scene_id == 4'd12);
    wire is_b1_ngt = is_night_r || (ddr_scene_id == 4'd1);
    wire is_b1_wet = h_high_r || (ddr_scene_id == 4'd4);
    wire is_b2_ngt = bio_glow_r || (ddr_scene_id == 4'd7);
    wire is_windy  = fan_on || is_b1_wet;

    // 温度与可调阈值 t_high_r 驱动太阳/血月旋转角速度（常温慢转 -> 过热立即跃升至 96..160 狂转）
    wire signed [15:0] temp_over_s = (temp_x10 > 16'sd300) ? (temp_x10 - 16'sd300) : 16'sd0;
    wire [6:0]         over_boost  = (temp_over_s >= 16'sd128) ? 7'd64 : {1'b0, temp_over_s[6:1]};
    wire [11:0] sun_rot_step =
        t_high_r              ? (12'd96 + {5'd0, over_boost}) :
        (temp_x10 < 16'sd150) ? 12'd6  :
        (temp_x10 < 16'sd220) ? 12'd10 : 12'd16;
    wire [12:0] sun_rot_sum  = {1'b0, sun_rot_acc} + {1'b0, sun_rot_step};
    wire [11:0] sun_rot_next = (sun_rot_sum >= 13'd3840) ? (sun_rot_sum - 13'd3840) : sun_rot_sum[11:0];

    // 高频热颤抖 + 4 Hz 剧烈脉动（过热时太阳半径扩至 +16 ±4 px，同步用于血月芒刺脉动）
    wire signed [3:0] jit_x_w        = heat_jit_x(anim_frame[3:1]);
    wire signed [3:0] jit_y_w        = heat_jit_y(anim_frame[3:1]);
    wire signed [2:0] sun_pulse_s3   = sin16_s3(anim_frame[3:0]);
    wire signed [3:0] sun_pulse_heat = {sun_pulse_s3[2], sun_pulse_s3} + {{2{sun_pulse_s3[2]}}, sun_pulse_s3[2:1]}; // -4..+4
    wire [5:0] sun_r_base = is_dusk_r ? 6'd23 : 6'd28;
    wire [5:0] sun_r_heat = t_high_r ? (6'd16 + {{2{sun_pulse_heat[3]}}, sun_pulse_heat}) : 6'd0;
    wire [5:0] sun_r_glr  = l_high_r ? 6'd10 : 6'd0;
    wire [5:0] sun_r_next = sun_r_base + sun_r_heat + sun_r_glr;

    // 场消隐第 0 行 (y == 0, x = 0..11) 逐拍预计算 12 道旋转光芒坐标（太阳与血月零乘法器互斥复用）
    wire        moon_rays_en = !home_box_id && is_b1_ngt && t_high_r;
    wire [10:0] ray_cx_w     = moon_rays_en ? moon_x_r : sun_x_r;
    wire [9:0]  ray_cy_w     = moon_rays_en ? moon_y_r : sun_y_r;
    wire [3:0]        ray_k_w     = x[3:0];
    wire [6:0]        ray_ang_raw = {1'b0, sun_rot_acc[11:6]} + {1'b0, ray_k_w, 2'b00} + {3'd0, ray_k_w};
    wire [5:0]        ray_ang_w   = (ray_ang_raw >= 7'd60) ? (ray_ang_raw - 7'd60) : ray_ang_raw[5:0];
    wire [6:0]        ray_rad_w   = moon_rays_en
                                    ? (7'd34 + {{3{sun_pulse_heat[3]}}, sun_pulse_heat})
                                    : ({1'b0, sun_r_r} + (t_high_r ? 7'd20 : 7'd18));
    wire signed [16:0] ray_mul_x  = $signed({1'b0, ray_rad_w}) * cos60_s9(ray_ang_w);
    wire signed [16:0] ray_mul_y  = $signed({1'b0, ray_rad_w}) * sin60_s9(ray_ang_w);
    wire signed [10:0] ray_off_x  = $signed({ray_mul_x[16], ray_mul_x[16:7]});
    wire signed [9:0]  ray_off_y  = $signed(ray_mul_y[16:7]);
    wire signed [11:0] ray_sum_x  = $signed({1'b0, ray_cx_w}) + $signed({ray_off_x[10], ray_off_x});
    wire signed [10:0] ray_sum_y  = $signed({1'b0, ray_cy_w}) + $signed({ray_off_y[9],  ray_off_y});
    wire [10:0]        ray_calc_x = ray_sum_x[10:0];
    wire [9:0]         ray_calc_y = ray_sum_y[9:0];

    // 光照 IIR 平滑与太阳弧线计算（帧首组合，仅 60Hz 更新）
    wire [11:0] lux_clamped = (lux > 16'd1000) ? 12'd1000 : lux[11:0];
    wire signed [12:0] lux_diff = $signed({1'b0, lux_clamped}) - $signed({1'b0, lux_smooth});
    wire [11:0] lux_next = (!lux_seeded) ? lux_clamped :
                           (lux_diff > 13'sd7 || lux_diff < -13'sd7) ? (lux_smooth + {{2{lux_diff[12]}}, lux_diff[12:3]}) :
                           (lux_diff > 13'sd0) ? (lux_smooth + 12'd1) :
                           (lux_diff < 13'sd0) ? (lux_smooth - 12'd1) : lux_smooth;

    // sun_t = clamp(lux_smooth * 85 >> 10, 0, 63)  (直接使用已寄存 lux_smooth，切半关键路径)
    wire [18:0] lux_mul85 = {1'b0, lux_smooth, 6'd0} + {3'd0, lux_smooth, 4'd0} +
                            {5'd0, lux_smooth, 2'd0} + {7'd0, lux_smooth};
    wire [5:0]  sun_t_w   = (lux_smooth >= 12'd768) ? 6'd63 :
                            (lux_mul85[18:10] > 9'd63) ? 6'd63 : lux_mul85[15:10];
    wire [10:0] sun_x_next = 11'd226 + {2'd0, sun_t_w, 3'd0} + {3'd0, sun_t_w, 2'd0} + {5'd0, sun_t_w};
    wire [9:0]  sun_y_next = 10'd304 - {2'd0, sin_arc64(sun_t_w)};

    // 灯塔 360° 相位解算
    wire [5:0]  lt_ph_w    = anim_frame[8:3];
    wire [3:0]  lt_q_idx   = lt_ph_w[4] ? (4'd15 - lt_ph_w[3:0]) : lt_ph_w[3:0];
    wire [7:0]  lt_cos_abs = cos_q16(lt_q_idx);
    wire        lt_dir_w   = (lt_ph_w < 6'd16) || (lt_ph_w >= 6'd48);
    wire [8:0]  lt_len_w   = {lt_cos_abs, 1'b0}; // 0..254 px
    wire        lt_flash_w = (!lt_ph_w[5]) && (lt_cos_abs < 8'd46);

    reg [9:0] sea_off_w;
    always @(*) begin
        case (ddr_scene_id)
            4'd2:             sea_off_w = 10'd83;
            4'd4:             sea_off_w = 10'd141;
            4'd5, 4'd12, 4'd14: sea_off_w = 10'd40;
            default:          sea_off_w = 10'd99;
        endcase
    end

    wire [9:0] sea_y_next = g_bot_r - sea_off_w;
    wire signed [2:0] boat_bob_w = is_b1_cld ? 3'sd0 : sin16_s3(anim_frame[6:3]);
    wire [9:0] boat_top_next = is_b1_dry
                               ? (seabed_r - 10'd40)
                               : (sea_y_next - 10'd30 + {{7{boat_bob_w[2]}}, boat_bob_w});
    wire [2:0] wt_div_max = is_windy ? 3'd0 : (is_b1_cld ? 3'd5 : 3'd2);

    // 6 团喷嘴水雾位移辅助（从 x=1170 向左飘散并缓缓抬升摆动）
    wire [10:0] m0_dx = is_windy ? ({3'd0, m0_age, 1'b0} + {4'd0, m0_age}) : ({3'd0, m0_age, 1'b0} + {5'd0, m0_age[6:1]});
    wire [10:0] m1_dx = is_windy ? ({3'd0, m1_age, 1'b0} + {4'd0, m1_age}) : ({3'd0, m1_age, 1'b0} + {5'd0, m1_age[6:1]});
    wire [10:0] m2_dx = is_windy ? ({3'd0, m2_age, 1'b0} + {4'd0, m2_age}) : ({3'd0, m2_age, 1'b0} + {5'd0, m2_age[6:1]});
    wire [10:0] m3_dx = is_windy ? ({3'd0, m3_age, 1'b0} + {4'd0, m3_age}) : ({3'd0, m3_age, 1'b0} + {5'd0, m3_age[6:1]});
    wire [10:0] m4_dx = is_windy ? ({3'd0, m4_age, 1'b0} + {4'd0, m4_age}) : ({3'd0, m4_age, 1'b0} + {5'd0, m4_age[6:1]});
    wire [10:0] m5_dx = is_windy ? ({3'd0, m5_age, 1'b0} + {4'd0, m5_age}) : ({3'd0, m5_age, 1'b0} + {5'd0, m5_age[6:1]});

    wire signed [2:0] m0_sw = sin16_s3(m0_age[5:2]);
    wire signed [2:0] m1_sw = sin16_s3(m1_age[5:2] + 4'd3);
    wire signed [2:0] m2_sw = sin16_s3(m2_age[5:2] + 4'd6);
    wire signed [2:0] m3_sw = sin16_s3(m3_age[5:2] + 4'd9);
    wire signed [2:0] m4_sw = sin16_s3(m4_age[5:2] + 4'd12);
    wire signed [2:0] m5_sw = sin16_s3(m5_age[5:2] + 4'd15);

    wire signed [2:0] b0_dy = sin16_s3(anim_frame[5:2]);
    wire signed [2:0] b1_dy = sin16_s3(anim_frame[5:2] + 4'd5);
    wire signed [2:0] b2_dy = sin16_s3(anim_frame[5:2] + 4'd10);

    wire signed [2:0] s0_dx = sin16_s3(anim_frame[6:3]);
    wire signed [2:0] s1_dx = sin16_s3(anim_frame[6:3] + 4'd3);
    wire signed [2:0] s2_dx = sin16_s3(anim_frame[6:3] + 4'd6);
    wire signed [2:0] s3_dx = sin16_s3(anim_frame[6:3] + 4'd9);
    wire signed [2:0] s4_dx = sin16_s3(anim_frame[6:3] + 4'd12);
    wire signed [2:0] s5_dx = sin16_s3(anim_frame[6:3] + 4'd2);
    wire signed [2:0] s6_dx = sin16_s3(anim_frame[6:3] + 4'd7);
    wire signed [2:0] s7_dx = sin16_s3(anim_frame[6:3] + 4'd11);

    wire signed [2:0] s0_dy = sin16_s3(anim_frame[6:3] + 4'd4);
    wire signed [2:0] s1_dy = sin16_s3(anim_frame[6:3] + 4'd8);
    wire signed [2:0] s2_dy = sin16_s3(anim_frame[6:3] + 4'd12);
    wire signed [2:0] s3_dy = sin16_s3(anim_frame[6:3] + 4'd1);
    wire signed [2:0] s4_dy = sin16_s3(anim_frame[6:3] + 4'd5);
    wire signed [2:0] s5_dy = sin16_s3(anim_frame[6:3] + 4'd10);
    wire signed [2:0] s6_dy = sin16_s3(anim_frame[6:3] + 4'd14);
    wire signed [2:0] s7_dy = sin16_s3(anim_frame[6:3] + 4'd3);

    always @(posedge pix_clk) begin
        if (pix_rst) begin
            anim_frame          <= 12'd0;
            lux_seeded          <= 1'b0;
            lux_smooth          <= 12'd420;
            sun_x_r             <= 11'd680;
            sun_y_r             <= 10'd168;
            sun_r_r             <= 6'd28;
            moon_x_r            <= 11'd996;
            moon_y_r            <= 10'd178;
            sun_rot_acc         <= 12'd0;
            ray_x[0]  <= 11'd726; ray_y[0]  <= 10'd168;
            ray_x[1]  <= 11'd720; ray_y[1]  <= 10'd191;
            ray_x[2]  <= 11'd703; ray_y[2]  <= 10'd208;
            ray_x[3]  <= 11'd680; ray_y[3]  <= 10'd214;
            ray_x[4]  <= 11'd657; ray_y[4]  <= 10'd208;
            ray_x[5]  <= 11'd640; ray_y[5]  <= 10'd191;
            ray_x[6]  <= 11'd634; ray_y[6]  <= 10'd168;
            ray_x[7]  <= 11'd640; ray_y[7]  <= 10'd145;
            ray_x[8]  <= 11'd657; ray_y[8]  <= 10'd128;
            ray_x[9]  <= 11'd680; ray_y[9]  <= 10'd122;
            ray_x[10] <= 11'd703; ray_y[10] <= 10'd128;
            ray_x[11] <= 11'd720; ray_y[11] <= 10'd145;
            b2_beam_cx_r        <= 11'd640;
            b2_beam_hi_r        <= 1'b0;
            lt_dir_r            <= 1'b1;
            lt_len_r            <= 9'd240;
            lt_flash_r          <= 1'b0;
            cl0_x               <= 11'd240;
            cl1_x               <= 11'd480;
            cl2_x               <= 11'd840;
            cl3_x               <= 11'd1080;
            wt_phase            <= 4'd0;
            wt_div              <= 3'd0;
            fish0_x             <= 11'd132;
            fish1_x             <= 11'd960;
            fish2_x             <= 11'd1060;
            fish0_dir           <= 1'b1;
            fish1_dir           <= 1'b0;
            fish2_dir           <= 1'b1;
            bird0_x             <= 11'd220;
            bird1_x             <= 11'd580;
            bird2_x             <= 11'd920;
            bird0_y             <= 10'd194;
            bird1_y             <= 10'd220;
            bird2_y             <= 10'd246;
            m0_age              <= 7'd4;
            m1_age              <= 7'd24;
            m2_age              <= 7'd46;
            m3_age              <= 7'd68;
            m4_age              <= 7'd90;
            m5_age              <= 7'd110;
            m0_x <= 11'd1150; m0_y <= 10'd340;
            m1_x <= 11'd1100; m1_y <= 10'd364;
            m2_x <= 11'd1040; m2_y <= 10'd318;
            m3_x <= 11'd980;  m3_y <= 10'd344;
            m4_x <= 11'd920;  m4_y <= 10'd292;
            m5_x <= 11'd860;  m5_y <= 10'd314;
            wf0_head            <= 10'd140;
            wf1_head            <= 10'd260;
            wf2_head            <= 10'd390;
            wf3_head            <= 10'd190;
            wf4_head            <= 10'd480;
            ddr_sea_y_r         <= 10'd523;
            ddr_boat_grounded_r <= 1'b0;
            ddr_boat_top_r      <= 10'd493;
            sp_x0 <= 11'd260; sp_y0 <= 10'd188;
            sp_x1 <= 11'd420; sp_y1 <= 10'd224;
            sp_x2 <= 11'd580; sp_y2 <= 10'd176;
            sp_x3 <= 11'd740; sp_y3 <= 10'd248;
            sp_x4 <= 11'd900; sp_y4 <= 10'd200;
            sp_x5 <= 11'd340; sp_y5 <= 10'd316;
            sp_x6 <= 11'd660; sp_y6 <= 10'd344;
            sp_x7 <= 11'd980; sp_y7 <= 10'd304;
        end else if (frame_start) begin
            anim_frame          <= anim_frame + 12'd1;
            lux_seeded          <= 1'b1;
            lux_smooth          <= lux_next;
            sun_x_r             <= sun_x_next + (t_high_r ? {{7{jit_x_w[3]}}, jit_x_w} : 11'd0);
            sun_y_r             <= sun_y_next + (t_high_r ? {{6{jit_y_w[3]}}, jit_y_w} : 10'd0);
            sun_r_r             <= sun_r_next;
            moon_x_r            <= 11'd996 + (t_high_r ? {{7{jit_x_w[3]}}, jit_x_w} : 11'd0);
            moon_y_r            <= 10'd178 + (t_high_r ? {{6{jit_y_w[3]}}, jit_y_w} : 10'd0);
            sun_rot_acc         <= sun_rot_next;
            b2_beam_cx_r        <= 11'd450 + {3'd0, sun_t_w, 2'b00} + {4'd0, sun_t_w, 1'b0};
            b2_beam_hi_r        <= (lux_smooth >= 12'd450);

            lt_dir_r            <= lt_dir_w;
            lt_len_r            <= lt_len_w;
            lt_flash_r          <= lt_flash_w;

            ddr_sea_y_r         <= sea_y_next;
            ddr_boat_grounded_r <= is_b1_dry;
            ddr_boat_top_r      <= boat_top_next;

            // 1) 4 朵视差飘云
            if (is_windy || !anim_frame[0]) begin
                cl0_x <= (cl0_x >= 11'd1332) ? 11'd76 : (cl0_x + 11'd1);
                cl2_x <= (cl2_x >= 11'd1332) ? 11'd76 : (cl2_x + 11'd1);
            end
            if ((is_windy && !anim_frame[0]) || (anim_frame[1:0] == 2'd0)) begin
                cl1_x <= (cl1_x >= 11'd1332) ? 11'd76 : (cl1_x + 11'd1);
                cl3_x <= (cl3_x >= 11'd1332) ? 11'd76 : (cl3_x + 11'd1);
            end

            // 2) 16 相风电叶轮变速旋转
            if (wt_div >= wt_div_max) begin
                wt_div   <= 3'd0;
                wt_phase <= wt_phase + 4'd1;
            end else begin
                wt_div <= wt_div + 3'd1;
            end

            // 3) 3 条水下热带鱼左右巡游
            if (!is_b1_cld || (anim_frame[1:0] == 2'd0)) begin
                if (fish0_dir) begin
                    if (fish0_x >= 11'd244) fish0_dir <= 1'b0;
                    else                    fish0_x   <= fish0_x + 11'd1;
                end else begin
                    if (fish0_x <= 11'd96)  fish0_dir <= 1'b1;
                    else                    fish0_x   <= fish0_x - 11'd1;
                end
            end
            if ((!is_b1_cld && !anim_frame[0]) || (is_b1_cld && (anim_frame[2:0] == 3'd0))) begin
                if (fish1_dir) begin
                    if (fish1_x >= 11'd1140) fish1_dir <= 1'b0;
                    else                     fish1_x   <= fish1_x + 11'd1;
                end else begin
                    if (fish1_x <= 11'd916)  fish1_dir <= 1'b1;
                    else                     fish1_x   <= fish1_x - 11'd1;
                end

                if (fish2_dir) begin
                    if (fish2_x >= 11'd1130) fish2_dir <= 1'b0;
                    else                     fish2_x   <= fish2_x + 11'd1;
                end else begin
                    if (fish2_x <= 11'd936)  fish2_dir <= 1'b1;
                    else                     fish2_x   <= fish2_x - 11'd1;
                end
            end

            // 4) 3 只晴天海鸥水平滑翔
            bird0_x <= (bird0_x >= 11'd1240) ? 11'd76 : (bird0_x + 11'd1);
            if (!anim_frame[0])
                bird1_x <= (bird1_x >= 11'd1240) ? 11'd76 : (bird1_x + 11'd1);
            bird2_x <= (bird2_x >= 11'd1240) ? 11'd76 : (bird2_x + (anim_frame[0] ? 11'd2 : 11'd1));
            bird0_y <= 10'd194 + {{6{b0_dy[2]}}, b0_dy, 1'b0};
            bird1_y <= 10'd222 + {{6{b1_dy[2]}}, b1_dy, 1'b0};
            bird2_y <= 10'd250 + {{6{b2_dy[2]}}, b2_dy, 1'b0};

            // 5) 6 团喷嘴高斯加湿水雾（从双铜喷嘴向左上方弥散翻滚）
            if (humid_on) begin
                m0_age <= m0_age + 7'd1;
                m1_age <= m1_age + 7'd1;
                m2_age <= m2_age + 7'd1;
                m3_age <= m3_age + 7'd1;
                m4_age <= m4_age + 7'd1;
                m5_age <= m5_age + 7'd1;
            end
            m0_x <= (11'd1136 > m0_dx) ? (11'd1136 - m0_dx) : 11'd740;
            m1_x <= (11'd1136 > m1_dx) ? (11'd1136 - m1_dx) : 11'd740;
            m2_x <= (11'd1136 > m2_dx) ? (11'd1136 - m2_dx) : 11'd740;
            m3_x <= (11'd1136 > m3_dx) ? (11'd1136 - m3_dx) : 11'd740;
            m4_x <= (11'd1136 > m4_dx) ? (11'd1136 - m4_dx) : 11'd740;
            m5_x <= (11'd1136 > m5_dx) ? (11'd1136 - m5_dx) : 11'd740;

            m0_y <= 10'd325 - {4'd0, m0_age[6:1]} + {{5{m0_sw[2]}}, m0_sw, 2'b00};
            m1_y <= 10'd361 - {4'd0, m1_age[6:1]} + {{5{m1_sw[2]}}, m1_sw, 2'b00};
            m2_y <= 10'd325 - {4'd0, m2_age[6:1]} + {{5{m2_sw[2]}}, m2_sw, 2'b00};
            m3_y <= 10'd361 - {4'd0, m3_age[6:1]} + {{5{m3_sw[2]}}, m3_sw, 2'b00};
            m4_y <= 10'd325 - {4'd0, m4_age[6:1]} + {{5{m4_sw[2]}}, m4_sw, 2'b00};
            m5_y <= 10'd361 - {4'd0, m5_age[6:1]} + {{5{m5_sw[2]}}, m5_sw, 2'b00};

            // 6) 5 条风扇 S 型弯曲气流丝带推进
            if (fan_on) begin
                wf0_head <= (wf0_head >= 10'd600) ? 10'd0 : (wf0_head + 10'd6);
                wf1_head <= (wf1_head >= 10'd600) ? 10'd0 : (wf1_head + 10'd5);
                wf2_head <= (wf2_head >= 10'd600) ? 10'd0 : (wf2_head + 10'd7);
                wf3_head <= (wf3_head >= 10'd600) ? 10'd0 : (wf3_head + 10'd5);
                wf4_head <= (wf4_head >= 10'd600) ? 10'd0 : (wf4_head + 10'd6);
            end

            // 7) 8 个萤火虫 / BOX-02 荧光孢子 / BOX-02 阳光浮尘
            if (!home_box_id) begin
                sp_x0 <= 11'd360 + {{5{s0_dx[2]}}, s0_dx, 3'd0}; sp_y0 <= island_top_r - 10'd44 + {{6{s0_dy[2]}}, s0_dy, 1'b0};
                sp_x1 <= 11'd456 + {{5{s1_dx[2]}}, s1_dx, 3'd0}; sp_y1 <= island_top_r - 10'd24 + {{6{s1_dy[2]}}, s1_dy, 1'b0};
                sp_x2 <= 11'd560 + {{5{s2_dx[2]}}, s2_dx, 3'd0}; sp_y2 <= island_top_r - 10'd46 + {{6{s2_dy[2]}}, s2_dy, 1'b0};
                sp_x3 <= 11'd664 + {{5{s3_dx[2]}}, s3_dx, 3'd0}; sp_y3 <= island_top_r - 10'd22 + {{6{s3_dy[2]}}, s3_dy, 1'b0};
                sp_x4 <= 11'd760 + {{5{s4_dx[2]}}, s4_dx, 3'd0}; sp_y4 <= island_top_r - 10'd42 + {{6{s4_dy[2]}}, s4_dy, 1'b0};
                sp_x5 <= 11'd848 + {{5{s5_dx[2]}}, s5_dx, 3'd0}; sp_y5 <= island_top_r - 10'd26 + {{6{s5_dy[2]}}, s5_dy, 1'b0};
                sp_x6 <= 11'd1260; sp_y6 <= 10'd700;
                sp_x7 <= 11'd1260; sp_y7 <= 10'd700;
            end else begin
                sp_x0 <= 11'd248 + {{5{s0_dx[2]}}, s0_dx, 3'd0}; sp_y0 <= 10'd184 + {{5{s0_dy[2]}}, s0_dy, 2'd0};
                sp_x1 <= 11'd412 + {{5{s1_dx[2]}}, s1_dx, 3'd0}; sp_y1 <= 10'd216 + {{5{s1_dy[2]}}, s1_dy, 2'd0};
                sp_x2 <= 11'd592 + {{5{s2_dx[2]}}, s2_dx, 3'd0}; sp_y2 <= 10'd168 + {{5{s2_dy[2]}}, s2_dy, 2'd0};
                sp_x3 <= 11'd768 + {{5{s3_dx[2]}}, s3_dx, 3'd0}; sp_y3 <= 10'd228 + {{5{s3_dy[2]}}, s3_dy, 2'd0};
                sp_x4 <= 11'd948 + {{5{s4_dx[2]}}, s4_dx, 3'd0}; sp_y4 <= 10'd192 + {{5{s4_dy[2]}}, s4_dy, 2'd0};
                sp_x5 <= 11'd312 + {{5{s5_dx[2]}}, s5_dx, 3'd0}; sp_y5 <= 10'd336 + {{5{s5_dy[2]}}, s5_dy, 2'd0};
                sp_x6 <= 11'd632 + {{5{s6_dx[2]}}, s6_dx, 3'd0}; sp_y6 <= 10'd364 + {{5{s6_dy[2]}}, s6_dy, 2'd0};
                sp_x7 <= 11'd924 + {{5{s7_dx[2]}}, s7_dx, 3'd0}; sp_y7 <= 10'd320 + {{5{s7_dy[2]}}, s7_dy, 2'd0};
            end
        end else if ((y == 10'd0) && (x < 11'd12)) begin
            // 场消隐第 0 行前 12 拍顺序锁存 12 道旋转太阳光芒中心坐标
            ray_x[ray_k_w] <= ray_calc_x;
            ray_y[ray_k_w] <= ray_calc_y;
        end
    end

    // ========================================================================
    // 3. 60 fps 扫描线水波纹折射偏移（x == 0 寄存，零组合路径进 ddr2_frame_hub）
    // ========================================================================
    wire [3:0] rip_ph_w = y[5:2] + ((is_windy || t_high_r) ? anim_frame[4:1] : anim_frame[5:2]);
    wire signed [2:0] rip_raw_w = sin16_s3(rip_ph_w);
    wire ripple_en_line = ddr_art_active && !home_box_id && !is_b1_cld && !is_b1_dry &&
                          (y >= ddr_sea_y_r) && (y < g_bot_r);

    always @(posedge pix_clk) begin
        if (pix_rst) begin
            ripple_dx <= 3'sd0;
        end else if (x == 11'd0) begin
            if (ripple_en_line) begin
                if (y < ddr_sea_y_r + 10'd16)
                    ripple_dx <= rip_raw_w >>> 1;
                else
                    ripple_dx <= rip_raw_w;
            end else begin
                ripple_dx <= 3'sd0;
            end
        end
    end

    // ========================================================================
    // 4. Stage 0 组合逻辑：Port A / Port B 精灵命中 + 独立灯塔光 + 3 层视差雨雪 + 风流/水雾
    // ========================================================================
    localparam [2:0] PA_NONE    = 3'd0;
    localparam [2:0] PA_CLOUD   = 3'd1;
    localparam [2:0] PA_TURBINE = 3'd2;
    localparam [2:0] PA_BOAT    = 3'd3;
    localparam [2:0] PA_FISH0   = 3'd4;
    localparam [2:0] PA_FISH1   = 3'd5;
    localparam [2:0] PA_FISH2   = 3'd6;
    localparam [2:0] PA_SUN     = 3'd7;

    localparam [1:0] PB_NONE    = 2'd0;
    localparam [1:0] PB_BIRD    = 2'd1;
    localparam [1:0] PB_MIST    = 2'd2;
    localparam [1:0] PB_GLOW    = 2'd3;

    wire in_glass_w = (x >= 11'd76) && (x < 11'd1204) && (y >= 10'd104) && (y < g_bot_r);
    wire [9:0]  gy_off   = y - 10'd104;
    wire [11:0] x_p128   = {1'b0, x} + 12'd128;
    wire [11:0] x_p32    = {1'b0, x} + 12'd32;

    wire [9:0] wty_c     = island_top_r - 10'd96;
    wire [9:0] wt_top    = wty_c - 10'd48;
    wire [9:0] f0_y      = ddr_sea_y_r + 10'd14;
    wire [9:0] f1_y      = ddr_sea_y_r + 10'd14;
    wire [9:0] f2_y      = ddr_sea_y_r + 10'd32;
    wire       sun_ok    = !home_box_id && !is_b1_ngt && !is_b1_wet;
    wire       moon_ok   = !home_box_id && is_b1_ngt;
    wire       fish_ok   = !home_box_id && !is_b1_dry && ((ddr_sea_y_r + 10'd30) < seabed_r);
    wire       fish2_ok  = !home_box_id && !is_b1_dry && ((ddr_sea_y_r + 10'd48) < seabed_r);
    wire       fish_frm  = anim_frame[3];
    wire       bird_frm  = anim_frame[3];
    wire       bird_ok   = !home_box_id && !is_b1_wet && !t_high_r && !is_b1_cld && !is_b1_ngt;
    wire       glow_ok   = home_box_id ? (!t_high_r && (is_b2_ngt || led_on || (lux_smooth > 12'd100)))
                                       : (is_b1_ngt && !t_high_r);

    reg [2:0]  pa_type_w;
    reg [13:0] pa_addr_w;
    reg [3:0]  pa_sub_w;
    reg        pa_wt_hub_w;
    reg        pa_wt_spec_w;

    reg [1:0]  pb_type_w;
    reg [13:0] pb_addr_w;
    reg [2:0]  pb_sub_w;
    reg [1:0]  pb_meta_w;

    reg [6:0]  lx_a, ly_a;
    reg [4:0]  lx_f;
    reg [4:0]  lx_b, ly_b;
    reg [13:0] wt_base_w;

    // Port A 精灵：云朵（遮太阳）> 风电 > 木船 > 3 鱼 > 高清柔光圆日
    always @(*) begin
        pa_type_w    = PA_NONE;
        pa_addr_w    = 14'd0;
        pa_sub_w     = 4'd0;
        pa_wt_hub_w  = 1'b0;
        pa_wt_spec_w = 1'b0;
        lx_a         = 7'd0;
        ly_a         = 7'd0;
        lx_f         = 5'd0;
        wt_base_w    = 14'd2336 + {1'b0, wt_phase, 9'd0} + {4'd0, wt_phase, 6'd0};

        if (in_glass_w && !home_box_id) begin
            // 1) 4 朵视差飘云
            if ((y >= 10'd130) && (y < 10'd162) && (x_p128 >= {1'b0, cl0_x}) && (x_p128 < ({1'b0, cl0_x} + 12'd128))) begin
                lx_a      = x_p128 - {1'b0, cl0_x};
                ly_a      = y - 10'd130;
                pa_type_w = PA_CLOUD;
                pa_addr_w = {5'd0, ly_a[4:0], lx_a[6:3]};
                pa_sub_w  = {1'b0, lx_a[2:0]};
            end else if ((y >= 10'd136) && (y < 10'd168) && (x_p128 >= {1'b0, cl2_x}) && (x_p128 < ({1'b0, cl2_x} + 12'd128))) begin
                lx_a      = x_p128 - {1'b0, cl2_x};
                ly_a      = y - 10'd136;
                pa_type_w = PA_CLOUD;
                pa_addr_w = {5'd0, ly_a[4:0], lx_a[6:3]};
                pa_sub_w  = {1'b0, lx_a[2:0]};
            end else if ((y >= 10'd170) && (y < 10'd202) && (x_p128 >= {1'b0, cl1_x}) && (x_p128 < ({1'b0, cl1_x} + 12'd96))) begin
                lx_a      = x_p128 - {1'b0, cl1_x};
                ly_a      = y - 10'd170;
                pa_type_w = PA_CLOUD;
                pa_addr_w = 14'd512 + {6'd0, ly_a[4:0], 3'd0} + {7'd0, ly_a[4:0], 2'd0} + {10'd0, lx_a[6:3]};
                pa_sub_w  = {1'b0, lx_a[2:0]};
            end else if ((y >= 10'd176) && (y < 10'd208) && (x_p128 >= {1'b0, cl3_x}) && (x_p128 < ({1'b0, cl3_x} + 12'd96))) begin
                lx_a      = x_p128 - {1'b0, cl3_x};
                ly_a      = y - 10'd176;
                pa_type_w = PA_CLOUD;
                pa_addr_w = 14'd512 + {6'd0, ly_a[4:0], 3'd0} + {7'd0, ly_a[4:0], 2'd0} + {10'd0, lx_a[6:3]};
                pa_sub_w  = {1'b0, lx_a[2:0]};
            end
            // 2) 16 相抗锯齿风电叶轮
            else if ((x >= 11'd614) && (x < 11'd710) && (y >= wt_top) && (y < wt_top + 10'd96)) begin
                lx_a         = x - 11'd614;
                ly_a         = y - wt_top;
                pa_type_w    = PA_TURBINE;
                pa_addr_w    = wt_base_w + {5'd0, ly_a, 2'd0} + {6'd0, ly_a, 1'd0} + {11'd0, lx_a[6:4]};
                pa_sub_w     = lx_a[3:0];
                pa_wt_hub_w  = (lx_a >= 7'd43) && (lx_a <= 7'd52) && (ly_a >= 7'd43) && (ly_a <= 7'd52);
                pa_wt_spec_w = (lx_a >= 7'd45) && (lx_a <= 7'd47) && (ly_a >= 7'd45) && (ly_a <= 7'd47);
            end
            // 3) 精致木船
            else if ((x >= 11'd164) && (x < 11'd228) && (y >= ddr_boat_top_r) && (y < ddr_boat_top_r + 10'd48)) begin
                lx_a      = x - 11'd164;
                ly_a      = y - ddr_boat_top_r;
                pa_type_w = PA_BOAT;
                pa_addr_w = (ddr_boat_grounded_r ? 14'd1280 : 14'd896) + {5'd0, ly_a[5:0], lx_a[5:3]};
                pa_sub_w  = {1'b0, lx_a[2:0]};
            end
            // 4) 3 款热带鱼
            else if (fish_ok && (x >= fish0_x) && (x < fish0_x + 11'd32) && (y >= f0_y) && (y < f0_y + 10'd16)) begin
                lx_a      = x - fish0_x;
                ly_a      = y - f0_y;
                lx_f      = fish0_dir ? (5'd31 - lx_a[4:0]) : lx_a[4:0];
                pa_type_w = PA_FISH0;
                pa_addr_w = (fish_frm ? 14'd1728 : 14'd1664) + {8'd0, ly_a[3:0], lx_f[4:3]};
                pa_sub_w  = {1'b0, lx_f[2:0]};
            end else if (fish_ok && (x >= fish1_x) && (x < fish1_x + 11'd32) && (y >= f1_y) && (y < f1_y + 10'd16)) begin
                lx_a      = x - fish1_x;
                ly_a      = y - f1_y;
                lx_f      = fish1_dir ? (5'd31 - lx_a[4:0]) : lx_a[4:0];
                pa_type_w = PA_FISH1;
                pa_addr_w = (fish_frm ? 14'd1856 : 14'd1792) + {8'd0, ly_a[3:0], lx_f[4:3]};
                pa_sub_w  = {1'b0, lx_f[2:0]};
            end else if (fish2_ok && (x >= fish2_x) && (x < fish2_x + 11'd32) && (y >= f2_y) && (y < f2_y + 10'd16)) begin
                lx_a      = x - fish2_x;
                ly_a      = y - f2_y;
                lx_f      = fish2_dir ? (5'd31 - lx_a[4:0]) : lx_a[4:0];
                pa_type_w = PA_FISH2;
                pa_addr_w = (fish_frm ? 14'd1984 : 14'd1920) + {8'd0, ly_a[3:0], lx_f[4:3]};
                pa_sub_w  = {1'b0, lx_f[2:0]};
            end
        end
    end

    // Port B 精灵：6 团喷嘴高斯水雾 > 3 只海鸥 > 8 个萤火虫/孢子/光尘
    always @(*) begin
        pb_type_w = PB_NONE;
        pb_addr_w = 14'd0;
        pb_sub_w  = 3'd0;
        pb_meta_w = 2'd0;
        lx_b      = 5'd0;
        ly_b      = 5'd0;

        if (in_glass_w) begin
            // 1) 右壁加湿器 6 团 2x 放大高斯柔边水雾（64x64 飘逸雾团，0 额外 BRAM）
            if (humid_on && (x >= m0_x) && (x < m0_x + 11'd64) && (y >= m0_y) && (y < m0_y + 10'd64)) begin
                lx_b = (x - m0_x) >> 1; ly_b = (y - m0_y) >> 1;
                pb_type_w = PB_MIST; pb_addr_w = 14'd2176  + {7'd0, ly_b[4:0], lx_b[4:3]}; pb_sub_w = lx_b[2:0]; pb_meta_w = m0_age[6:5];
            end else if (humid_on && (x >= m1_x) && (x < m1_x + 11'd64) && (y >= m1_y) && (y < m1_y + 10'd64)) begin
                lx_b = (x - m1_x) >> 1; ly_b = (y - m1_y) >> 1;
                pb_type_w = PB_MIST; pb_addr_w = 14'd11552 + {7'd0, ly_b[4:0], lx_b[4:3]}; pb_sub_w = lx_b[2:0]; pb_meta_w = m1_age[6:5];
            end else if (humid_on && (x >= m2_x) && (x < m2_x + 11'd64) && (y >= m2_y) && (y < m2_y + 10'd64)) begin
                lx_b = (x - m2_x) >> 1; ly_b = (y - m2_y) >> 1;
                pb_type_w = PB_MIST; pb_addr_w = 14'd2176  + {7'd0, ly_b[4:0], lx_b[4:3]}; pb_sub_w = lx_b[2:0]; pb_meta_w = m2_age[6:5];
            end else if (humid_on && (x >= m3_x) && (x < m3_x + 11'd64) && (y >= m3_y) && (y < m3_y + 10'd64)) begin
                lx_b = (x - m3_x) >> 1; ly_b = (y - m3_y) >> 1;
                pb_type_w = PB_MIST; pb_addr_w = 14'd11552 + {7'd0, ly_b[4:0], lx_b[4:3]}; pb_sub_w = lx_b[2:0]; pb_meta_w = m3_age[6:5];
            end else if (humid_on && (x >= m4_x) && (x < m4_x + 11'd64) && (y >= m4_y) && (y < m4_y + 10'd64)) begin
                lx_b = (x - m4_x) >> 1; ly_b = (y - m4_y) >> 1;
                pb_type_w = PB_MIST; pb_addr_w = 14'd2176  + {7'd0, ly_b[4:0], lx_b[4:3]}; pb_sub_w = lx_b[2:0]; pb_meta_w = m4_age[6:5];
            end else if (humid_on && (x >= m5_x) && (x < m5_x + 11'd64) && (y >= m5_y) && (y < m5_y + 10'd64)) begin
                lx_b = (x - m5_x) >> 1; ly_b = (y - m5_y) >> 1;
                pb_type_w = PB_MIST; pb_addr_w = 14'd11552 + {7'd0, ly_b[4:0], lx_b[4:3]}; pb_sub_w = lx_b[2:0]; pb_meta_w = m5_age[6:5];
            end
            // 2) BOX-01 晴天 3 只扇翅海鸥
            else if (bird_ok && (y >= bird0_y) && (y < bird0_y + 10'd16) && (x_p32 >= {1'b0, bird0_x}) && (x_p32 < ({1'b0, bird0_x} + 12'd32))) begin
                lx_b = x_p32 - {1'b0, bird0_x}; ly_b = y - bird0_y;
                pb_type_w = PB_BIRD; pb_addr_w = (bird_frm ? 14'd2112 : 14'd2048) + {8'd0, ly_b[3:0], lx_b[4:3]}; pb_sub_w = lx_b[2:0];
            end else if (bird_ok && (y >= bird1_y) && (y < bird1_y + 10'd16) && (x_p32 >= {1'b0, bird1_x}) && (x_p32 < ({1'b0, bird1_x} + 12'd32))) begin
                lx_b = x_p32 - {1'b0, bird1_x}; ly_b = y - bird1_y;
                pb_type_w = PB_BIRD; pb_addr_w = ((!bird_frm) ? 14'd2112 : 14'd2048) + {8'd0, ly_b[3:0], lx_b[4:3]}; pb_sub_w = lx_b[2:0];
            end else if (bird_ok && (y >= bird2_y) && (y < bird2_y + 10'd16) && (x_p32 >= {1'b0, bird2_x}) && (x_p32 < ({1'b0, bird2_x} + 12'd32))) begin
                lx_b = x_p32 - {1'b0, bird2_x}; ly_b = y - bird2_y;
                pb_type_w = PB_BIRD; pb_addr_w = (bird_frm ? 14'd2112 : 14'd2048) + {8'd0, ly_b[3:0], lx_b[4:3]}; pb_sub_w = lx_b[2:0];
            end
            // 3) 萤火虫 / BOX-02 荧光孢子 / BOX-02 阳光浮尘
            else if (glow_ok && (x >= sp_x0) && (x < sp_x0 + 11'd16) && (y >= sp_y0) && (y < sp_y0 + 10'd16)) begin
                lx_b = x - sp_x0; ly_b = y - sp_y0;
                pb_type_w = PB_GLOW; pb_addr_w = 14'd2304 + {9'd0, ly_b[3:0], lx_b[3]}; pb_sub_w = lx_b[2:0];
                pb_meta_w = {anim_frame[5], 1'b0};
            end else if (glow_ok && (x >= sp_x1) && (x < sp_x1 + 11'd16) && (y >= sp_y1) && (y < sp_y1 + 10'd16)) begin
                lx_b = x - sp_x1; ly_b = y - sp_y1;
                pb_type_w = PB_GLOW; pb_addr_w = 14'd2304 + {9'd0, ly_b[3:0], lx_b[3]}; pb_sub_w = lx_b[2:0];
                pb_meta_w = {~anim_frame[5], 1'b1};
            end else if (glow_ok && (x >= sp_x2) && (x < sp_x2 + 11'd16) && (y >= sp_y2) && (y < sp_y2 + 10'd16)) begin
                lx_b = x - sp_x2; ly_b = y - sp_y2;
                pb_type_w = PB_GLOW; pb_addr_w = 14'd2304 + {9'd0, ly_b[3:0], lx_b[3]}; pb_sub_w = lx_b[2:0];
                pb_meta_w = {anim_frame[4], 1'b0};
            end else if (glow_ok && (x >= sp_x3) && (x < sp_x3 + 11'd16) && (y >= sp_y3) && (y < sp_y3 + 10'd16)) begin
                lx_b = x - sp_x3; ly_b = y - sp_y3;
                pb_type_w = PB_GLOW; pb_addr_w = 14'd2304 + {9'd0, ly_b[3:0], lx_b[3]}; pb_sub_w = lx_b[2:0];
                pb_meta_w = {~anim_frame[4], 1'b1};
            end else if (glow_ok && (x >= sp_x4) && (x < sp_x4 + 11'd16) && (y >= sp_y4) && (y < sp_y4 + 10'd16)) begin
                lx_b = x - sp_x4; ly_b = y - sp_y4;
                pb_type_w = PB_GLOW; pb_addr_w = 14'd2304 + {9'd0, ly_b[3:0], lx_b[3]}; pb_sub_w = lx_b[2:0];
                pb_meta_w = {anim_frame[5] ^ anim_frame[4], 1'b0};
            end else if (glow_ok && (x >= sp_x5) && (x < sp_x5 + 11'd16) && (y >= sp_y5) && (y < sp_y5 + 10'd16)) begin
                lx_b = x - sp_x5; ly_b = y - sp_y5;
                pb_type_w = PB_GLOW; pb_addr_w = 14'd2304 + {9'd0, ly_b[3:0], lx_b[3]}; pb_sub_w = lx_b[2:0];
                pb_meta_w = {~(anim_frame[5] ^ anim_frame[4]), 1'b1};
            end else if (glow_ok && home_box_id && (x >= sp_x6) && (x < sp_x6 + 11'd16) && (y >= sp_y6) && (y < sp_y6 + 10'd16)) begin
                lx_b = x - sp_x6; ly_b = y - sp_y6;
                pb_type_w = PB_GLOW; pb_addr_w = 14'd2304 + {9'd0, ly_b[3:0], lx_b[3]}; pb_sub_w = lx_b[2:0];
                pb_meta_w = {anim_frame[5], 1'b0};
            end else if (glow_ok && home_box_id && (x >= sp_x7) && (x < sp_x7 + 11'd16) && (y >= sp_y7) && (y < sp_y7 + 10'd16)) begin
                lx_b = x - sp_x7; ly_b = y - sp_y7;
                pb_type_w = PB_GLOW; pb_addr_w = 14'd2304 + {9'd0, ly_b[3:0], lx_b[3]}; pb_sub_w = lx_b[2:0];
                pb_meta_w = {~anim_frame[5], 1'b1};
            end
        end
    end

    // ========================================================================
    // Stage 0 程序化光效与粒子：tint(柔光/倒影) | beam(独立灯塔光) | fx(雨/雪/风流/雾锥)
    // ========================================================================
    reg        tint_en_w;
    reg [11:0] tint_rgb_w;
    reg [1:0]  tint_alpha_w;

    reg        beam_en_w;
    reg [11:0] beam_rgb_w;
    reg [1:0]  beam_alpha_w;

    wire       lt_active       = !home_box_id && (w_lit_r || l_low_r || is_b1_ngt || is_b1_wet);
    wire       b2_wet          = home_box_id && (h_high_r || (ddr_scene_id == 4'd10));
    wire       any_cold        = t_low_r || (ddr_scene_id == 4'd3) || (ddr_scene_id == 4'd9) ||
                                 (ddr_scene_id == 4'd12) || (ddr_scene_id == 4'd13);
    wire       b1_storm        = !home_box_id && is_b1_wet;
    wire       any_rain        = b1_storm || b2_wet;
    wire       lightning_flash = b1_storm && (anim_frame[6:0] < 7'd3);
    wire       bayer_half      = x[0] ^ y[0];
    wire       bayer_qtr       = (!x[0]) && (!y[0]);

    // ------------------------------------------------------------------------
    // Stage 0 独立程序化天体通道（HTML 旋转太阳 + 独立血月/弯月 + 暗夜星空，彻底脱离 Port A）
    // ------------------------------------------------------------------------
    wire [10:0] sun_dx_w   = (x >= sun_x_r) ? (x - sun_x_r) : (sun_x_r - x);
    wire [9:0]  sun_dy_w   = (y >= sun_y_r) ? (y - sun_y_r) : (sun_y_r - y);
    wire        sun_in_w   = in_glass_w && sun_ok && (sun_dx_w <= 11'd112) && (sun_dy_w <= 10'd112);

    // 独立弯月中心 (moon_x_r, moon_y_r)，过热时叠加抖动与 12 道旋转血月芒刺，包围盒放宽至 ±56
    wire signed [11:0] mdx_full = $signed({1'b0, x}) - $signed({1'b0, moon_x_r});
    wire signed [10:0] mdy_full = $signed({1'b0, y}) - $signed({1'b0, moon_y_r});
    wire               moon_in_w = in_glass_w && moon_ok &&
                                   (mdx_full >= -12'sd56) && (mdx_full <= 12'sd56) &&
                                   (mdy_full >= -11'sd56) && (mdy_full <= 11'sd56);
    wire signed [7:0]  moon_dx_w = mdx_full[7:0];
    wire signed [7:0]  moon_dy_w = mdy_full[7:0];

    // 12 道旋转芒刺命中判定（过热时芒刺块由 ±3 px 扩至 ±5 px，太阳与血月共用）
    wire [10:0] ray_half_x    = t_high_r ? 11'd5 : 11'd3;
    wire [9:0]  ray_half_y    = t_high_r ? 10'd5 : 10'd3;
    wire        cel_ray_in_w  = sun_in_w || (moon_in_w && t_high_r);
    wire        sun_ray_hit_w = cel_ray_in_w && (
        ((x + ray_half_x >= ray_x[0])  && (x <= ray_x[0]  + ray_half_x) && (y + ray_half_y >= ray_y[0])  && (y <= ray_y[0]  + ray_half_y)) ||
        ((x + ray_half_x >= ray_x[1])  && (x <= ray_x[1]  + ray_half_x) && (y + ray_half_y >= ray_y[1])  && (y <= ray_y[1]  + ray_half_y)) ||
        ((x + ray_half_x >= ray_x[2])  && (x <= ray_x[2]  + ray_half_x) && (y + ray_half_y >= ray_y[2])  && (y <= ray_y[2]  + ray_half_y)) ||
        ((x + ray_half_x >= ray_x[3])  && (x <= ray_x[3]  + ray_half_x) && (y + ray_half_y >= ray_y[3])  && (y <= ray_y[3]  + ray_half_y)) ||
        ((x + ray_half_x >= ray_x[4])  && (x <= ray_x[4]  + ray_half_x) && (y + ray_half_y >= ray_y[4])  && (y <= ray_y[4]  + ray_half_y)) ||
        ((x + ray_half_x >= ray_x[5])  && (x <= ray_x[5]  + ray_half_x) && (y + ray_half_y >= ray_y[5])  && (y <= ray_y[5]  + ray_half_y)) ||
        ((x + ray_half_x >= ray_x[6])  && (x <= ray_x[6]  + ray_half_x) && (y + ray_half_y >= ray_y[6])  && (y <= ray_y[6]  + ray_half_y)) ||
        ((x + ray_half_x >= ray_x[7])  && (x <= ray_x[7]  + ray_half_x) && (y + ray_half_y >= ray_y[7])  && (y <= ray_y[7]  + ray_half_y)) ||
        ((x + ray_half_x >= ray_x[8])  && (x <= ray_x[8]  + ray_half_x) && (y + ray_half_y >= ray_y[8])  && (y <= ray_y[8]  + ray_half_y)) ||
        ((x + ray_half_x >= ray_x[9])  && (x <= ray_x[9]  + ray_half_x) && (y + ray_half_y >= ray_y[9])  && (y <= ray_y[9]  + ray_half_y)) ||
        ((x + ray_half_x >= ray_x[10]) && (x <= ray_x[10] + ray_half_x) && (y + ray_half_y >= ray_y[10]) && (y <= ray_y[10] + ray_half_y)) ||
        ((x + ray_half_x >= ray_x[11]) && (x <= ray_x[11] + ray_half_x) && (y + ray_half_y >= ray_y[11]) && (y <= ray_y[11] + ray_half_y))
    );

    // 暗夜星空（覆盖非 B1_NGT 槽位如干+黑、冷+黑、热+黑、干冷+黑）
    wire [7:0] star_h_w      = hash8(x[9:4], y[8:3]);
    wire       star_hit_w    = in_glass_w && moon_ok && !is_b1_wet && (ddr_scene_id != 4'd1) &&
                               (y >= 10'd112) && (y < island_top_r - 10'd36) &&
                               (x[3:1] == star_h_w[2:0]) && (y[2:1] == star_h_w[4:3]) &&
                               (star_h_w[7:5] == 3'd0);
    wire       star_bright_w = (anim_frame[5:4] == star_h_w[6:5]);

    // 实时大气调光模式（Stage 0 预判 -> Stage 1/2 寄存，Stage 2 仅 1 级 LUT）
    wire need_b1_ngt_dim = !home_box_id && is_b1_ngt && (ddr_scene_id != 4'd1);
    wire need_b2_ngt_dim =  home_box_id && is_night_r && (ddr_scene_id != 4'd7);
    wire [2:0] grade_mode_w =
        !in_glass_w                                                                   ? 3'd0 :
        need_b1_ngt_dim                                                               ? ((y < island_top_r + 10'd16) ? 3'd1 : 3'd2) :
        need_b2_ngt_dim                                                               ? 3'd3 :
        (any_cold && any_rain)                                                        ? 3'd5 :
        (t_high_r && (any_rain || home_box_id))                                       ? 3'd6 :
        (is_dusk_r && !is_night_r && !any_rain && (ddr_scene_id != 4'd1) && (ddr_scene_id != 4'd7)) ? 3'd4 :
        (l_high_r && !is_night_r && !any_rain && !home_box_id && (y < island_top_r))  ? 3'd7 : 3'd0;

    // 临时运算变量（TINT 与 BEAM 专用）
    reg [10:0] cone_l, cone_r, b2_l, b2_r;
    reg [10:0] lt_dx, ref_cx, ref_dx;
    reg [9:0]  lt_dy, ref_dy;
    reg [10:0] lt_manh;
    reg [11:0] lt_dy5, lt_dy10;

    // ------------------------------------------------------------------------
    // Stage 0A：TINT 层 + BEAM 层（与 FX 层解耦并行）
    // ------------------------------------------------------------------------
    always @(*) begin
        tint_en_w    = 1'b0;
        tint_rgb_w   = 12'hDEF;
        tint_alpha_w = 2'd0;
        beam_en_w    = 1'b0;
        beam_rgb_w   = 12'hFF7;
        beam_alpha_w = 2'd1;

        cone_l = 11'd440; cone_r = 11'd840; b2_l = 11'd420; b2_r = 11'd860;
        lt_dx = 11'd0; lt_dy = 10'd0; lt_manh = 11'd0; lt_dy5 = 12'd0; lt_dy10 = 12'd0;
        ref_cx = 11'd640; ref_dx = 11'd0; ref_dy = 10'd0;

        if (in_glass_w) begin
            // A) TINT 层：顶棚 LED 渐隐柔光 / BOX-02 实时阳光束 / 太阳随动海面倒影 / 闪电闪屏
            cone_l = (11'd444 > {3'd0, gy_off[9:2]}) ? (11'd444 - {3'd0, gy_off[9:2]}) : 11'd76;
            cone_r = 11'd836 + {3'd0, gy_off[9:2]};
            if (led_on && (x >= cone_l) && (x < cone_r)) begin
                if (gy_off < 10'd115) begin
                    tint_en_w    = 1'b1;
                    tint_rgb_w   = home_box_id ? 12'hE7F : 12'hDEF;
                    tint_alpha_w = 2'd0;
                end else if ((gy_off < 10'd175) && ({y[0], x[0]} != 2'b11)) begin
                    tint_en_w    = 1'b1;
                    tint_rgb_w   = home_box_id ? 12'hE6F : 12'hCDE;
                    tint_alpha_w = 2'd0;
                end else if ((gy_off < 10'd265) && bayer_half) begin
                    tint_en_w    = 1'b1;
                    tint_rgb_w   = home_box_id ? 12'hD6F : 12'hBCD;
                    tint_alpha_w = 2'd0;
                end else if ((gy_off < 10'd375) && bayer_qtr) begin
                    tint_en_w    = 1'b1;
                    tint_rgb_w   = home_box_id ? 12'hC5E : 12'hABC;
                    tint_alpha_w = 2'd0;
                end
            end else if (home_box_id && !is_b2_ngt && !t_high_r && (lux_smooth > 12'd80) && (gy_off < 10'd440)) begin
                b2_l = (b2_beam_cx_r > (11'd170 + {2'd0, gy_off[9:1]})) ? (b2_beam_cx_r - 11'd170 - {2'd0, gy_off[9:1]}) : 11'd76;
                b2_r = b2_beam_cx_r + 11'd170 + {2'd0, gy_off[9:1]};
                if ((x >= b2_l) && (x < b2_r)) begin
                    if (b2_beam_hi_r && (gy_off < 10'd150)) begin
                        tint_en_w    = 1'b1;
                        tint_rgb_w   = 12'hFFA;
                        tint_alpha_w = 2'd0;
                    end else if (b2_beam_hi_r && (gy_off < 10'd235) && ({y[0], x[0]} != 2'b11)) begin
                        tint_en_w    = 1'b1;
                        tint_rgb_w   = 12'hFFB;
                        tint_alpha_w = 2'd0;
                    end else if (bayer_half && (gy_off < 10'd345)) begin
                        tint_en_w    = 1'b1;
                        tint_rgb_w   = 12'hEFC;
                        tint_alpha_w = 2'd0;
                    end else if (bayer_qtr) begin
                        tint_en_w    = 1'b1;
                        tint_rgb_w   = 12'hDFB;
                        tint_alpha_w = 2'd0;
                    end
                end
            end

            // BOX-01 随太阳 sun_x_r 或血月/弯月 moon_x_r 实时联动的海面波光倒影（过热熔岩红橙 + 增宽）
            if ((sun_ok || moon_ok) && !is_b1_dry && (y >= ddr_sea_y_r + 10'd4) && (y < ddr_sea_y_r + 10'd84)) begin
                ref_dy = y - (ddr_sea_y_r + 10'd4);
                ref_cx = (moon_ok ? moon_x_r : sun_x_r) + {{7{ripple_dx[2]}}, ripple_dx, 1'b0};
                ref_dx = (x >= ref_cx) ? (x - ref_cx) : (ref_cx - x);
                if ((ref_dy[1:0] < 2'd3) && (ref_dx + {4'd0, ref_dy[6:2]} < (t_high_r ? 11'd36 : 11'd28))) begin
                    tint_en_w    = 1'b1;
                    tint_rgb_w   = t_high_r ? 12'hF41 :
                                   moon_ok  ? 12'hFE9 : (l_high_r ? 12'hFFF : 12'hFE8);
                    tint_alpha_w = (ref_dy < 10'd28 && ref_dx < (t_high_r ? 11'd18 : 11'd14)) ? 2'd1 : 2'd0;
                end
            end

            // BOX-02 过热顶棚红警呼吸光幕（无天体玻璃舱补强过热压迫感）
            if (home_box_id && t_high_r && (gy_off < 10'd220) && (x >= 11'd116) && (x < 11'd1164)) begin
                if (gy_off < 10'd76) begin
                    tint_en_w    = 1'b1;
                    tint_rgb_w   = 12'hF20;
                    tint_alpha_w = anim_frame[4] ? 2'd1 : 2'd0;
                end else if ((gy_off < 10'd148) && (anim_frame[4] ? ({y[0], x[0]} != 2'b11) : bayer_half)) begin
                    tint_en_w    = 1'b1;
                    tint_rgb_w   = 12'hE20;
                    tint_alpha_w = 2'd0;
                end else if (bayer_qtr) begin
                    tint_en_w    = 1'b1;
                    tint_rgb_w   = 12'hC10;
                    tint_alpha_w = 2'd0;
                end
            end

            // BOX-02 过湿实时半透明漫岸积水层（锚定 g_bot_r - 154，标准/紧凑底座精确对齐 B2_WET.BMP）
            if (b2_wet && (y >= g_bot_r - 10'd154)) begin
                tint_en_w    = 1'b1;
                tint_rgb_w   = t_low_r ? 12'h8DF : (is_night_r ? 12'h147 : 12'h18C);
                tint_alpha_w = (y >= g_bot_r - 10'd120) ? 2'd1 : 2'd0;
            end

            // 双箱通用：四边红温呼吸暗角（t_high_r == 1 时四边叠加随 anim_frame 脉动的红橙警示光晕）
            if (t_high_r) begin
                if ((x < 11'd96) || (x >= 11'd1184) || (y < 10'd126) || (y >= g_bot_r - 10'd18)) begin
                    tint_en_w    = 1'b1;
                    tint_rgb_w   = 12'hF20;
                    tint_alpha_w = anim_frame[4] ? 2'd1 : 2'd0;
                end else if (((x < 11'd112) || (x >= 11'd1168) || (y < 10'd142) || (y >= g_bot_r - 10'd32)) &&
                             (anim_frame[4] || bayer_half)) begin
                    tint_en_w    = 1'b1;
                    tint_rgb_w   = 12'hE10;
                    tint_alpha_w = 2'd0;
                end
            end

            // 暴雨全屏闪电微闪
            if (lightning_flash) begin
                tint_en_w    = 1'b1;
                tint_rgb_w   = 12'hEFF;
                tint_alpha_w = 2'd0;
            end

            // B) BEAM 层：BOX-01 独立灯塔 360° 透视旋转探照光
            if (lt_active) begin
                lt_dx   = (x >= 11'd832) ? (x - 11'd832) : (11'd832 - x);
                lt_dy   = (y >= wty_c)   ? (y - wty_c)   : (wty_c - y);
                lt_manh = lt_dx + {1'b0, lt_dy};

                if (lt_manh <= 11'd9) begin
                    beam_en_w    = 1'b1;
                    beam_rgb_w   = 12'hFFF;
                    beam_alpha_w = (lt_manh <= 11'd5) ? 2'd3 : 2'd2;
                end else if (lt_flash_r && (lt_manh <= 11'd26)) begin
                    beam_en_w    = 1'b1;
                    beam_rgb_w   = (lt_manh <= 11'd15) ? 12'hFFA : 12'hFF6;
                    beam_alpha_w = (lt_manh <= 11'd15) ? 2'd2 : ((lt_manh <= 11'd21) ? 2'd1 : 2'd0);
                end else if ((lt_len_r >= 9'd18) &&
                             ((lt_dir_r && (x > 11'd832) && (lt_dx <= {2'd0, lt_len_r})) ||
                              (!lt_dir_r && (x < 11'd832) && (lt_dx <= {2'd0, lt_len_r})))) begin
                    lt_dy5  = {1'b0, lt_dy, 2'b00} + {3'd0, lt_dy};
                    lt_dy10 = {lt_dy, 3'b000} + {2'd0, lt_dy, 1'b0};
                    if (lt_dy10 <= ({1'b0, lt_dx} + 12'd18)) begin
                        beam_en_w    = 1'b1;
                        beam_rgb_w   = (lt_dx < 11'd72) ? 12'hFFA : 12'hFF6;
                        beam_alpha_w = (lt_dx < 11'd72) ? 2'd2 :
                                       (lt_dx < 11'd168) ? 2'd1 : 2'd0;
                    end else if (lt_dy5 <= ({1'b0, lt_dx} + 12'd28)) begin
                        if ((lt_dx < 11'd180) || bayer_half) begin
                            beam_en_w    = 1'b1;
                            beam_rgb_w   = 12'hFD4;
                            beam_alpha_w = (lt_dx < 11'd64) ? 2'd1 : 2'd0;
                        end
                    end
                end
            end
        end
    end

    // ------------------------------------------------------------------------
    // Stage 0B：FX 四组完全并行求值（消除 12 级串行 !fx_en_w 链，将深度从 21 压至 ~9）
    // ------------------------------------------------------------------------
    // (1) 海面波浪 / 湿冷高水位结冰层 / BOX-02 过湿漫岸动态水线（过热波纹加速）
    wire signed [2:0] wave_dy_w = sin16_s3(x[6:3] + (t_high_r ? anim_frame[4:1] : anim_frame[5:2]));
    wire [9:0]        wave_y_w  = ddr_sea_y_r + {{7{wave_dy_w[2]}}, wave_dy_w};
    wire [9:0]        b2_wly_w  = (g_bot_r - 10'd156) + (t_low_r ? 10'd0 : {{7{wave_dy_w[2]}}, wave_dy_w});
    wire              b1_sea_wave = (!home_box_id) && (!is_b1_cld) && (!is_b1_dry) &&
                                    (y >= wave_y_w) && (y < wave_y_w + 10'd3);
    wire              b1_wet_ice  = (!home_box_id) && is_b1_cld && is_b1_wet &&
                                    (y + 10'd2 >= ddr_sea_y_r) && (y < ddr_sea_y_r + 10'd6);
    wire              b2_wl_hit   = b2_wet && (y >= b2_wly_w) && (y < b2_wly_w + (t_low_r ? 10'd5 : 10'd3));
    wire              fx_wave_en    = b1_sea_wave | b1_wet_ice | b2_wl_hit;
    wire [11:0]       fx_wave_rgb   = b1_wet_ice ? ((y <= ddr_sea_y_r) ? 12'hFFF : 12'hBDF) :
                                      b2_wl_hit  ? (t_low_r ? ((y == b2_wly_w) ? 12'hFFF : 12'hBDF) :
                                                              ((y == b2_wly_w) ? 12'hEFF : 12'h7DF)) :
                                      ((y == wave_y_w) ? 12'hDFF : 12'h7DF);
    wire [1:0]        fx_wave_alpha = (b1_wet_ice || (b2_wl_hit && t_low_r)) ? 2'd3 :
                                      ((y == wave_y_w) || (y == b2_wly_w))   ? 2'd2 : 2'd1;

    // (2) 右壁加湿双铜喷嘴高压雾锥 + 高功率细密柔雾微滴（并行）
    reg        fx_nz_en, fx_hd_en;
    reg [11:0] fx_nz_rgb;
    reg [1:0]  fx_nz_alpha, fx_hd_alpha;
    reg [10:0] nz_dx;
    reg [9:0]  nz_dy0, nz_dy1, nz_half;
    reg [7:0]  nz_h;
    reg [10:0] hd_skew;
    reg [7:0]  hd_h;
    reg [5:0]  hd_ry;

    always @(*) begin
        fx_nz_en = 1'b0; fx_nz_rgb = 12'hDFF; fx_nz_alpha = 2'd1;
        nz_dx = 11'd0; nz_dy0 = 10'd0; nz_dy1 = 10'd0; nz_half = 10'd0; nz_h = 8'd0;
        if (humid_on && (x >= 11'd1054) && (x < 11'd1190) && (y >= 10'd312) && (y < 10'd436)) begin
            nz_dx   = 11'd1190 - x;
            nz_dy0  = (y >= 10'd357) ? (y - 10'd357) : (10'd357 - y);
            nz_dy1  = (y >= 10'd393) ? (y - 10'd393) : (10'd393 - y);
            nz_half = 10'd3 + {4'd0, nz_dx[7:2]};
            nz_h    = hash8(x[5:0] + anim_frame[5:0], y[5:0]);
            if ((nz_dy0 < nz_half) || (nz_dy1 < nz_half)) begin
                if (nz_dx < 11'd32) begin
                    if ((nz_dy0 < 10'd5) || (nz_dy1 < 10'd5) || (nz_h[1:0] != 2'd0)) begin
                        fx_nz_en    = 1'b1;
                        fx_nz_rgb   = 12'hEFF;
                        fx_nz_alpha = (nz_dx < 11'd16) ? 2'd2 : 2'd1;
                    end
                end else if ((nz_dx < 11'd86) ? (nz_h[1:0] != 2'd0) : (nz_h[1:0] == 2'd0)) begin
                    fx_nz_en    = 1'b1;
                    fx_nz_rgb   = 12'hDFF;
                    fx_nz_alpha = (nz_dx < 11'd64) ? 2'd1 : 2'd0;
                end
            end
        end

        fx_hd_en = 1'b0; fx_hd_alpha = 2'd0;
        hd_skew = x + {3'd0, y[9:3]};
        hd_h    = hash8(hd_skew[10:5], 6'd19);
        hd_ry   = y[5:0] + hd_h[5:0] - {anim_frame[4:0], 1'b0};
        if (humid_on && (humid_lvl >= 7'd50) && (x >= 11'd300) && (x < 11'd1100) && (y >= 10'd200)) begin
            if ((hd_skew[4:0] == hd_h[4:0]) && (hd_h[7:6] == 2'd0) && (hd_ry < 6'd6)) begin
                fx_hd_en    = 1'b1;
                fx_hd_alpha = (hd_ry < 6'd4) ? 2'd1 : 2'd0;
            end
        end
    end

    wire        fx_hum_en    = fx_hd_en | fx_nz_en;
    wire [11:0] fx_hum_rgb   = fx_hd_en ? 12'hAFE     : fx_nz_rgb;
    wire [1:0]  fx_hum_alpha = fx_hd_en ? fx_hd_alpha : fx_nz_alpha;

    // (3) 左壁风扇 5 条连续平滑 S 型风带（消除分段振幅跳变与 8px 粗台阶撕裂，每帧 60fps 顺滑推进）
    wire        wf_bbox   = fan_on && (x >= 11'd76) && (x < 11'd680) && (y >= 10'd350) && (y < 10'd520);
    wire [9:0]  wf_xrel   = x[9:0] - 10'd76;
    wire [5:0]  wf_phbase = wf_xrel[7:2] - anim_frame[5:0];

    reg        w0_in_w, w1_in_w, w2_in_w, w3_in_w, w4_in_w;
    reg [9:0]  w0_yc_w, w1_yc_w, w2_yc_w, w3_yc_w, w4_yc_w;
    reg [7:0]  w0_pos_w, w1_pos_w, w2_pos_w, w3_pos_w, w4_pos_w;

    reg [9:0]  w0_tl, w1_tl, w2_tl, w3_tl, w4_tl;
    reg [9:0]  w0_p10, w1_p10, w2_p10, w3_p10, w4_p10;
    reg signed [5:0] w0_wv, w1_wv, w2_wv, w3_wv, w4_wv;

    always @(*) begin
        w0_tl    = (wf0_head > 10'd184) ? (wf0_head - 10'd184) : 10'd0;
        w0_p10   = wf_xrel - w0_tl;
        w0_wv    = sin64_s6(wf_phbase);
        w0_yc_w  = (10'd422 - {5'd0, wf_xrel[9:5]}) + {{4{w0_wv[5]}}, w0_wv};
        w0_in_w  = wf_bbox && (wf_xrel >= w0_tl) && (wf_xrel < wf0_head);
        w0_pos_w = w0_p10[7:0];

        w1_tl    = (wf1_head > 10'd168) ? (wf1_head - 10'd168) : 10'd0;
        w1_p10   = wf_xrel - w1_tl;
        w1_wv    = sin64_s6(wf_phbase + 6'd13);
        w1_yc_w  = (10'd434 - {6'd0, wf_xrel[9:6]}) + {{4{w1_wv[5]}}, w1_wv};
        w1_in_w  = wf_bbox && (wf_xrel >= w1_tl) && (wf_xrel < wf1_head);
        w1_pos_w = w1_p10[7:0];

        w2_tl    = (wf2_head > 10'd204) ? (wf2_head - 10'd204) : 10'd0;
        w2_p10   = wf_xrel - w2_tl;
        w2_wv    = sin64_s6(wf_phbase + 6'd27);
        w2_yc_w  = (10'd446 - {7'd0, wf_xrel[9:7]}) + {{4{w2_wv[5]}}, w2_wv};
        w2_in_w  = wf_bbox && (wf_xrel >= w2_tl) && (wf_xrel < wf2_head);
        w2_pos_w = w2_p10[7:0];

        w3_tl    = (wf3_head > 10'd172) ? (wf3_head - 10'd172) : 10'd0;
        w3_p10   = wf_xrel - w3_tl;
        w3_wv    = sin64_s6(wf_phbase + 6'd41);
        w3_yc_w  = (10'd458 + {7'd0, wf_xrel[9:7]}) + {{4{w3_wv[5]}}, w3_wv};
        w3_in_w  = wf_bbox && (wf_xrel >= w3_tl) && (wf_xrel < wf3_head);
        w3_pos_w = w3_p10[7:0];

        w4_tl    = (wf4_head > 10'd188) ? (wf4_head - 10'd188) : 10'd0;
        w4_p10   = wf_xrel - w4_tl;
        w4_wv    = sin64_s6(wf_phbase + 6'd54);
        w4_yc_w  = (10'd470 + {6'd0, wf_xrel[9:6]}) + {{4{w4_wv[5]}}, w4_wv};
        w4_in_w  = wf_bbox && (wf_xrel >= w4_tl) && (wf_xrel < wf4_head);
        w4_pos_w = w4_p10[7:0];
    end

    // (4) 天气层：暴雨 3 层 + 闪电 / BOX-02 冷凝水珠 / 霜寒飘雪 3 层 + 霜角（全并行求值）
    wire [10:0] r_skew_w = fan_on ? (x + {2'd0, y[9:1]}) : (x + {3'd0, y[9:2]});
    wire [10:0] r_col1_w = r_skew_w + 11'd17;
    wire [10:0] r_col2_w = r_skew_w + 11'd9;
    wire [7:0]  rh0_w    = hash8(r_skew_w[10:5], 6'd7);
    wire [7:0]  rh1_w    = hash8(r_col1_w[10:5], 6'd23);
    wire [7:0]  rh2_w    = hash8(r_col2_w[10:5], 6'd41);
    wire [5:0]  ry0_w    = y[5:0] + rh0_w[5:0] - {anim_frame[2:0], 3'b000};
    wire [5:0]  ry1_w    = y[5:0] + rh1_w[5:0] - {anim_frame[3:0], 2'b00};
    wire [5:0]  ry2_w    = y[5:0] + rh2_w[5:0] - {anim_frame[4:0], 1'b0};
    wire        rn0_en   = (r_skew_w[4:0] == rh0_w[4:0]) && (rh0_w[7:6] != 2'd0) && (ry0_w < 6'd14);
    wire        rn1_en   = (r_col1_w[4:0] == rh1_w[4:0]) && (rh1_w[7] == 1'b0)   && (ry1_w < 6'd9);
    wire        rn2_en   = (r_col2_w[4:0] == rh2_w[4:0]) && (rh2_w[7] == 1'b1)   && (ry2_w < 6'd6);
    wire [10:0] lgt_x_w  = 11'd748 - {3'd0, y[7:0]} + (y[5] ? 11'd12 : 11'd0);
    wire        lgt_en   = lightning_flash && (y >= 10'd120) && (y < island_top_r) &&
                           (x >= lgt_x_w) && (x < lgt_x_w + 11'd6);

    wire        fx_rn_en    = lgt_en | rn0_en | rn1_en | rn2_en;
    wire [11:0] fx_rn_rgb   = lgt_en ? 12'hFFE :
                              rn0_en ? ((ry0_w >= 6'd10) ? 12'hEFF : 12'h9EF) :
                              rn1_en ? 12'h7CE : 12'h5AC;
    wire [1:0]  fx_rn_alpha = lgt_en ? 2'd3 :
                              rn0_en ? ((ry0_w >= 6'd6) ? 2'd2 : 2'd1) :
                              rn1_en ? ((ry1_w >= 6'd4) ? 2'd1 : 2'd0) : 2'd0;

    // BOX-02 冷凝水珠
    wire [7:0]  b2w_h_w  = hash8(x[9:4], 6'd31);
    wire [5:0]  b2w_ry_w = y[5:0] + b2w_h_w[5:0] - anim_frame[5:0];
    wire        fx_b2w_en    = ((x < 11'd136) || (x >= 11'd1144)) &&
                               (x[3:0] >= b2w_h_w[3:0]) && (x[3:0] < b2w_h_w[3:0] + 4'd2) && (b2w_ry_w < 6'd5);
    wire [11:0] fx_b2w_rgb   = (b2w_ry_w == 6'd4) ? 12'hDFF : 12'h7DF;
    wire [1:0]  fx_b2w_alpha = (b2w_ry_w >= 6'd2) ? 2'd1 : 2'd0;

    // 3 层连续无回弹列哈希大雪 + 霜角（与暴雨同构连续模滚动，彻底根除 GIF 切帧回弹，双箱共用）
    wire signed [2:0] sn_sw0 = sin16_s3(y[7:4] + anim_frame[6:3]);
    wire [10:0] sx0_w  = x + (fan_on ? {2'd0, y[9:1]} : {3'd0, y[9:2]}) + {{8{sn_sw0[2]}}, sn_sw0};
    wire [7:0]  sh0_w  = hash8(sx0_w[10:5], 6'd13);
    wire [6:0]  sry0_w = y[6:0] + {1'b0, sh0_w[5:0]} - {anim_frame[5:0], 1'b0}; // 近层 2 px/帧 连续下落
    wire [4:0]  sdx0_w = (sx0_w[4:0] >= sh0_w[4:0]) ? (sx0_w[4:0] - sh0_w[4:0]) : (sh0_w[4:0] - sx0_w[4:0]);
    wire        sn0_core = (sh0_w[7:6] != 2'd0) && (sdx0_w == 5'd0) && (sry0_w == 7'd1);
    wire        sn0_edge = (sh0_w[7:6] != 2'd0) && (((sdx0_w <= 5'd1) && (sry0_w <= 7'd2)) &&
                                                    !((sdx0_w == 5'd1) && ((sry0_w == 7'd0) || (sry0_w == 7'd2))));
    wire        sn0_en   = sn0_core | sn0_edge;

    wire [10:0] sx1_w  = x + 11'd19 + (fan_on ? {3'd0, y[9:2]} : {4'd0, y[9:3]});
    wire [7:0]  sh1_w  = hash8(sx1_w[10:5], 6'd29);
    wire [6:0]  sry1_w = y[6:0] + {1'b0, sh1_w[5:0]} - anim_frame[6:0]; // 中层 1 px/帧 连续下落
    wire [4:0]  sdx1_w = (sx1_w[4:0] >= sh1_w[4:0]) ? (sx1_w[4:0] - sh1_w[4:0]) : (sh1_w[4:0] - sx1_w[4:0]);
    wire        sn1_core = (sh1_w[7] == 1'b0) && (sdx1_w == 5'd0) && (sry1_w == 7'd0);
    wire        sn1_edge = (sh1_w[7] == 1'b0) && (sdx1_w <= 5'd1) && (sry1_w <= 7'd1);
    wire        sn1_en   = sn1_core | sn1_edge;

    wire [10:0] sx2_w  = x + 11'd11 + {4'd0, y[9:3]};
    wire [7:0]  sh2_w  = hash8(sx2_w[9:4], 6'd47);
    wire [5:0]  sry2_w = y[5:0] + sh2_w[5:0] - anim_frame[6:1]; // 远层 0.5 px/帧 连续下落
    wire        sn2_en = (sh2_w[7:6] == 2'd0) && (sx2_w[3:0] == sh2_w[3:0]) && (sry2_w < 6'd2);

    wire        frost_en = (y < 10'd156) && ((x < 11'd128) || (x >= 11'd1152)) &&
                           ((y < 10'd110) || (x < 11'd82) || (x >= 11'd1198)) && (x[1] ^ y[1]);

    wire        fx_sn_en    = sn0_en | sn1_en | sn2_en | frost_en;
    wire [11:0] fx_sn_rgb   = sn0_en ? (sn0_core ? 12'hFFF : 12'hDFF) :
                              sn1_en ? (sn1_core ? 12'hEFF : 12'hBDF) :
                              sn2_en ? 12'hCEF : 12'hDFF;
    wire [1:0]  fx_sn_alpha = sn0_en ? (sn0_core ? 2'd3 : 2'd2) :
                              sn1_en ? (sn1_core ? 2'd2 : 2'd1) :
                              sn2_en ? 2'd1 : 2'd1;

    // 双箱共用 3 层斜向暴雨特效（BOX-02 保留侧边细水珠叠加）
    wire        fx_rnb2_en    = any_rain ? (fx_rn_en | (b2_wet && fx_b2w_en)) : 1'b0;
    wire [11:0] fx_rnb2_rgb   = fx_rn_en ? fx_rn_rgb   : fx_b2w_rgb;
    wire [1:0]  fx_rnb2_alpha = fx_rn_en ? fx_rn_alpha : fx_b2w_alpha;

    // 双箱共用连续大雪（湿冷时与暴雨共存成雨夹雪，不再被抑制）
    wire        fx_sn_act     = any_cold && fx_sn_en;

    // (5) 双箱共用过热上升炽热火星 & 白热蒸汽（全屏列哈希无回弹 + 正弦扭动，与底部 Doom 火焰呼应）
    wire signed [2:0] em_sw0   = sin16_s3(y[6:3] + anim_frame[5:2]);
    wire [10:0]       ex0_w    = x + {{8{em_sw0[2]}}, em_sw0};
    wire [7:0]        eh0_w    = hash8(ex0_w[10:5], 6'd53);
    wire [6:0]        ery0_w   = y[6:0] + {1'b0, eh0_w[5:0]} + {anim_frame[5:0], 1'b0}; // 2 px/帧 向上升腾
    wire [4:0]        edx0_w   = (ex0_w[4:0] >= eh0_w[4:0]) ? (ex0_w[4:0] - eh0_w[4:0]) : (eh0_w[4:0] - ex0_w[4:0]);
    wire              em0_core = (eh0_w[7:6] != 2'd0) && (edx0_w == 5'd0) && (ery0_w == 7'd1);
    wire              em0_glow = (eh0_w[7:6] != 2'd0) && (edx0_w <= 5'd1) && (ery0_w <= 7'd3);

    wire [10:0]       ex1_w    = x + 11'd13 - {{8{em_sw0[2]}}, em_sw0};
    wire [7:0]        eh1_w    = hash8(ex1_w[10:5], 6'd61);
    wire [6:0]        ery1_w   = y[6:0] + {1'b0, eh1_w[5:0]} + anim_frame[6:0]; // 1 px/帧 上升白热蒸汽丝
    wire              em1_en   = (eh1_w[7:6] == 2'd0) && (ex1_w[4:0] == eh1_w[4:0]) && (ery1_w < 7'd5);

    wire              fx_heat_en    = t_high_r && (em0_glow | em1_en);
    wire [11:0]       fx_heat_rgb   = em0_core ? 12'hFFD :
                                      em0_glow ? 12'hF71 :
                                      (ery1_w < 7'd2) ? 12'hFFA : 12'hF94;
    wire [1:0]        fx_heat_alpha = em0_core ? 2'd3 : em0_glow ? 2'd2 : 2'd1;

    wire        fx_hw_en      = fx_hum_en | fx_wave_en;
    wire [11:0] fx_hw_rgb     = fx_hum_en ? fx_hum_rgb   : fx_wave_rgb;
    wire [1:0]  fx_hw_alpha   = fx_hum_en ? fx_hum_alpha : fx_wave_alpha;

    // ========================================================================
    // 5. Stage 1 寄存 -> Stage 1 风带距离与 FX 汇合 / 双端口图集 BRAM -> Stage 2
    // ========================================================================
    reg [13:0] pa_addr_s1, pb_addr_s1;
    reg [2:0]  pa_type_s1, pa_type_s2;
    reg [3:0]  pa_sub_s1,  pa_sub_s2;
    reg        pa_wt_hub_s1,  pa_wt_hub_s2;
    reg        pa_wt_spec_s1, pa_wt_spec_s2;

    reg [1:0]  pb_type_s1, pb_type_s2;
    reg [2:0]  pb_sub_s1,  pb_sub_s2;
    reg [1:0]  pb_meta_s1, pb_meta_s2;

    reg        tint_en_s1, tint_en_s2;
    reg [11:0] tint_rgb_s1, tint_rgb_s2;
    reg [1:0]  tint_alpha_s1, tint_alpha_s2;

    reg        beam_en_s1, beam_en_s2;
    reg [11:0] beam_rgb_s1, beam_rgb_s2;
    reg [1:0]  beam_alpha_s1, beam_alpha_s2;

    // Stage 1 切半寄存：风带中心线 + 独立天气/加湿/波浪，彻底消除 20 级组合链
    reg        in_glass_s1;
    reg [9:0]  y_s1;
    reg        w0_in_s1, w1_in_s1, w2_in_s1, w3_in_s1, w4_in_s1;
    reg [9:0]  w0_yc_s1, w1_yc_s1, w2_yc_s1, w3_yc_s1, w4_yc_s1;
    reg [7:0]  w0_pos_s1, w1_pos_s1, w2_pos_s1, w3_pos_s1, w4_pos_s1;

    reg        fx_rnb2_en_s1, fx_sn_en_s1, fx_heat_en_s1, fx_hw_en_s1;
    reg [11:0] fx_rnb2_rgb_s1, fx_sn_rgb_s1, fx_heat_rgb_s1, fx_hw_rgb_s1;
    reg [1:0]  fx_rnb2_alp_s1, fx_sn_alp_s1, fx_heat_alp_s1, fx_hw_alp_s1;

    reg        fx_en_s2;
    reg [11:0] fx_rgb_s2;
    reg [1:0]  fx_alpha_s2;

    // 独立程序化天体通道与实时大气调光流水寄存（Stage 0 -> Stage 1 -> Stage 2）
    reg        sun_in_s1, sun_ray_hit_s1;
    reg [6:0]  sun_dx_s1, sun_dy_s1;
    reg        moon_in_s1;
    reg signed [7:0] moon_dx_s1, moon_dy_s1;
    reg        star_hit_s1, star_bright_s1;
    reg [2:0]  grade_mode_s1, grade_mode_s2;

    reg        cel_en_s2;
    reg [11:0] cel_rgb_s2;
    reg [1:0]  cel_alpha_s2;

    reg [1:0]  xy_lsb_s1, xy_lsb_s2;

    // Stage 1 组合：HTML 旋转红温太阳 / 血月狂转芒刺 / 暗夜星空求值（零 Stage 2 深度开销）
    wire [6:0] sun_maxd_s1 = (sun_dx_s1 >= sun_dy_s1) ? sun_dx_s1 : sun_dy_s1;
    wire [6:0] sun_r_ext   = {1'b0, sun_r_r};
    wire [6:0] sun_core_r  = (sun_r_ext > 7'd10) ? (sun_r_ext - 7'd10) : 7'd4;
    wire [6:0] sun_rim_r   = sun_r_ext + (t_high_r ? 7'd8 : 7'd6);
    wire [6:0] sun_aura_r  = sun_r_ext + (t_high_r ? 7'd32 : 7'd24);
    wire       heat_flk    = anim_frame[2];

    wire signed [8:0] m_cx_s1 = $signed({moon_dx_s1[7], moon_dx_s1}) - 9'sd10;
    wire signed [8:0] m_cy_s1 = $signed({moon_dy_s1[7], moon_dy_s1}) + 9'sd8;
    wire [13:0] m_r2_s1       = ($signed(moon_dx_s1) * $signed(moon_dx_s1)) +
                                ($signed(moon_dy_s1) * $signed(moon_dy_s1));
    wire [14:0] m_cut2_s1     = (m_cx_s1 * m_cx_s1) + (m_cy_s1 * m_cy_s1);
    wire        m_body_s1     = moon_in_s1 && (m_r2_s1 <= 14'd576) && (m_cut2_s1 > 15'd400);
    wire        m_crater_s1   = m_body_s1 && (
                                ((moon_dx_s1 >= -8'sd16) && (moon_dx_s1 <= -8'sd10) && (moon_dy_s1 >= -8'sd6) && (moon_dy_s1 <= 8'sd0)) ||
                                ((moon_dx_s1 >= -8'sd6)  && (moon_dx_s1 <= -8'sd1)  && (moon_dy_s1 >= 8'sd7)  && (moon_dy_s1 <= 8'sd12)));
    wire        m_halo_s1     = moon_in_s1 && (m_r2_s1 <= (t_high_r ? 14'd1444 : 14'd1024)) && !m_body_s1 && (m_cut2_s1 > 15'd324);

    reg        cel_s1_en;
    reg [11:0] cel_s1_rgb;
    reg [1:0]  cel_s1_alp;

    always @(*) begin
        cel_s1_en  = 1'b0;
        cel_s1_rgb = 12'hFD4;
        cel_s1_alp = 2'd3;
        if (m_body_s1) begin
            cel_s1_en  = 1'b1;
            cel_s1_rgb = t_high_r ? (m_crater_s1 ? 12'h900 : (heat_flk ? 12'hF41 : 12'hF21))
                                  : (m_crater_s1 ? 12'hDB6 : 12'hFE9);
            cel_s1_alp = 2'd3;
        end else if (moon_in_s1 && t_high_r && sun_ray_hit_s1) begin
            cel_s1_en  = 1'b1;
            cel_s1_rgb = heat_flk ? 12'hF71 : 12'hF30;
            cel_s1_alp = 2'd3;
        end else if (m_halo_s1) begin
            cel_s1_en  = 1'b1;
            cel_s1_rgb = t_high_r ? 12'hE20 : 12'h9AD;
            cel_s1_alp = t_high_r ? 2'd1 : 2'd0;
        end else if (sun_in_s1) begin
            if (t_high_r) begin
                if (sun_maxd_s1 <= sun_core_r) begin
                    cel_s1_en  = 1'b1;
                    cel_s1_rgb = l_high_r ? 12'hFDC : (heat_flk ? 12'hFA4 : 12'hF83);
                    cel_s1_alp = 2'd3;
                end else if (sun_maxd_s1 <= sun_r_ext) begin
                    cel_s1_en  = 1'b1;
                    cel_s1_rgb = heat_flk ? 12'hF31 : 12'hF20;
                    cel_s1_alp = 2'd3;
                end else if (sun_maxd_s1 <= sun_rim_r) begin
                    cel_s1_en  = 1'b1;
                    cel_s1_rgb = heat_flk ? 12'hE10 : 12'hC10;
                    cel_s1_alp = 2'd3;
                end else if (sun_ray_hit_s1) begin
                    cel_s1_en  = 1'b1;
                    cel_s1_rgb = heat_flk ? 12'hF92 : 12'hF51;
                    cel_s1_alp = 2'd3;
                end else if (sun_maxd_s1 <= sun_aura_r) begin
                    cel_s1_en  = 1'b1;
                    cel_s1_rgb = 12'hF30;
                    cel_s1_alp = 2'd1;
                end
            end else begin
                if (sun_maxd_s1 <= sun_r_ext) begin
                    cel_s1_en  = 1'b1;
                    cel_s1_rgb = l_high_r ? 12'hFFF : (is_dusk_r ? 12'hFA4 : (t_low_r ? 12'hFFE : 12'hFD4));
                    cel_s1_alp = 2'd3;
                end else if (sun_maxd_s1 <= sun_rim_r) begin
                    cel_s1_en  = 1'b1;
                    cel_s1_rgb = is_dusk_r ? 12'hE61 : 12'hFA0;
                    cel_s1_alp = 2'd3;
                end else if (sun_ray_hit_s1) begin
                    cel_s1_en  = 1'b1;
                    cel_s1_rgb = l_high_r ? 12'hFFF : 12'hFE7;
                    cel_s1_alp = 2'd3;
                end else if (l_high_r && (sun_maxd_s1 <= sun_aura_r)) begin
                    cel_s1_en  = 1'b1;
                    cel_s1_rgb = 12'hFFA;
                    cel_s1_alp = 2'd0;
                end
            end
        end else if (star_hit_s1) begin
            cel_s1_en  = 1'b1;
            cel_s1_rgb = star_bright_s1 ? 12'hFFF : 12'h9CE;
            cel_s1_alp = star_bright_s1 ? 2'd3 : 2'd1;
        end
    end

    // Stage 1 组合：5 条风带 |y_s1 - yc_s1| 距离判定 + 扁平汇合（仅 ~7 级 LUT，打入 Stage 2）
    reg        wf0_s1_en, wf1_s1_en, wf2_s1_en, wf3_s1_en, wf4_s1_en;
    reg [11:0] wf0_s1_rgb, wf1_s1_rgb, wf2_s1_rgb, wf3_s1_rgb, wf4_s1_rgb;
    reg [1:0]  wf0_s1_alp, wf1_s1_alp, wf2_s1_alp, wf3_s1_alp, wf4_s1_alp;
    reg [9:0]  d0_s1, d1_s1, d2_s1, d3_s1, d4_s1;

    always @(*) begin
        wf0_s1_en = 1'b0; wf0_s1_rgb = 12'hEFF; wf0_s1_alp = 2'd0;
        d0_s1 = (y_s1 >= w0_yc_s1) ? (y_s1 - w0_yc_s1) : (w0_yc_s1 - y_s1);
        if (w0_in_s1 && ((d0_s1 == 10'd0) ||
                         ((d0_s1 == 10'd1) && (w0_pos_s1 >= 8'd20) && (w0_pos_s1 < 8'd164)) ||
                         ((d0_s1 == 10'd2) && (w0_pos_s1 >= 8'd44) && (w0_pos_s1 < 8'd140)))) begin
            wf0_s1_en  = 1'b1;
            wf0_s1_rgb = (d0_s1 == 10'd0) ? 12'hEFF : ((d0_s1 == 10'd1) ? 12'h9EF : 12'h5CE);
            wf0_s1_alp = (d0_s1 == 10'd2) ? 2'd0 : (d0_s1 == 10'd1) ? 2'd1 :
                         ((w0_pos_s1 >= 8'd30) && (w0_pos_s1 < 8'd154)) ? 2'd2 :
                         ((w0_pos_s1 >= 8'd12) && (w0_pos_s1 < 8'd172)) ? 2'd1 : 2'd0;
        end

        wf1_s1_en = 1'b0; wf1_s1_rgb = 12'hDFF; wf1_s1_alp = 2'd0;
        d1_s1 = (y_s1 >= w1_yc_s1) ? (y_s1 - w1_yc_s1) : (w1_yc_s1 - y_s1);
        if (w1_in_s1 && ((d1_s1 == 10'd0) ||
                         ((d1_s1 == 10'd1) && (w1_pos_s1 >= 8'd18) && (w1_pos_s1 < 8'd150)) ||
                         ((d1_s1 == 10'd2) && (w1_pos_s1 >= 8'd40) && (w1_pos_s1 < 8'd128)))) begin
            wf1_s1_en  = 1'b1;
            wf1_s1_rgb = (d1_s1 == 10'd0) ? 12'hDFF : ((d1_s1 == 10'd1) ? 12'h8DF : 12'h4BD);
            wf1_s1_alp = (d1_s1 == 10'd2) ? 2'd0 : (d1_s1 == 10'd1) ? 2'd1 :
                         ((w1_pos_s1 >= 8'd26) && (w1_pos_s1 < 8'd142)) ? 2'd2 :
                         ((w1_pos_s1 >= 8'd10) && (w1_pos_s1 < 8'd158)) ? 2'd1 : 2'd0;
        end

        wf2_s1_en = 1'b0; wf2_s1_rgb = 12'hFFF; wf2_s1_alp = 2'd0;
        d2_s1 = (y_s1 >= w2_yc_s1) ? (y_s1 - w2_yc_s1) : (w2_yc_s1 - y_s1);
        if (w2_in_s1 && ((d2_s1 == 10'd0) ||
                         ((d2_s1 == 10'd1) && (w2_pos_s1 >= 8'd22) && (w2_pos_s1 < 8'd182)) ||
                         ((d2_s1 == 10'd2) && (w2_pos_s1 >= 8'd48) && (w2_pos_s1 < 8'd156)))) begin
            wf2_s1_en  = 1'b1;
            wf2_s1_rgb = (d2_s1 == 10'd0) ? 12'hFFF : ((d2_s1 == 10'd1) ? 12'hAEF : 12'h6CE);
            wf2_s1_alp = (d2_s1 == 10'd2) ? 2'd0 : (d2_s1 == 10'd1) ? 2'd1 :
                         ((w2_pos_s1 >= 8'd32) && (w2_pos_s1 < 8'd172)) ? 2'd2 :
                         ((w2_pos_s1 >= 8'd14) && (w2_pos_s1 < 8'd190)) ? 2'd1 : 2'd0;
        end

        wf3_s1_en = 1'b0; wf3_s1_rgb = 12'hDFF; wf3_s1_alp = 2'd0;
        d3_s1 = (y_s1 >= w3_yc_s1) ? (y_s1 - w3_yc_s1) : (w3_yc_s1 - y_s1);
        if (w3_in_s1 && ((d3_s1 == 10'd0) ||
                         ((d3_s1 == 10'd1) && (w3_pos_s1 >= 8'd18) && (w3_pos_s1 < 8'd154)) ||
                         ((d3_s1 == 10'd2) && (w3_pos_s1 >= 8'd42) && (w3_pos_s1 < 8'd130)))) begin
            wf3_s1_en  = 1'b1;
            wf3_s1_rgb = (d3_s1 == 10'd0) ? 12'hDFF : ((d3_s1 == 10'd1) ? 12'h8DF : 12'h4BD);
            wf3_s1_alp = (d3_s1 == 10'd2) ? 2'd0 : (d3_s1 == 10'd1) ? 2'd1 :
                         ((w3_pos_s1 >= 8'd28) && (w3_pos_s1 < 8'd144)) ? 2'd2 :
                         ((w3_pos_s1 >= 8'd12) && (w3_pos_s1 < 8'd160)) ? 2'd1 : 2'd0;
        end

        wf4_s1_en = 1'b0; wf4_s1_rgb = 12'hEFF; wf4_s1_alp = 2'd0;
        d4_s1 = (y_s1 >= w4_yc_s1) ? (y_s1 - w4_yc_s1) : (w4_yc_s1 - y_s1);
        if (w4_in_s1 && ((d4_s1 == 10'd0) ||
                         ((d4_s1 == 10'd1) && (w4_pos_s1 >= 8'd20) && (w4_pos_s1 < 8'd168)) ||
                         ((d4_s1 == 10'd2) && (w4_pos_s1 >= 8'd46) && (w4_pos_s1 < 8'd142)))) begin
            wf4_s1_en  = 1'b1;
            wf4_s1_rgb = (d4_s1 == 10'd0) ? 12'hEFF : ((d4_s1 == 10'd1) ? 12'h9EF : 12'h5CE);
            wf4_s1_alp = (d4_s1 == 10'd2) ? 2'd0 : (d4_s1 == 10'd1) ? 2'd1 :
                         ((w4_pos_s1 >= 8'd30) && (w4_pos_s1 < 8'd158)) ? 2'd2 :
                         ((w4_pos_s1 >= 8'd12) && (w4_pos_s1 < 8'd176)) ? 2'd1 : 2'd0;
        end
    end

    wire        fx_wf_s1_en  = wf0_s1_en | wf1_s1_en | wf2_s1_en | wf3_s1_en | wf4_s1_en;
    wire [11:0] fx_wf_s1_rgb = wf0_s1_en ? wf0_s1_rgb : wf1_s1_en ? wf1_s1_rgb : wf2_s1_en ? wf2_s1_rgb : wf3_s1_en ? wf3_s1_rgb : wf4_s1_rgb;
    wire [1:0]  fx_wf_s1_alp = wf0_s1_en ? wf0_s1_alp : wf1_s1_en ? wf1_s1_alp : wf2_s1_en ? wf2_s1_alp : wf3_s1_en ? wf3_s1_alp : wf4_s1_alp;

    wire        fx_s1_merge_en  = in_glass_s1 && (fx_rnb2_en_s1 | fx_sn_en_s1 | fx_heat_en_s1 | fx_wf_s1_en | fx_hw_en_s1);
    wire [11:0] fx_s1_merge_rgb = fx_rnb2_en_s1 ? fx_rnb2_rgb_s1 :
                                  fx_sn_en_s1   ? fx_sn_rgb_s1   :
                                  fx_heat_en_s1 ? fx_heat_rgb_s1 :
                                  fx_wf_s1_en   ? fx_wf_s1_rgb   : fx_hw_rgb_s1;
    wire [1:0]  fx_s1_merge_alp = fx_rnb2_en_s1 ? fx_rnb2_alp_s1 :
                                  fx_sn_en_s1   ? fx_sn_alp_s1   :
                                  fx_heat_en_s1 ? fx_heat_alp_s1 :
                                  fx_wf_s1_en   ? fx_wf_s1_alp   : fx_hw_alp_s1;

    always @(posedge pix_clk) begin
        if (pix_rst) begin
            pa_addr_s1     <= 14'd0; pb_addr_s1     <= 14'd0;
            pa_type_s1     <= 3'd0;  pa_type_s2     <= 3'd0;
            pa_sub_s1      <= 4'd0;  pa_sub_s2      <= 4'd0;
            pa_wt_hub_s1   <= 1'b0;  pa_wt_hub_s2   <= 1'b0;
            pa_wt_spec_s1  <= 1'b0;  pa_wt_spec_s2  <= 1'b0;
            pb_type_s1     <= 2'd0;  pb_type_s2     <= 2'd0;
            pb_sub_s1      <= 3'd0;  pb_sub_s2      <= 3'd0;
            pb_meta_s1     <= 2'd0;  pb_meta_s2     <= 2'd0;
            tint_en_s1     <= 1'b0;  tint_en_s2     <= 1'b0;
            tint_rgb_s1    <= 12'h0; tint_rgb_s2    <= 12'h0;
            tint_alpha_s1  <= 2'd0;  tint_alpha_s2  <= 2'd0;
            beam_en_s1     <= 1'b0;  beam_en_s2     <= 1'b0;
            beam_rgb_s1    <= 12'h0; beam_rgb_s2    <= 12'h0;
            beam_alpha_s1  <= 2'd0;  beam_alpha_s2  <= 2'd0;
            in_glass_s1    <= 1'b0;  y_s1           <= 10'd0;
            w0_in_s1       <= 1'b0;  w1_in_s1       <= 1'b0; w2_in_s1 <= 1'b0; w3_in_s1 <= 1'b0; w4_in_s1 <= 1'b0;
            w0_yc_s1       <= 10'd0; w1_yc_s1       <= 10'd0; w2_yc_s1 <= 10'd0; w3_yc_s1 <= 10'd0; w4_yc_s1 <= 10'd0;
            w0_pos_s1      <= 8'd0;  w1_pos_s1      <= 8'd0; w2_pos_s1 <= 8'd0; w3_pos_s1 <= 8'd0; w4_pos_s1 <= 8'd0;
            fx_rnb2_en_s1  <= 1'b0;  fx_rnb2_rgb_s1 <= 12'h0; fx_rnb2_alp_s1 <= 2'd0;
            fx_sn_en_s1    <= 1'b0;  fx_sn_rgb_s1   <= 12'h0; fx_sn_alp_s1   <= 2'd0;
            fx_heat_en_s1  <= 1'b0;  fx_heat_rgb_s1 <= 12'h0; fx_heat_alp_s1 <= 2'd0;
            fx_hw_en_s1    <= 1'b0;  fx_hw_rgb_s1   <= 12'h0; fx_hw_alp_s1   <= 2'd0;
            fx_en_s2       <= 1'b0;  fx_rgb_s2      <= 12'h0; fx_alpha_s2    <= 2'd0;
            sun_in_s1      <= 1'b0;  sun_ray_hit_s1 <= 1'b0;
            sun_dx_s1      <= 7'd0;  sun_dy_s1      <= 7'd0;
            moon_in_s1     <= 1'b0;  moon_dx_s1     <= 8'sd0; moon_dy_s1     <= 8'sd0;
            star_hit_s1    <= 1'b0;  star_bright_s1 <= 1'b0;
            grade_mode_s1  <= 3'd0;  grade_mode_s2  <= 3'd0;
            cel_en_s2      <= 1'b0;  cel_rgb_s2     <= 12'h0; cel_alpha_s2   <= 2'd0;
            xy_lsb_s1      <= 2'd0;  xy_lsb_s2      <= 2'd0;
        end else begin
            pa_addr_s1     <= pa_addr_w;
            pb_addr_s1     <= pb_addr_w;
            pa_type_s1     <= pa_type_w;
            pa_sub_s1      <= pa_sub_w;
            pa_wt_hub_s1   <= pa_wt_hub_w;
            pa_wt_spec_s1  <= pa_wt_spec_w;
            pb_type_s1     <= pb_type_w;
            pb_sub_s1      <= pb_sub_w;
            pb_meta_s1     <= pb_meta_w;
            tint_en_s1     <= tint_en_w;
            tint_rgb_s1    <= tint_rgb_w;
            tint_alpha_s1  <= tint_alpha_w;
            beam_en_s1     <= beam_en_w;
            beam_rgb_s1    <= beam_rgb_w;
            beam_alpha_s1  <= beam_alpha_w;
            in_glass_s1    <= in_glass_w;
            y_s1           <= y;
            w0_in_s1       <= w0_in_w;  w1_in_s1  <= w1_in_w;  w2_in_s1  <= w2_in_w;  w3_in_s1  <= w3_in_w;  w4_in_s1  <= w4_in_w;
            w0_yc_s1       <= w0_yc_w;  w1_yc_s1  <= w1_yc_w;  w2_yc_s1  <= w2_yc_w;  w3_yc_s1  <= w3_yc_w;  w4_yc_s1  <= w4_yc_w;
            w0_pos_s1      <= w0_pos_w; w1_pos_s1 <= w1_pos_w; w2_pos_s1 <= w2_pos_w; w3_pos_s1 <= w3_pos_w; w4_pos_s1 <= w4_pos_w;
            fx_rnb2_en_s1  <= fx_rnb2_en;  fx_rnb2_rgb_s1 <= fx_rnb2_rgb; fx_rnb2_alp_s1 <= fx_rnb2_alpha;
            fx_sn_en_s1    <= fx_sn_act;   fx_sn_rgb_s1   <= fx_sn_rgb;   fx_sn_alp_s1   <= fx_sn_alpha;
            fx_heat_en_s1  <= fx_heat_en;  fx_heat_rgb_s1 <= fx_heat_rgb; fx_heat_alp_s1 <= fx_heat_alpha;
            fx_hw_en_s1    <= fx_hw_en;    fx_hw_rgb_s1   <= fx_hw_rgb;   fx_hw_alp_s1   <= fx_hw_alpha;
            sun_in_s1      <= sun_in_w;    sun_ray_hit_s1 <= sun_ray_hit_w;
            sun_dx_s1      <= sun_dx_w[6:0]; sun_dy_s1    <= sun_dy_w[6:0];
            moon_in_s1     <= moon_in_w;   moon_dx_s1     <= moon_dx_w;   moon_dy_s1     <= moon_dy_w;
            star_hit_s1    <= star_hit_w;  star_bright_s1 <= star_bright_w;
            grade_mode_s1  <= grade_mode_w;
            xy_lsb_s1      <= {y[0], x[0]};

            pa_type_s2     <= pa_type_s1;
            pa_sub_s2      <= pa_sub_s1;
            pa_wt_hub_s2   <= pa_wt_hub_s1;
            pa_wt_spec_s2  <= pa_wt_spec_s1;
            pb_type_s2     <= pb_type_s1;
            pb_sub_s2      <= pb_sub_s1;
            pb_meta_s2     <= pb_meta_s1;
            tint_en_s2     <= tint_en_s1;
            tint_rgb_s2    <= tint_rgb_s1;
            tint_alpha_s2  <= tint_alpha_s1;
            beam_en_s2     <= beam_en_s1;
            beam_rgb_s2    <= beam_rgb_s1;
            beam_alpha_s2  <= beam_alpha_s1;
            fx_en_s2       <= fx_s1_merge_en;
            fx_rgb_s2      <= fx_s1_merge_rgb;
            fx_alpha_s2    <= fx_s1_merge_alp;
            grade_mode_s2  <= grade_mode_s1;
            cel_en_s2      <= cel_s1_en;
            cel_rgb_s2     <= cel_s1_rgb;
            cel_alpha_s2   <= cel_s1_alp;
            xy_lsb_s2      <= xy_lsb_s1;
        end
    end

    wire [31:0] data_a_s2, data_b_s2;

    vga_sprite_atlas u_sprite_atlas (
        .pix_clk (pix_clk),
        .addr_a  (pa_addr_s1),
        .addr_b  (pb_addr_s1),
        .data_a  (data_a_s2),
        .data_b  (data_b_s2)
    );

    // ========================================================================
    // 6. Stage 2 调色板解码与单级透明合成（仅 1 次 blend_rgb，收紧 74.25 MHz 时序）
    // ========================================================================
    wire [3:0] pix_a4_s2 = data_a_s2[{pa_sub_s2[2:0], 2'b00} +: 4];
    wire [1:0] pix_a2_s2 = data_a_s2[{pa_sub_s2, 1'b0} +: 2];
    wire [3:0] pix_b4_s2 = data_b_s2[{pb_sub_s2, 2'b00} +: 4];

    wire       bayer_s2_half = xy_lsb_s2[1] ^ xy_lsb_s2[0];
    wire       bayer_s2_qtr  = (xy_lsb_s2 == 2'b00);

    // 云朵气候动态重着色
    wire [11:0] cl_hi_c = is_b1_wet ? 12'h467 :
                          t_high_r  ? 12'hF84 :
                          is_b1_ngt ? 12'h235 :
                          is_b1_cld ? 12'hEFF : 12'hFFF;
    wire [11:0] cl_md_c = is_b1_wet ? 12'h345 :
                          t_high_r  ? 12'hB41 :
                          is_b1_ngt ? 12'h124 :
                          is_b1_cld ? 12'hBCE : 12'hCEF;

    // Port A 精灵解码（含高清柔光圆日 PA_SUN）
    reg        pa_hit_s2;
    reg [11:0] pa_rgb_s2;
    reg [1:0]  pa_alpha_s2;

    always @(*) begin
        pa_hit_s2   = 1'b0;
        pa_rgb_s2   = 12'h000;
        pa_alpha_s2 = 2'd3;
        case (pa_type_s2)
            PA_CLOUD: begin
                if (pix_a4_s2 != 4'd0) begin
                    pa_hit_s2 = 1'b1;
                    case (pix_a4_s2)
                        4'd1:    begin pa_rgb_s2 = cl_md_c; pa_alpha_s2 = 2'd1; end
                        4'd2:    begin pa_rgb_s2 = cl_md_c; pa_alpha_s2 = 2'd3; end
                        default: begin pa_rgb_s2 = cl_hi_c; pa_alpha_s2 = 2'd3; end
                    endcase
                end
            end

            PA_TURBINE: begin
                if (pa_wt_hub_s2) begin
                    pa_hit_s2   = 1'b1;
                    pa_rgb_s2   = pa_wt_spec_s2 ? 12'hEFF : (fan_on ? 12'h3BF : 12'h3D9);
                    pa_alpha_s2 = 2'd3;
                end else if (pix_a2_s2 != 2'd0) begin
                    pa_hit_s2 = 1'b1;
                    case (pix_a2_s2)
                        2'd1:    begin pa_rgb_s2 = is_b1_ngt ? 12'h678 : 12'hDEF; pa_alpha_s2 = 2'd1; end
                        2'd2:    begin pa_rgb_s2 = is_b1_ngt ? 12'h789 : 12'hBCD; pa_alpha_s2 = 2'd3; end
                        default: begin pa_rgb_s2 = is_b1_ngt ? 12'hCDE : 12'hFFF; pa_alpha_s2 = 2'd3; end
                    endcase
                end
            end

            PA_BOAT: begin
                if (pix_a4_s2 != 4'd0) begin
                    pa_hit_s2   = 1'b1;
                    pa_alpha_s2 = 2'd3;
                    case (pix_a4_s2)
                        4'd1:    pa_rgb_s2 = 12'h321;
                        4'd2:    pa_rgb_s2 = 12'h531;
                        4'd3:    pa_rgb_s2 = 12'h742;
                        4'd4:    pa_rgb_s2 = 12'hA63;
                        4'd5:    pa_rgb_s2 = 12'hC85;
                        4'd6:    pa_rgb_s2 = 12'h9AB;
                        4'd7:    pa_rgb_s2 = 12'hDDE;
                        4'd8:    pa_rgb_s2 = is_b1_ngt ? 12'h789 : 12'hBCD;
                        4'd9:    pa_rgb_s2 = is_b1_ngt ? 12'h9AB : 12'hDEF;
                        4'd10:   pa_rgb_s2 = is_b1_ngt ? 12'hBCD : 12'hFFF;
                        4'd11:   pa_rgb_s2 = 12'hE32;
                        default: pa_rgb_s2 = 12'hFA4;
                    endcase
                end
            end

            PA_FISH0: begin
                if (pix_a4_s2 != 4'd0) begin
                    pa_hit_s2   = 1'b1;
                    pa_alpha_s2 = 2'd2;
                    case (pix_a4_s2)
                        4'd1:    pa_rgb_s2 = 12'h012;
                        4'd2:    pa_rgb_s2 = 12'h930;
                        4'd3:    pa_rgb_s2 = 12'hF82;
                        4'd4:    pa_rgb_s2 = 12'hFC6;
                        4'd5:    pa_rgb_s2 = 12'hFFF;
                        default: pa_rgb_s2 = 12'hCEF;
                    endcase
                end
            end

            PA_FISH1: begin
                if (pix_a4_s2 != 4'd0) begin
                    pa_hit_s2   = 1'b1;
                    pa_alpha_s2 = 2'd2;
                    case (pix_a4_s2)
                        4'd1:    pa_rgb_s2 = 12'h012;
                        4'd2:    pa_rgb_s2 = 12'h169;
                        4'd3:    pa_rgb_s2 = 12'h3CE;
                        4'd4:    pa_rgb_s2 = 12'h8FF;
                        4'd5:    pa_rgb_s2 = 12'hFD3;
                        default: pa_rgb_s2 = 12'hFFA;
                    endcase
                end
            end

            PA_FISH2: begin
                if (pix_a4_s2 != 4'd0) begin
                    pa_hit_s2   = 1'b1;
                    pa_alpha_s2 = 2'd2;
                    case (pix_a4_s2)
                        4'd1:    pa_rgb_s2 = 12'h012;
                        4'd2:    pa_rgb_s2 = 12'hA25;
                        4'd3:    pa_rgb_s2 = 12'hF59;
                        4'd4:    pa_rgb_s2 = 12'hFBD;
                        4'd5:    pa_rgb_s2 = 12'hFE5;
                        default: pa_rgb_s2 = 12'hFFF;
                    endcase
                end
            end

            default: ;
        endcase
    end

    // Port B 精灵解码（高斯加湿水雾 / 海鸥 / 萤火虫孢子光尘）
    reg        pb_hit_s2;
    reg [11:0] pb_rgb_s2;
    reg [1:0]  pb_alpha_s2;
    wire [11:0] glow_col_s2 = home_box_id
                              ? (is_b2_ngt ? (pb_meta_s2[0] ? 12'h4FF : 12'hDF5) :
                                 led_on    ? 12'hFBF : (b2_beam_hi_r ? 12'hFFA : 12'hCF8))
                              : 12'hDF5;

    always @(*) begin
        pb_hit_s2   = 1'b0;
        pb_rgb_s2   = 12'h000;
        pb_alpha_s2 = 2'd3;
        case (pb_type_s2)
            PB_MIST: begin
                // 32x32 高斯水雾：随年龄平滑消散 + Bayer 抖动羽化
                if (pix_b4_s2 != 4'd0) begin
                    pb_rgb_s2 = 12'hDFF;
                    case (pb_meta_s2)
                        2'd0: begin // 刚离喷嘴：浓雾
                            pb_hit_s2   = (pix_b4_s2 >= 4'd2) || bayer_s2_half;
                            pb_alpha_s2 = (pix_b4_s2 >= 4'd4) ? 2'd2 :
                                          (pix_b4_s2 == 4'd3) ? 2'd1 : 2'd0;
                        end
                        2'd1: begin // 中段扩散：柔雾
                            pb_hit_s2   = (pix_b4_s2 >= 4'd3) || ((pix_b4_s2 == 4'd2) && bayer_s2_half);
                            pb_alpha_s2 = (pix_b4_s2 >= 4'd4) ? 2'd1 : 2'd0;
                        end
                        2'd2: begin // 远段氤氲：薄雾
                            pb_hit_s2   = (pix_b4_s2 >= 4'd4) || ((pix_b4_s2 == 4'd3) && bayer_s2_half);
                            pb_alpha_s2 = 2'd0;
                        end
                        default: begin // 尾声轻纱淡出
                            pb_hit_s2   = (pix_b4_s2 >= 4'd4) && bayer_s2_half;
                            pb_alpha_s2 = 2'd0;
                        end
                    endcase
                end
            end

            PB_BIRD: begin
                if (pix_b4_s2 != 4'd0) begin
                    pb_hit_s2 = 1'b1;
                    case (pix_b4_s2)
                        4'd1:    begin pb_rgb_s2 = 12'h235; pb_alpha_s2 = 2'd1; end
                        4'd2:    begin pb_rgb_s2 = 12'h124; pb_alpha_s2 = 2'd3; end
                        4'd3:    begin pb_rgb_s2 = 12'h468; pb_alpha_s2 = 2'd3; end
                        default: begin pb_rgb_s2 = 12'hEFF; pb_alpha_s2 = 2'd3; end
                    endcase
                end
            end

            PB_GLOW: begin
                if (pix_b4_s2 != 4'd0) begin
                    pb_hit_s2 = 1'b1;
                    if (home_box_id && !is_b2_ngt && !led_on) begin
                        // BOX-02 日间阳光浮尘：更轻盈柔和，高光照时闪亮
                        pb_hit_s2   = (pix_b4_s2 >= 4'd2) || (b2_beam_hi_r && bayer_s2_half);
                        pb_rgb_s2   = (pix_b4_s2 >= 4'd4) ? 12'hFFF : glow_col_s2;
                        pb_alpha_s2 = (pix_b4_s2 >= 4'd4 && b2_beam_hi_r) ? 2'd2 :
                                      (pix_b4_s2 >= 4'd3) ? 2'd1 : 2'd0;
                    end else begin
                        case (pix_b4_s2)
                            4'd1:    begin pb_rgb_s2 = glow_col_s2; pb_alpha_s2 = 2'd0; end
                            4'd2:    begin pb_rgb_s2 = glow_col_s2; pb_alpha_s2 = pb_meta_s2[1] ? 2'd1 : 2'd0; end
                            4'd3:    begin pb_rgb_s2 = glow_col_s2; pb_alpha_s2 = pb_meta_s2[1] ? 2'd3 : 2'd1; end
                            default: begin pb_rgb_s2 = pb_meta_s2[1] ? 12'hFFF : glow_col_s2; pb_alpha_s2 = 2'd3; end
                        endcase
                    end
                end
            end

            default: ;
        endcase
    end

    // 2D 烟雾元胞机（Stage 2）平滑 Bayer 羽化解码
    reg        smk_hit_s2;
    reg [1:0]  smk_alpha_s2;
    wire [11:0] smk_rgb_s2 = is_b1_ngt ? 12'h89B : (is_b1_wet ? 12'h9AB : 12'hEFF);

    always @(*) begin
        smk_hit_s2   = 1'b0;
        smk_alpha_s2 = 2'd0;
        if (smoke_in_s2 && (smoke_val_s2 >= 4'd2)) begin
            if (smoke_val_s2 >= 4'd11) begin
                smk_hit_s2   = 1'b1;
                smk_alpha_s2 = 2'd2; // 75% 烟囱口浓烟
            end else if (smoke_val_s2 >= 4'd7) begin
                smk_hit_s2   = 1'b1;
                smk_alpha_s2 = 2'd1; // 50% 上升烟柱
            end else if (smoke_val_s2 >= 4'd4) begin
                smk_hit_s2   = 1'b1;
                smk_alpha_s2 = 2'd0; // 25% 扩散薄烟
            end else if (bayer_s2_half) begin
                smk_hit_s2   = 1'b1;
                smk_alpha_s2 = 2'd0; // 12.5% 边缘羽化轻烟
            end
        end
    end

    // 实时大气调光（暗夜压暗/黄昏/湿冷/湿热/强光）+ 方案 A 蓬松云朵自然遮挡（零矩形色块、零边缘蓝晕）
    wire [11:0] graded_ddr_s2 = grade_rgb(ddr_rgb_s2, grade_mode_s2, t_high_r);
    wire        pa_is_cl_fringe = (pa_type_s2 == PA_CLOUD) && (pix_a4_s2 == 4'd1);
    wire        pa_solid_s2     = pa_hit_s2 && !pa_is_cl_fringe;
    wire        pa_fringe_s2    = pa_hit_s2 &&  pa_is_cl_fringe;

    // 单级优先级合成：FX > 烟雾 CA > Port B > Port A 实心云/风电/船/鱼 > 独立天体(太阳/月亮/星空) > 云柔边 > 灯塔 > 柔光/水线
    wire        win_hit_s2   = fx_en_s2 | smk_hit_s2 | pb_hit_s2 | pa_solid_s2 | cel_en_s2 | pa_fringe_s2 | beam_en_s2 | tint_en_s2;
    wire [11:0] win_rgb_s2   = fx_en_s2     ? fx_rgb_s2   :
                               smk_hit_s2   ? smk_rgb_s2  :
                               pb_hit_s2    ? pb_rgb_s2   :
                               pa_solid_s2  ? pa_rgb_s2   :
                               cel_en_s2    ? cel_rgb_s2  :
                               pa_fringe_s2 ? pa_rgb_s2   :
                               beam_en_s2   ? beam_rgb_s2 : tint_rgb_s2;
    wire [1:0]  win_alpha_s2 = fx_en_s2     ? fx_alpha_s2   :
                               smk_hit_s2   ? smk_alpha_s2  :
                               pb_hit_s2    ? pb_alpha_s2   :
                               pa_solid_s2  ? pa_alpha_s2   :
                               cel_en_s2    ? cel_alpha_s2  :
                               pa_fringe_s2 ? pa_alpha_s2   :
                               beam_en_s2   ? beam_alpha_s2 : tint_alpha_s2;

    assign ppu_comp_s2 = win_hit_s2 ? blend_rgb(graded_ddr_s2, win_rgb_s2, win_alpha_s2) : graded_ddr_s2;

endmodule

`default_nettype wire

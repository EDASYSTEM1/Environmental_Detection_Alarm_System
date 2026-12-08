// ============================================================================
//  modules/m_led/rtl/ws2812_drv.v —— WS2812B 灯带驱动
//
//  两种模式（参数 DEMO_RAINBOW 选择）：
//    DEMO_RAINBOW = 0：光照反相调光（正式功能）
//      br = (LUX_BRIGHT - lux_c) * 255 / (LUX_BRIGHT - LUX_DARK)
//      lux ≤ LUX_DARK(48)   → br = 255（全亮）
//      lux ≥ LUX_BRIGHT(560) → br = 0  （全灭）
//      中间线性过渡；R = G = B = br，纯白光，亮度随环境光反相变化。
//    DEMO_RAINBOW = 1：彩灯自检（调试用，不看光照）
//      25 颗灯按 8 色轮转（红/橙/黄/绿/青/蓝/紫/白），
//      每颗灯的色相 = (秒计数 + 灯序号) % 8，1 秒转一格，整条呈彩带流动；
//      亮度固定满档，用来验证灯珠、数据链和 G/R/B 三个颜色通道。
//
//  接线（模块 B 接口协议的扩展，不改任何已有信号语义）：
//    WS2812_DIN 接 Pmod JD 第 4 脚（JD[4] = G3，bank 35，LVCMOS33）；
//    灯带外部 5V 供电（WS2812B VDD 3.5–5.3V，3.3V 可能点不亮），
//    GND 与 Pmod GND（JD 第 5/11 脚）共地；DIN 串 330Ω。
//    3.3V 逻辑对 5V 灯带 VIH≈3.5V 偏临界，必要时加 74HCT125/245 电平转换。
//
//  帧格式：每颗灯 24 bit，GRB 顺序，高位先发；帧尾低电平 ≥280 µs 锁存。
//    时序（CLK_HZ = 100 MHz 时）：T0H = 40 拍(0.4 µs)、T1H = 80 拍(0.8 µs)、
//    每 bit 周期 125 拍(1.25 µs)、复位 28000 拍(280 µs)。
//    参数按 CLK_HZ 自动换算；仿真里把 CLK_HZ 调小（比如 1000）即可加速。
//
//  说明：N_LED 是"要发多少颗灯的数据"。比灯带实际灯珠多没关系（多余数据从
//    DOUT 溢出被丢弃），比实际少则后面几颗不亮。默认 25（5×5 矩阵 25 颗）。
// ============================================================================
`default_nettype none

module ws2812_drv #(
    parameter integer CLK_HZ     = 100_000_000,  // 100 MHz
    parameter integer N_LED      = 16,            // 发多少颗灯的数据（N_LED × 24 bit）
    parameter integer LUX_DARK   = 48,            // lux ≤ 该值 → 灯全亮
    parameter integer LUX_BRIGHT = 560,           // lux ≥ 该值 → 灯全灭
    parameter integer DEMO_RAINBOW = 0,           // 0 = 光照调光，1 = 彩灯，2 = 全白满亮
    parameter integer BR_MAX     = 96,            // 最大亮度（0..255）：限流防掉压闪烁，255=全亮
    parameter integer BR_DEADBAND = 8             // 亮度死区：lux 换算变化小于该值不刷新，防闪
) (
    input  wire        clk,
    input  wire        rst,          // 高有效，同工程其它模块
    input  wire        tick,         // 1 Hz 刷新节拍（tick_1hz）
    input  wire [15:0] lux,          // 来自 sensor_snapshot 的光照快照（1 lux）
    output reg         dout          // WS2812B DIN
);

    // ---- 光照 → 亮度（span = LUX_BRIGHT - LUX_DARK 必须是 512 = 2^9）----
    wire [15:0] lux_c = (lux < LUX_DARK)   ? LUX_DARK[15:0]   :
                        (lux > LUX_BRIGHT) ? LUX_BRIGHT[15:0] : lux;
    wire [17:0] br_span = LUX_BRIGHT[17:0] - lux_c;   // 0 .. 512
    wire [17:0] br_num  = br_span * 18'd255;          // 0 .. 130560（18 bit 内）
    wire [8:0]  br      = br_num[17:9];               // ÷512 → 0 .. 255

    // ---- 限流 + 死区 ----
    // 25 颗全白 255 ≈ 1.5 A，细杜邦线/小电源会掉压到 3.5 V 以下，WS2812 掉电复位 → 整条闪。
    // BR_MAX 降低峰值电流；BR_DEADBAND 抑制 lux 抖动导致的每秒明暗跳变。
    // 关键：把「限幅+死区」放到乘法结果寄存后的下一拍做，否则乘法后面再串
    //       比较器/加法器，100 MHz 下 WNS 会从 +0.96 ns 掉到 -1.0 ns。
    reg  [8:0]  br_q;          // tick 时锁存的亮度（乘法结果）
    reg         load_pend;     // tick 后一拍：启动新帧
    wire [8:0]  br_lim  = (br_q > BR_MAX) ? BR_MAX[8:0] : br_q;
    wire [8:0]  lvl_cur = {1'b0, level};
    wire [8:0]  lvl_new = ((br_lim > lvl_cur + 9'd8) || (lvl_cur > br_lim + 9'd8))
                          ? br_lim : lvl_cur;

    // ---- 单总线时序常数（拍数；至少 1 拍，避免小 CLK_HZ 运行时除成 0）----
    localparam integer T0H  = (CLK_HZ / 2_500_000) > 0 ? (CLK_HZ / 2_500_000) : 1;
    localparam integer T1H  = (CLK_HZ / 1_250_000) > 0 ? (CLK_HZ / 1_250_000) : 1;
    // bit 周期必须比高电平长，否则低电平会下溢
    localparam integer TBIT = (CLK_HZ /   800_000) > T1H ? (CLK_HZ / 800_000) : (T1H + 1);
    localparam integer TRST = ((CLK_HZ / 1_000) * 280 / 1_000) > 0
                              ? ((CLK_HZ / 1_000) * 280 / 1_000) : 1;

    // ---- 8 色轮：《红 橙 黄 绿 青 蓝 紫 白》----
    function [23:0] pal;
        input [2:0] i;
        begin
            case (i)
                3'd0: pal = 24'hFF0000;   // 红
                3'd1: pal = 24'hFF8000;   // 橙
                3'd2: pal = 24'hFFFF00;   // 黄
                3'd3: pal = 24'h00FF00;   // 绿
                3'd4: pal = 24'h00FFFF;   // 青
                3'd5: pal = 24'h0000FF;   // 蓝
                3'd6: pal = 24'hFF00FF;   // 紫
                default: pal = 24'hFFFFFF; // 白
            endcase
        end
    endfunction

    localparam [1:0] S_IDLE = 2'd0,
                     S_HI   = 2'd1,
                     S_LO   = 2'd2,
                     S_RST  = 2'd3;

    reg [1:0]  state;
    reg [4:0]  bpos;          // 当前灯珠内的 bit 序号 0..23
    reg [4:0]  lidx;          // 当前灯珠序号 0..N_LED-1
    reg [15:0] wait_cnt;
    reg [7:0]  level;         // 本帧亮度（tick 时锁存 lux 换算结果）
    reg [7:0]  sec;           // 1 Hz 秒计数（彩灯色相）
    reg        cur_bit_r;     // 当前正在发送的 bit 值

    // ---- 当前 bit 的颜色/值 ----
    // bit 顺序 GRB：bpos[4:3] = 0 绿、1 红、2 蓝；bpos[2:0] = 该通道内第几位
    wire [2:0]  pal_idx   = (sec[2:0] + lidx[2:0]) & 3'd7;
    wire [23:0] demo_col  = (DEMO_RAINBOW == 2) ? 24'hFFFFFF : pal(pal_idx);
    wire [4:0]  comp      = bpos[4:3];
    wire [4:0]  bitn      = bpos[2:0];
    wire        demo_b    = demo_col[23 - comp * 8 - bitn];
    // 帧首 bit 用 lvl_new[7]（level 在同一拍才锁存，不能拿旧值算首 bit 时序）
    wire        start_b   = DEMO_RAINBOW ? demo_b : lvl_new[7];

    // ---- 下一位（先算好，S_LO 末拍直接装载）----
    wire [4:0]  nxt_bpos  = (bpos == 5'd23) ? 5'd0 : (bpos + 5'd1);
    wire [4:0]  nxt_lidx  = (bpos == 5'd23) ? (lidx + 5'd1) : lidx;
    wire [2:0]  nxt_pidx  = (sec[2:0] + nxt_lidx[2:0]) & 3'd7;
    wire [23:0] nxt_col   = (DEMO_RAINBOW == 2) ? 24'hFFFFFF : pal(nxt_pidx);
    wire        nxt_demo  = nxt_col[23 - nxt_bpos[4:3] * 8 - nxt_bpos[2:0]];
    wire        nxt_b     = DEMO_RAINBOW ? nxt_demo : level[7 - nxt_bpos[2:0]];

    // 当前灯珠是否已是最后一颗、且是最后一位
    wire        frame_end = (lidx == N_LED - 1) && (bpos == 5'd23);

    always @(posedge clk) begin
        if (rst) begin
            state    <= S_IDLE;
            dout     <= 1'b0;
            bpos     <= 5'd0;
            lidx     <= 5'd0;
            wait_cnt <= 16'd0;
            level    <= 8'd0;
            sec      <= 8'd0;
            cur_bit_r <= 1'b0;
            br_q      <= 9'd0;
            load_pend <= 1'b0;
        end else begin
            // tick 时只做乘法寄存（路径短）；下一拍做限幅+死区并启动新帧
            if (tick) begin
                sec       <= sec + 8'd1;
                br_q      <= br;
                load_pend <= 1'b1;
            end else begin
                load_pend <= 1'b0;
            end

            case (state)
                // 空转：总线保持低电平，等 1 Hz 刷新节拍
                S_IDLE: begin
                    dout <= 1'b0;
                    if (load_pend) begin
                        level     <= lvl_new[7:0];
                        bpos      <= 5'd0;
                        lidx      <= 5'd0;
                        cur_bit_r <= start_b;
                        dout      <= 1'b1;                      // 第一位高电平开始
                        wait_cnt  <= (start_b ? T1H : T0H) - 1;
                        state     <= S_HI;
                    end
                end

                // 高电平段（0 码短、1 码长）
                S_HI: begin
                    if (wait_cnt == 16'd0) begin
                        dout     <= 1'b0;
                        wait_cnt <= TBIT - (cur_bit_r ? T1H : T0H) - 1;  // 低电平补足周期
                        state    <= S_LO;
                    end else begin
                        wait_cnt <= wait_cnt - 16'd1;
                    end
                end

                // 低电平段（补足 1.25 µs）；结束后发下一位，最后一位后进入复位
                S_LO: begin
                    if (wait_cnt == 16'd0) begin
                        if (frame_end) begin
                            dout     <= 1'b0;
                            wait_cnt <= TRST - 1;
                            state    <= S_RST;
                        end else begin
                            bpos      <= nxt_bpos;
                            lidx      <= nxt_lidx;
                            cur_bit_r <= nxt_b;
                            dout      <= 1'b1;
                            wait_cnt  <= (nxt_b ? T1H : T0H) - 1;
                            state     <= S_HI;
                        end
                    end else begin
                        wait_cnt <= wait_cnt - 16'd1;
                    end
                end

                // 帧尾复位：低电平 ≥280 µs，锁存新数据
                S_RST: begin
                    dout <= 1'b0;
                    if (wait_cnt == 16'd0) begin
                        state <= S_IDLE;
                    end else begin
                        wait_cnt <= wait_cnt - 16'd1;
                    end
                end

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule

`default_nettype wire

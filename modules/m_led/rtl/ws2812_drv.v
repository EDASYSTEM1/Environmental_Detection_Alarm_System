// ============================================================================
//  modules/m_led/rtl/ws2812_drv.v —— WS2812B 灯带调光驱动（光照反相调光）
//
//  接线（模块 B 接口协议的扩展，不改任何已有信号语义）：
//    WS2812_DIN 接 Pmod JD 第 4 脚（JD[4] = G3，bank 35，LVCMOS33）；
//    灯带外部 5V 供电，GND 与 Pmod GND（JD 第 5/11 脚）共地；DIN 串 330Ω。
//    3.3V 逻辑对 5V 灯带 VIH≈3.5V 偏临界，必要时加 74HCT125/245 电平转换。
//
//  调光逻辑（用户需求：光照参数低 → 灯更亮；光照参数高 → 灯更暗）：
//    br = (LUX_BRIGHT - lux_c) * 255 / (LUX_BRIGHT - LUX_DARK)
//    lux_c 先把 lux 夹在 [LUX_DARK, LUX_BRIGHT] 之间：
//      lux ≤ LUX_DARK   (48 lux)  → br = 255（全亮）
//      lux ≥ LUX_BRIGHT (560 lux) → br = 0  （全灭 / 只发黑帧）
//      中间线性过渡，lux 每变 2 lux 亮度约变 1 级
//    span = LUX_BRIGHT - LUX_DARK = 512 = 2^9，所以实现里只做移位，不做除法。
//
//  帧格式：每颗灯 24 bit，GRB 顺序，高位先发；本设计 R = G = B = br，
//    所以 24 bit 字就是 {br, br, br}，bit 值 = level[7 - (bit_idx % 8)]。
//    每个 tick（1 Hz，接 tick_1hz）按当前 lux 快照刷一整帧。
//
//  时序（CLK_HZ = 100 MHz 时）：T0H = 40 拍(0.4 µs)、T1H = 80 拍(0.8 µs)、
//    每 bit 周期 125 拍(1.25 µs)、帧尾复位低电平 28000 拍(280 µs)。
//    参数按 CLK_HZ 自动换算；仿真里把 CLK_HZ 调小（比如 1000）即可加速。
//
//  说明：N_LED 是"要发多少颗灯的数据"。比灯带实际灯珠多没关系（多余数据从
//    DOUT 溢出被丢弃），比实际少则后面几颗不亮。默认 16，8 颗灯带直接可用。
// ============================================================================
`default_nettype none

module ws2812_drv #(
    parameter integer CLK_HZ     = 100_000_000,  // 100 MHz
    parameter integer N_LED      = 16,            // 发多少颗灯的数据（16 × 24 bit）
    parameter integer LUX_DARK   = 48,            // lux ≤ 该值 → 灯全亮
    parameter integer LUX_BRIGHT = 560            // lux ≥ 该值 → 灯全灭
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

    // ---- 单总线时序常数（拍数；至少 1 拍，避免小 CLK_HZ 运行时除成 0）----
    localparam integer T0H  = (CLK_HZ / 2_500_000) > 0 ? (CLK_HZ / 2_500_000) : 1;
    localparam integer T1H  = (CLK_HZ / 1_250_000) > 0 ? (CLK_HZ / 1_250_000) : 1;
    // bit 周期必须比高电平长，否则低电平会下溢
    localparam integer TBIT = (CLK_HZ /   800_000) > T1H ? (CLK_HZ / 800_000) : (T1H + 1);
    localparam integer TRST = ((CLK_HZ / 1_000) * 280 / 1_000) > 0
                              ? ((CLK_HZ / 1_000) * 280 / 1_000) : 1;

    localparam integer NBITS = N_LED * 24;

    localparam [1:0] S_IDLE = 2'd0,
                     S_HI   = 2'd1,
                     S_LO   = 2'd2,
                     S_RST  = 2'd3;

    reg [1:0]  state;
    reg [8:0]  bit_idx;      // 0 .. NBITS-1
    reg [15:0] wait_cnt;
    reg [7:0]  level;        // 本帧亮度（tick 时锁存 lux 换算结果）

    wire [2:0] cur_phase = bit_idx[2:0];
    wire       cur_bit   = level[7 - cur_phase];      // 当前位（bit_idx 从 0 起，先发 G 的最高位）
    wire [8:0] nxt_idx   = bit_idx + 9'd1;
    wire [2:0] nxt_phase = nxt_idx[2:0];
    wire       nxt_bit   = level[7 - nxt_phase];      // 下一位

    always @(posedge clk) begin
        if (rst) begin
            state    <= S_IDLE;
            dout     <= 1'b0;
            bit_idx  <= 9'd0;
            wait_cnt <= 16'd0;
            level    <= 8'd0;
        end else begin
            case (state)
                // 空转：总线保持低电平，等 1 Hz 刷新节拍
                S_IDLE: begin
                    dout <= 1'b0;
                    if (tick) begin
                        level    <= br;
                        bit_idx  <= 9'd0;
                        dout     <= 1'b1;                       // 第一位高电平开始
                        wait_cnt <= (br[7] ? T1H : T0H) - 1;
                        state    <= S_HI;
                    end
                end

                // 高电平段（0 码短、1 码长）
                S_HI: begin
                    if (wait_cnt == 16'd0) begin
                        dout     <= 1'b0;
                        wait_cnt <= TBIT - (cur_bit ? T1H : T0H) - 1;  // 低电平补足周期
                        state    <= S_LO;
                    end else begin
                        wait_cnt <= wait_cnt - 16'd1;
                    end
                end

                // 低电平段（补足 1.25 µs）；结束后发下一位，最后一位后进入复位
                S_LO: begin
                    if (wait_cnt == 16'd0) begin
                        if (bit_idx == NBITS - 1) begin
                            dout     <= 1'b0;
                            wait_cnt <= TRST - 1;
                            state    <= S_RST;
                        end else begin
                            bit_idx  <= nxt_idx;
                            dout     <= 1'b1;
                            wait_cnt <= (nxt_bit ? T1H : T0H) - 1;
                            state    <= S_HI;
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

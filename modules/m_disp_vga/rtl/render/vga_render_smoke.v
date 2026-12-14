// ============================================================================
//  modules/m_disp_vga/rtl/render/vga_render_smoke.v
//  64x64 2D 轻量炊烟平流-扩散元胞自动机（1 x RAMB18E1 = 0.5 块 36Kb BRAM）
//
//  架构（严格对齐 vga_render_home_scene Stage 2，零乘法器、零除法）：
//    - 拉取式平流 + 水平扩散（Pull Advection-Diffusion）：
//      场消隐期每 2 帧按 row=0..62 从 row+1 逆风向拉取并与左邻 prev_dout 融合扩散，
//      每格仅写一次、零覆写空洞，呈现自然膨胀、随风弯曲、永不重复的真实流体炊烟。
//    - 视口：烟囱口上方 128x128 px (x = 464..591, y = island_top-216 .. island_top-89)，
//            2x2 像素映射（纯位移 dx[6:1], dy[6:1]），输出 Stage 2 对齐 4-bit 浓度。
// ============================================================================
`default_nettype none

module vga_render_smoke (
    input  wire        pix_clk,
    input  wire        pix_rst,
    input  wire [10:0] x,
    input  wire [9:0]  y,
    input  wire        frame_start,
    input  wire [9:0]  island_top,
    input  wire        smoke_active,
    input  wire        is_windy,
    output reg         smoke_in_s2,
    output wire [3:0]  smoke_val_s2
);

    // 64 x 64 x 4-bit 单口块 RAM（Vivado 自动推断为 1 x RAMB18E1）
    (* ram_style = "block" *) reg [3:0] smoke_mem [0:4095];

    // 16-bit LFSR（多项式 0xB400）
    reg [15:0] lfsr;
    wire       lfsr_bit = lfsr[0] ^ lfsr[2] ^ lfsr[3] ^ lfsr[5];

    // 场消隐更新状态机
    localparam [2:0] ST_IDLE   = 3'd0,
                     ST_CLEAR  = 3'd1,
                     ST_WARM   = 3'd2,
                     ST_SEED   = 3'd3,
                     ST_READ   = 3'd4,
                     ST_WRITE  = 3'd5;

    reg [2:0]  st;
    reg        active_prev;
    reg        frame_div;
    reg [5:0]  sway_tick;
    reg [11:0] fsm_cnt;
    reg [5:0]  fsm_row;       // 0..62 (读 row+1 写 row)
    reg [5:0]  fsm_col;       // 0..63
    reg [3:0]  prev_dout;     // 上一列采样值，用于平滑水平扩散

    // Stage 0 扫描坐标 -> Stage 1 RAM 地址 -> Stage 2 ram_dout 同步输出
    wire [9:0]  smk_bot   = island_top - 10'd88;
    wire [9:0]  smk_top   = island_top - 10'd216;
    wire        in_smk_w  = smoke_active && (x >= 11'd464) && (x < 11'd592) &&
                            (y >= smk_top) && (y < smk_bot);
    wire [6:0]  dx_w      = x - 11'd464;
    wire [6:0]  dy_w      = y - smk_top;

    reg         in_smk_s1;
    reg  [11:0] scan_addr_s1;
    reg  [3:0]  ram_dout;
    wire        fsm_busy  = (st != ST_IDLE);

    assign smoke_val_s2 = ram_dout;

    // 首次启用预热初始弯曲烟柱（避免第 1 帧空烟囱）
    wire [5:0]  w_row     = fsm_cnt[11:6];
    wire [5:0]  w_col     = fsm_cnt[5:0];
    wire [5:0]  w_h       = 6'd63 - w_row;
    wire [5:0]  w_cx      = 6'd10 + {2'd0, w_h[5:2]} + (w_row[4] ? 6'd1 : 6'd0);
    wire [5:0]  w_dc      = (w_col >= w_cx) ? (w_col - w_cx) : (w_cx - w_col);
    wire [3:0]  w_rad     = 4'd2 + {2'd0, w_h[5:4]};
    wire [4:0]  w_sub     = {2'd0, w_h[5:3]} + {3'd0, w_dc[1:0]};
    wire [3:0]  w_base    = (5'd15 > w_sub) ? (4'd15 - w_sub[3:0]) : 4'd0;
    wire [3:0]  warm_val  = ((w_h < 6'd44) && ({2'd0, w_dc} <= {4'd0, w_rad}) && (w_base > 4'd2))
                            ? w_base : 4'd0;

    // 烟囱口注入（row=63, col=8..13 脉动柔和注烟）
    wire        in_mouth  = (fsm_col >= 6'd8) && (fsm_col <= 6'd13);
    wire        in_core   = (fsm_col >= 6'd9) && (fsm_col <= 6'd12);
    wire        puff_hi   = sway_tick[2];
    wire [3:0]  seed_val  = in_core  ? (puff_hi ? (4'd13 + {2'd0, lfsr[1:0]}) : (4'd11 + {2'd0, lfsr[1:0]})) :
                            in_mouth ? (4'd8 + {2'd0, lfsr[2:1]}) : 4'd0;

    // 逆风向拉取源列 src_col（向右吹风 => 从左侧 fsm_col-1/-2 拉取）
    wire [2:0]  rnd_dir   = lfsr[5:3];
    wire [3:0]  wave_ph   = sway_tick[4:1] + fsm_row[5:2];
    wire        sway_r    = wave_ph[3]; // 随高度与时间周期性 S 型摆动
    reg  [5:0]  src_col;
    always @(*) begin
        if (is_windy) begin
            // 大风/风扇：显著向右吹弯
            case (rnd_dir)
                3'd0,
                3'd1:    src_col = (fsm_col >= 6'd2) ? (fsm_col - 6'd2) : 6'd0;
                3'd2,
                3'd3,
                3'd4,
                3'd5:    src_col = (fsm_col >= 6'd1) ? (fsm_col - 6'd1) : 6'd0;
                default: src_col = fsm_col;
            endcase
        end else begin
            // 微风：自然向上飘散 + 轻度右偏 + 柔和 S 型摇曳
            case (rnd_dir)
                3'd0,
                3'd1,
                3'd2:    src_col = (fsm_col >= 6'd1) ? (fsm_col - 6'd1) : 6'd0;
                3'd3:    src_col = sway_r
                                   ? ((fsm_col >= 6'd1) ? (fsm_col - 6'd1) : 6'd0)
                                   : ((fsm_col < 6'd63) ? (fsm_col + 6'd1) : 6'd63);
                3'd4:    src_col = (fsm_col < 6'd63) ? (fsm_col + 6'd1) : 6'd63;
                default: src_col = fsm_col;
            endcase
        end
    end

    // 水平扩散融合：(3*ram_dout + prev_dout + 1) >> 2，高处增宽扩散并柔和消散
    wire [5:0]  diff_sum  = (fsm_row < 6'd48)
                            ? ({1'b0, ram_dout, 1'b0} + {2'd0, ram_dout} + {2'd0, prev_dout} + 6'd1)
                            : ({ram_dout, 2'b00});
    wire [3:0]  diff_val  = diff_sum[5:2];

    wire        hi_zone   = (fsm_row < 6'd18);
    wire        mid_zone  = (fsm_row < 6'd42);
    wire [1:0]  decay_w   = hi_zone  ? ((lfsr[1:0] == 2'd0) ? 2'd2 : 2'd1) :
                            mid_zone ? ((lfsr[1:0] == 2'd0) ? 2'd1 : 2'd0) :
                                       ((lfsr[2:0] == 3'd0) ? 2'd1 : 2'd0);
    wire [3:0]  next_val  = (diff_val > {2'd0, decay_w}) ? (diff_val - {2'd0, decay_w}) : 4'd0;

    // 单口 RAM 地址与写使能复用
    reg         ram_we;
    reg  [11:0] ram_addr;
    reg  [3:0]  ram_din;

    always @(*) begin
        ram_we   = 1'b0;
        ram_addr = scan_addr_s1;
        ram_din  = 4'd0;
        case (st)
            ST_CLEAR: begin
                ram_we   = 1'b1;
                ram_addr = fsm_cnt;
                ram_din  = 4'd0;
            end
            ST_WARM: begin
                ram_we   = 1'b1;
                ram_addr = fsm_cnt;
                ram_din  = warm_val;
            end
            ST_SEED: begin
                ram_we   = 1'b1;
                ram_addr = {6'd63, fsm_col};
                ram_din  = seed_val;
            end
            ST_READ: begin
                ram_we   = 1'b0;
                ram_addr = {fsm_row + 6'd1, src_col};
            end
            ST_WRITE: begin
                ram_we   = 1'b1;
                ram_addr = {fsm_row, fsm_col};
                ram_din  = (diff_val == 4'd0) ? 4'd0 : next_val;
            end
            default: begin
                ram_we   = 1'b0;
                ram_addr = scan_addr_s1;
                ram_din  = 4'd0;
            end
        endcase
    end

    always @(posedge pix_clk) begin
        if (ram_we)
            smoke_mem[ram_addr] <= ram_din;
        ram_dout <= smoke_mem[ram_addr];
    end

    always @(posedge pix_clk) begin
        if (pix_rst) begin
            lfsr         <= 16'h5C3A;
            st           <= ST_CLEAR;
            active_prev  <= 1'b0;
            frame_div    <= 1'b0;
            sway_tick    <= 6'd0;
            fsm_cnt      <= 12'd0;
            fsm_row      <= 6'd0;
            fsm_col      <= 6'd0;
            prev_dout    <= 4'd0;
            in_smk_s1    <= 1'b0;
            scan_addr_s1 <= 12'd0;
            smoke_in_s2  <= 1'b0;
        end else begin
            lfsr <= {lfsr_bit, lfsr[15:1]};

            // Stage 0 -> Stage 1 -> Stage 2（与 ram_dout 零拍偏差严格对齐）
            in_smk_s1    <= in_smk_w && !fsm_busy;
            scan_addr_s1 <= {dy_w[6:1], dx_w[6:1]};
            smoke_in_s2  <= in_smk_s1;

            case (st)
                ST_IDLE: begin
                    if (frame_start) begin
                        active_prev <= smoke_active;
                        if (!smoke_active) begin
                            if (active_prev) begin
                                fsm_cnt <= 12'd0;
                                st      <= ST_CLEAR;
                            end
                        end else if (!active_prev) begin
                            fsm_cnt <= 12'd0;
                            st      <= ST_WARM;
                        end else begin
                            frame_div <= ~frame_div;
                            if (!frame_div) begin
                                sway_tick <= sway_tick + 6'd1;
                                fsm_col   <= 6'd0;
                                st        <= ST_SEED;
                            end
                        end
                    end
                end

                ST_CLEAR: begin
                    if (fsm_cnt == 12'd4095) begin
                        fsm_cnt <= 12'd0;
                        st      <= ST_IDLE;
                    end else begin
                        fsm_cnt <= fsm_cnt + 12'd1;
                    end
                end

                ST_WARM: begin
                    if (fsm_cnt == 12'd4095) begin
                        fsm_cnt <= 12'd0;
                        fsm_col <= 6'd0;
                        st      <= ST_SEED;
                    end else begin
                        fsm_cnt <= fsm_cnt + 12'd1;
                    end
                end

                ST_SEED: begin
                    if (fsm_col == 6'd63) begin
                        fsm_row   <= 6'd0;
                        fsm_col   <= 6'd0;
                        prev_dout <= 4'd0;
                        st        <= ST_READ;
                    end else begin
                        fsm_col <= fsm_col + 6'd1;
                    end
                end

                ST_READ: begin
                    st <= ST_WRITE;
                end

                ST_WRITE: begin
                    prev_dout <= ram_dout;
                    if (fsm_col == 6'd63) begin
                        fsm_col   <= 6'd0;
                        prev_dout <= 4'd0;
                        if (fsm_row == 6'd62)
                            st <= ST_IDLE;
                        else begin
                            fsm_row <= fsm_row + 6'd1;
                            st      <= ST_READ;
                        end
                    end else begin
                        fsm_col <= fsm_col + 6'd1;
                        st      <= ST_READ;
                    end
                end

                default: st <= ST_IDLE;
            endcase
        end
    end

endmodule

`default_nettype wire

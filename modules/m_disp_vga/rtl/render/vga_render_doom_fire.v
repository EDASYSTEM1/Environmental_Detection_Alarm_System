// ============================================================================
//  modules/m_disp_vga/rtl/render/vga_render_doom_fire.v
//  128x32 Doom 像素火焰元胞自动机（0.5 块 36Kb BRAM，场消隐期更新，3 级流水线对齐）
//
//  原理：
//    - 场消隐期 (y >= 720，约 49500 拍) 内执行单口 BRAM 火焰传播（~8320 拍），
//      有效显示期 (y < 720) 端口 100% 专供像素扫描读出，零读写冲突。
//    - 火焰区域：x = 76..1203 (1128px -> 128 格), y = g_bot-96 .. g_bot-1 (96px -> 32 行)。
// ============================================================================
`default_nettype none

module vga_render_doom_fire (
    input  wire        pix_clk,
    input  wire        pix_rst,
    input  wire [10:0] x,
    input  wire [9:0]  y,
    input  wire        frame_start,
    input  wire [9:0]  g_bot,
    input  wire        fire_active,
    output reg         fire_en_s3,
    output reg  [11:0] fire_rgb_s3
);

    // 128 x 32 x 4-bit 单口块 RAM（1 x RAMB18E1 = 0.5 块 36Kb BRAM）
    (* ram_style = "block" *) reg [3:0] fire_mem [0:4095];

    // 16-bit LFSR（与定稿 HTML fastRand 相同多项式 0xACE1, taps 0,2,3,5）
    reg [15:0] lfsr;
    wire       lfsr_bit = lfsr[0] ^ lfsr[2] ^ lfsr[3] ^ lfsr[5];

    // 场消隐期更新状态机
    localparam [2:0] ST_IDLE  = 3'd0,
                     ST_CLEAR = 3'd1,
                     ST_SEED  = 3'd2,
                     ST_READ  = 3'd3,
                     ST_WRITE = 3'd4;

    reg [2:0]  st;
    reg        fire_prev;
    reg [11:0] fsm_cnt;       // 0..4095
    reg [4:0]  fsm_row;       // 1..31
    reg [6:0]  fsm_col;       // 0..127
    reg        seed_warm;     // 上升沿首次点火时预填充底 10 行

    // 单口 RAM 复用：消隐期由 FSM 控制，有效区由 Stage 1 扫描地址控制
    reg        in_fire_s1, in_fire_s2;
    reg [11:0] scan_addr_s1;
    reg [3:0]  ram_dout;

    wire       fsm_busy = (st != ST_IDLE);
    reg        ram_we;
    reg [11:0] ram_addr;
    reg [3:0]  ram_din;

    // Stage 0 坐标映射（零除法：dx*29>>8 -> 0..127, dy*86>>8 -> 0..31）
    wire [9:0]  fire_top = g_bot - 10'd96;
    wire        in_fire_w = fire_active && (x >= 11'd76) && (x < 11'd1204) &&
                            (y >= fire_top) && (y < g_bot);
    wire [10:0] dx_w = x - 11'd76;
    wire [6:0]  dy_w = y - fire_top;

    // dx * 29 = dx*32 - dx*2 - dx
    wire [15:0] dx29_w = ({dx_w, 5'd0}) - ({4'd0, dx_w, 1'b0}) - ({5'd0, dx_w});
    // dy * 86 = dy*64 + dy*16 + dy*4 + dy*2
    wire [14:0] dy86_w = ({2'd0, dy_w, 6'd0}) + ({4'd0, dy_w, 4'd0}) +
                         ({6'd0, dy_w, 2'd0}) + ({7'd0, dy_w, 1'b0});
    wire [6:0]  fx_w = (dx29_w[15:8] > 8'd127) ? 7'd127 : dx29_w[14:8];
    wire [4:0]  fy_w = (dy86_w[14:8] > 7'd31)  ? 5'd31  : dy86_w[12:8];

    // 火焰传播计算（在 ST_WRITE 拍使用 ram_dout 和 lfsr）
    wire [1:0]  decay_w = (lfsr[1:0] == 2'd0) ? 2'd1 :
                          ((lfsr[2:0] == 3'd1) ? 2'd2 : 2'd0);
    wire [3:0]  next_val_w = (ram_dout > {2'd0, decay_w}) ? (ram_dout - {2'd0, decay_w}) : 4'd0;

    reg [6:0]   nx_w;
    always @(*) begin
        case (lfsr[4:3])
            2'd0:    nx_w = (fsm_col == 7'd0)   ? 7'd0   : (fsm_col - 7'd1);
            2'd2:    nx_w = (fsm_col == 7'd127) ? 7'd127 : (fsm_col + 7'd1);
            default: nx_w = fsm_col;
        endcase
    end

    // 首次点火底 10 行渐变种子 (fsm_cnt[11:7] = row 22..31)
    wire [4:0]  warm_row = fsm_cnt[11:7];
    wire [3:0]  warm_base = (warm_row >= 5'd22) ? (warm_row - 5'd22 + 4'd4) : 4'd0;
    wire [4:0]  warm_sum  = {1'b0, warm_base} + {3'd0, lfsr[1:0]};
    wire [3:0]  warm_val  = (warm_row < 5'd22) ? 4'd0 :
                            (warm_sum > 5'd15) ? 4'd15 : warm_sum[3:0];

    wire [3:0]  bot_seed_val = (4'd12 + {2'd0, lfsr[1:0]});

    // RAM 地址与写使能复用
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
            ST_SEED: begin
                ram_we   = 1'b1;
                ram_addr = seed_warm ? fsm_cnt : {5'd31, fsm_col};
                ram_din  = seed_warm ? warm_val : bot_seed_val;
            end
            ST_READ: begin
                ram_we   = 1'b0;
                ram_addr = {fsm_row, fsm_col};
            end
            ST_WRITE: begin
                ram_we   = 1'b1;
                ram_addr = {fsm_row - 5'd1, nx_w};
                ram_din  = (ram_dout == 4'd0) ? 4'd0 : next_val_w;
            end
            default: begin
                ram_we   = 1'b0;
                ram_addr = scan_addr_s1;
                ram_din  = 4'd0;
            end
        endcase
    end

    // 单口 BRAM 行为描述（Vivado 自动推断为 RAMB18E1）
    always @(posedge pix_clk) begin
        if (ram_we)
            fire_mem[ram_addr] <= ram_din;
        ram_dout <= fire_mem[ram_addr];
    end

    // 16 阶 Doom 火焰 RGB444 调色板（对齐 HTML FIRE_PAL）
    reg [11:0] pal_rgb;
    always @(*) begin
        case (ram_dout)
            4'd2:    pal_rgb = 12'h410;
            4'd3:    pal_rgb = 12'h710;
            4'd4:    pal_rgb = 12'h920;
            4'd5:    pal_rgb = 12'hC30;
            4'd6:    pal_rgb = 12'hE41;
            4'd7:    pal_rgb = 12'hF61;
            4'd8:    pal_rgb = 12'hF81;
            4'd9:    pal_rgb = 12'hFA2;
            4'd10:   pal_rgb = 12'hFC3;
            4'd11:   pal_rgb = 12'hFD4;
            4'd12:   pal_rgb = 12'hFE7;
            4'd13:   pal_rgb = 12'hFFA;
            4'd14:   pal_rgb = 12'hFFC;
            4'd15:   pal_rgb = 12'hFFF;
            default: pal_rgb = 12'h000;
        endcase
    end

    // FSM 与 3 级像素输出流水线
    always @(posedge pix_clk) begin
        if (pix_rst) begin
            lfsr         <= 16'hACE1;
            st           <= ST_CLEAR;
            fire_prev    <= 1'b0;
            fsm_cnt      <= 12'd0;
            fsm_row      <= 5'd1;
            fsm_col      <= 7'd0;
            seed_warm    <= 1'b0;
            in_fire_s1   <= 1'b0;
            in_fire_s2   <= 1'b0;
            scan_addr_s1 <= 12'd0;
            fire_en_s3   <= 1'b0;
            fire_rgb_s3  <= 12'h000;
        end else begin
            lfsr <= {lfsr_bit, lfsr[15:1]};

            // Stage 0 -> Stage 1 -> Stage 2 -> Stage 3
            in_fire_s1   <= in_fire_w && !fsm_busy;
            scan_addr_s1 <= {fy_w, fx_w};
            in_fire_s2   <= in_fire_s1;

            if (in_fire_s2 && fire_active && (ram_dout >= 4'd2)) begin
                fire_en_s3  <= 1'b1;
                fire_rgb_s3 <= pal_rgb;
            end else begin
                fire_en_s3  <= 1'b0;
                fire_rgb_s3 <= 12'h000;
            end

            // 场消隐期元胞更新 FSM
            case (st)
                ST_IDLE: begin
                    if (frame_start) begin
                        fire_prev <= fire_active;
                        if (!fire_active) begin
                            if (fire_prev) begin
                                fsm_cnt <= 12'd0;
                                st      <= ST_CLEAR;
                            end
                        end else if (!fire_prev) begin
                            // 刚触发过热：预播底 10 行渐变火焰再执行 1 轮传播
                            seed_warm <= 1'b1;
                            fsm_cnt   <= 12'd0;
                            fsm_col   <= 7'd0;
                            st        <= ST_SEED;
                        end else begin
                            seed_warm <= 1'b0;
                            fsm_col   <= 7'd0;
                            st        <= ST_SEED;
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

                ST_SEED: begin
                    if (seed_warm) begin
                        if (fsm_cnt == 12'd4095) begin
                            seed_warm <= 1'b0;
                            fsm_row   <= 5'd1;
                            fsm_col   <= 7'd0;
                            st        <= ST_READ;
                        end else begin
                            fsm_cnt <= fsm_cnt + 12'd1;
                        end
                    end else begin
                        if (fsm_col == 7'd127) begin
                            fsm_row <= 5'd1;
                            fsm_col <= 7'd0;
                            st      <= ST_READ;
                        end else begin
                            fsm_col <= fsm_col + 7'd1;
                        end
                    end
                end

                ST_READ: begin
                    st <= ST_WRITE;
                end

                ST_WRITE: begin
                    if (fsm_col == 7'd127) begin
                        fsm_col <= 7'd0;
                        if (fsm_row == 5'd31)
                            st <= ST_IDLE;
                        else begin
                            fsm_row <= fsm_row + 5'd1;
                            st      <= ST_READ;
                        end
                    end else begin
                        fsm_col <= fsm_col + 7'd1;
                        st      <= ST_READ;
                    end
                end

                default: st <= ST_IDLE;
            endcase
        end
    end

endmodule

`default_nettype wire

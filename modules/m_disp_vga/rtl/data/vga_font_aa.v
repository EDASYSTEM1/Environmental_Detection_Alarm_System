// ============================================================================
//  modules/m_disp_vga/rtl/data/vga_font_aa.v
//  全界面共享锐利像素对齐双字号字库 BRAM（由 tools/gen_hd_fonts.py 生成）
//
//  字库来源（纯手工点阵 BDF，零模糊灰边）：
//    - 小号正文 8x12 : Spleen 6x12 (BSD-2-Clause, 居中 1px 字距) -> 2048 x 16-bit
//    - 大号数值 12x20: Terminus Bold 10x20 (SIL OFL, 居中 1px 字距) -> 2560 x 24-bit
//    - 编码兼容原 2-bit 接口（2'b00=背景, 2'b11=100%前景），1 拍同步读
// ============================================================================
`default_nettype none

module vga_font_aa (
    input  wire        clk,
    input  wire [7:0]  ch,
    input  wire [4:0]  row,
    output reg  [15:0] row_bits_sm,
    output reg  [23:0] row_bits_lg
);

    (* rom_style = "block" *) reg [15:0] mem_sm [0:2047];
    (* rom_style = "block" *) reg [23:0] mem_lg [0:2559];

    initial begin
`ifdef __ICARUS__
        $readmemh("modules/m_disp_vga/rtl/data/vga_font_aa_sm.mem", mem_sm);
        $readmemh("modules/m_disp_vga/rtl/data/vga_font_aa_lg.mem", mem_lg);
`else
        $readmemh("vga_font_aa_sm.mem", mem_sm);
        $readmemh("vga_font_aa_lg.mem", mem_lg);
`endif
    end

    wire [3:0]  row_sm_c = (row < 5'd12) ? row[3:0] : 4'd15;
    wire [4:0]  row_lg_c = (row < 5'd20) ? row      : 5'd0;
    wire [10:0] addr_sm  = {ch[6:0], row_sm_c};
    // ch[6:0] * 20 + row_lg_c = (ch << 4) + (ch << 2) + row
    wire [11:0] addr_lg  = {1'b0, ch[6:0], 4'd0} + {3'd0, ch[6:0], 2'd0} + {7'd0, row_lg_c};

    always @(posedge clk) begin
        row_bits_sm <= mem_sm[addr_sm];
        row_bits_lg <= mem_lg[addr_lg];
    end

endmodule

`default_nettype wire

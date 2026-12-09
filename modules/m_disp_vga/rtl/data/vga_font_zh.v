// ============================================================================
//  modules/m_disp_vga/rtl/data/vga_font_zh.v
//  全界面共享 16x16 开源点阵中文字库 BRAM（GNU Unifont 16.0.02，由 tools/gen_zh_font.py 生成）
//
//  规格：512 字 x 16 行 x 16-bit = 8192 x 16-bit（占 4 块 RAMB36）
//  时序：严格 1 拍同步读，与 vga_font_aa 的 Stage 1 -> Stage 2 流水完全对齐。
// ============================================================================
`default_nettype none

module vga_font_zh (
    input  wire        clk,
    input  wire [8:0]  zh_id,
    input  wire [3:0]  zh_row,
    output reg  [15:0] row_bits_zh
);

    (* rom_style = "block" *) reg [15:0] mem_zh [0:8191];

    initial begin
`ifdef __ICARUS__
        $readmemh("modules/m_disp_vga/rtl/data/vga_font_zh.mem", mem_zh);
`else
        $readmemh("vga_font_zh.mem", mem_zh);
`endif
    end

    wire [12:0] addr_zh = {zh_id, zh_row};

    always @(posedge clk) begin
        row_bits_zh <= mem_zh[addr_zh];
    end

endmodule

`default_nettype wire

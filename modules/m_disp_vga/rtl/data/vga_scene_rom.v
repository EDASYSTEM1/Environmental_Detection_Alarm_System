// ============================================================================
//  modules/m_disp_vga/rtl/data/vga_scene_rom.v
//  双生态箱 4-bit 语义索引 Tile ROM（BOX-01 海岛箱 + BOX-02 植物玻璃箱）
//
//  规格：288x144x2 场景，每字打包 8 像素（32-bit），共 10368 字 (~9.5 x 36Kb BRAM)
//  延迟：1 拍同步读出（Stage 1 地址 -> Stage 2 数据）
// ============================================================================
`default_nettype none

module vga_scene_rom (
    input  wire        pix_clk,
    input  wire [13:0] addr,
    output reg  [31:0] data
);

    (* rom_style = "block" *) reg [31:0] rom [0:10367];

    initial begin
`ifdef __ICARUS__
        $readmemh("modules/m_disp_vga/rtl/data/vga_scene_rom.mem", rom);
`else
        $readmemh("vga_scene_rom.mem", rom);
`endif
    end

    always @(posedge pix_clk) begin
        data <= rom[addr];
    end

endmodule

`default_nettype wire

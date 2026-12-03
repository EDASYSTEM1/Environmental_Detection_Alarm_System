// ============================================================================
//  modules/m_disp_vga/rtl/data/vga_sprite_atlas.v
//  1:1 高清精灵图集双端口块 ROM（由 tools/gen_hd_sprites.py 自动生成）
//
//  容量：12,192 x 32-bit = 390,144 bit（<= 12,288 字，精确维持 12 块 RAMB36）
//  延迟：1 拍同步双端口读出（Stage 1 addr_a/addr_b -> Stage 2 data_a/data_b）
//
//  地址映射（Word 地址 0..12191）：
//      0 ..   511 : CLOUD_L      (128x32, 4-bit 语义, stride 16)
//    512 ..   895 : CLOUD_S      ( 96x32, 4-bit 语义, stride 12)
//    896 ..  1279 : BOAT_FLOAT   ( 64x48, 4-bit 调色板, stride 8)
//   1280 ..  1663 : BOAT_GROUND  ( 64x48, 4-bit 调色板, stride 8)
//   1664 ..  1791 : FISH_0 x2    ( 32x16 x2, 4-bit 小丑鱼, stride 4)
//   1792 ..  1919 : FISH_1 x2    ( 32x16 x2, 4-bit 青金鱼, stride 4)
//   1920 ..  2047 : FISH_2 x2    ( 32x16 x2, 4-bit 珊瑚鱼, stride 4)
//   2048 ..  2175 : BIRD x2      ( 32x16 x2, 4-bit 海鸥, stride 4)
//   2176 ..  2303 : MIST_0       ( 32x32,    4-bit 高斯柔边水雾团 0, stride 4)
//   2304 ..  2335 : GLOW         ( 16x16,    4-bit 荧光孢子光晕, stride 2)
//   2336 .. 11551 : TURBINE[0..15] (96x96 x16, 2-bit 抗锯齿三叶轮, stride 6)
//  11552 .. 11679 : MIST_1       ( 32x32,    4-bit 高斯柔边水雾团 1, stride 4)
//  11680 .. 12191 : SUN_HD       ( 64x64,    4-bit 高清柔光圆日, stride 8)
// ============================================================================
`default_nettype none

module vga_sprite_atlas (
    input  wire        pix_clk,
    input  wire [13:0] addr_a,
    input  wire [13:0] addr_b,
    output reg  [31:0] data_a,
    output reg  [31:0] data_b
);

    (* rom_style = "block" *) reg [31:0] rom [0:12191];

    initial begin
`ifdef __ICARUS__
        $readmemh("modules/m_disp_vga/rtl/data/vga_sprite_atlas.mem", rom);
`else
        $readmemh("vga_sprite_atlas.mem", rom);
`endif
    end

    always @(posedge pix_clk) begin
        data_a <= rom[addr_a];
        data_b <= rom[addr_b];
    end

endmodule

`default_nettype wire

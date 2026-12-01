"""Rasterize the Chinese 720p user interface into FPGA tile, glyph and variant ROMs.

Requires Pillow and a CJK font. The checked-in ROMs are sufficient to build the FPGA.
"""
from pathlib import Path
import argparse
from functools import lru_cache
from PIL import Image, ImageDraw, ImageFont


ROOT = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--font", default=r"C:\Windows\Fonts\NotoSansSC-VF.ttf")
args = parser.parse_args()
INK, MUTED, ACCENT, TEMP, HUMI, LUX, STATUS = range(1, 8)
tiles = [bytes(256)]
tile_ids = {tiles[0]: 0}
variant_rows, variant_ids = [], {}
rom = [0] * (7 * 4096)
numbers = "0123456789-. "


@lru_cache(None)
def font(px, bold):
    f = ImageFont.truetype(args.font, px)
    if hasattr(f, "get_variation_axes"):
        try:
            f.set_variation_by_axes([650 if bold else 430])
        except (OSError, ValueError):
            pass
    return f


def raster(label, px, width, height, bold=False, center=False):
    img = Image.new("L", (width, height))
    draw = ImageDraw.Draw(img)
    face = font(px, bold)
    left, top, right, bottom = draw.textbbox((0, 0), label or " ", font=face)
    text_w = right - left
    if text_w > width or bottom-top > height:
        raise ValueError(f"{label!r} exceeds {width}x{height} at {px}px")
    x = ((width - text_w) // 2 if center else 0) - left
    # Common baseline keeps the period and minus aligned with the digits.
    if center and len(label) == 1 and label in numbers:
        _, ref_top, _, ref_bottom = draw.textbbox((0, 0), "0", font=face)
        y = (height - (ref_bottom-ref_top)) // 2 - ref_top
    else:
        y = (height - (bottom-top)) // 2 - top
    draw.text((x,y),label,font=face,fill=255)
    return img.point(lambda a: 255 if a >= 104 else 0)


def glyph(tile):
    data = tile.tobytes()
    if data not in tile_ids:
        tile_ids[data] = len(tiles)
        tiles.append(data)
    return tile_ids[data]


scene = 0


def element(x, y, labels, px, width, height, role, field=0, bold=False, center=False):
    assert not (x % 16 or y % 16 or width % 16 or height % 16)
    assert x + width <= 1280 and y + height <= 720
    images = [raster(word, px, width, height, bold, center) for word in labels]
    for ty in range(0, height, 16):
        for tx in range(0, width, 16):
            ids = [glyph(im.crop((tx,ty,tx+16,ty+16))) for im in images]
            if not any(ids):
                continue
            selector = 0
            if len(set(ids)) == 1:
                base = ids[0]
            else:
                selector = field
                row = tuple(ids + [0] * (16 - len(ids)))
                if row not in variant_ids:
                    variant_ids[row] = len(variant_rows)
                    variant_rows.append(row)
                base = variant_ids[row]
            idx = scene*4096 + ((y+ty)//16)*80 + (x+tx)//16
            if rom[idx] != 0:
                raise ValueError(f"tile overlap: scene {scene}, {x+tx},{y+ty}, {labels[0]}")
            rom[idx] = (role << 18) | (selector << 12) | base


def label(x,y,text,px,w,h,role=INK,bold=False):
    element(x,y,[text],px,w,h,role,bold=bold)


def state(x,y,choices,field,w=128,px=20,role=INK,h=32):
    element(x,y,choices,px,w,h,role,field)


def numeric(x,y,fields,px=22,cell=16,height=32,role=INK):
    for i,field in enumerate(fields):
        element(x+i*cell,y,list(numbers),px,cell,height,role,field,bold=True,center=True)


names = ["环境温度","相对湿度","环境照度"]
units = ["°C","%RH","lx"]
roles = [TEMP,HUMI,LUX]
readings = [range(1,7),range(7,12),range(12,16)]
limits = [range(16,18),range(18,21),range(21,24)]
for scene in range(7):
    label(48,0,"环境监测站",36,208,64,INK,True)
    label(272,16,"ENVIRONMENT MONITOR",18,256,32,MUTED)
    label(992,16,"系统状态",18,96,32,MUTED)
    state(1104,16,["正常","注意","越限","故障"],36,112,22,STATUS)
    for n,title in enumerate(["环境总览","趋势曲线","报警设置","设备诊断"]):
        label(32+n*320,64,title,22,160,48,INK,True)
    label(48,672,"左右键  切换页面",19,192,32,MUTED)
    label(288,672,"上下键  选择项目",19,192,32,MUTED)
    label(976,672,"SW15  高对比显示",18,256,32,MUTED)
    if scene == 0:
        for n,top in enumerate([128,304,480]):
            label(64,top+16,names[n],30,176,48,roles[n],True)
            state(64,top+80,["数据失效","传感器在线"],41+(n==2),144,18,MUTED)
            numeric(544-48*len(readings[n]),top+48,readings[n],54,48,80)
            label(576,top+80,units[n],25,96,32,MUTED,True)
    elif 1 <= scene <= 4:
        for n,title in enumerate(["全部通道","温度","湿度","照度"]):
            label(48+n*192,128,title,20,128,48,INK,True)
        label(976,128,"近 128 秒",22,192,48,MUTED)
        if scene == 1:
            for n,top in enumerate([208,360,512]):
                label(48,top-16 if n!=1 else top-24,names[n],20,128,32,roles[n],True)
                numeric(48,top+16 if n!=1 else top+8,readings[n],18)
                label(48,top+48 if n!=1 else top+40,units[n],18,96,32,MUTED)
                state(48,top+80 if n!=1 else top+72,["数据失效","采集中"],41+(n==2),128,16,MUTED)
        else:
            n=scene-2
            label(48,192,"当前",18,64,32,MUTED)
            numeric(128,192,readings[n],20)
            label(304,192,"最低",18,64,32,MUTED)
            numeric(384,192,range(24,30),20)
            label(544,192,"最高",18,64,32,MUTED)
            numeric(624,192,range(30,36),20)
            label(784,192,"阈值",18,64,32,MUTED)
            numeric(864,192,limits[n],20)
            label(944,192,units[n],18,80,32,MUTED)
            state(1056,192,["数据失效","采集中"],41+(n==2),144,18,roles[n])
            label(48,240,["60 °C","100 %RH","1000 lx"][n],18,128,32,MUTED)
            label(48,576,["−10 °C","0 %RH","0 lx"][n],18,128,32,MUTED)
        label(192,624 if scene!=1 else 640,"−128 s",14,80,16,MUTED)
        label(1152,624 if scene!=1 else 640,"现在",14,64,16,MUTED)
    elif scene == 5:
        for x,txt in [(64,"报警来源"),(320,"触发条件"),(592,"当前值"),(864,"对应拨码"),(1088,"状态")]:
            label(x,128,txt,18,160,32,MUTED)
        for n,top in enumerate([192,272,352,432]):
            label(64,top,["温度过高","湿度过高","光照不足","传感器异常"][n],24,192,48,roles[n] if n<3 else INK,True)
            if n<3:
                label(320,top,["高于","高于","低于"][n],18,64,48,MUTED)
                numeric(400,top,limits[n],20,height=48)
                label(464,top,units[n],18,80,48,MUTED)
                numeric(592,top,readings[n],20,height=48)
                label(864,top,["SW 3–0","SW 7–4","SW 9–8"][n],18,160,48,MUTED)
            else:
                label(320,top,"掉线或数据超时",20,208,48,MUTED)
            state(1088,top,["正常","触发"],37+n,112,22,INK,48)
        for x,text,f,vals in [(64,"蜂鸣使能  SW10",43,["关闭","允许"]),(464,"强制静音  SW11",44,["关闭","静音"]),(864,"蜂鸣器输出",45,["静音","鸣响"])]:
            label(x,560,text,18,208,48,MUTED); state(x+208,560,vals,f,112,20,INK,48)
    else:
        for n,(title,model) in enumerate([("温湿度传感器","HDC1080  /  I²C"),("光照传感器","Pmod ALS  /  SPI"),("TF 存储卡","microSD  /  FAT32")]):
            left=48+n*416
            label(left+16,160,title,24,320,48,INK,True)
            label(left+16,224,model,18,336,48,MUTED)
            state(left+16,288,["未连接","已连接"] if n==2 else ["离线或超时","在线"],46 if n==2 else 41+n,240,24,roles[n],48)
        label(64,384,"存储状态",24,144,48,INK,True)
        for left,title,fields in [(352,"状态字  0x",[53,54]),(704,"拨码  0x",[55,56,57,58])]:
            label(left,384,title,18,128,48,MUTED)
            for index,f in enumerate(fields):
                element(left+128+16*index,384,list("0123456789ABCDEF"),19,16,48,
                        INK,f,center=True)
        for x,top,title,field,vals in [
            (64,464,"卡初始化",47,["未就绪","就绪"]), (480,464,"插画来源",48,["内置","TF 卡"]),
            (896,464,"文件系统",49,["未就绪","就绪"]), (64,560,"写入队列",50,["正常","溢出"]),
            (480,560,"日志空间",51,["未就绪","可写","已满"]), (896,560,"存储错误",52,["无","有"])]:
            label(x,top,title,19,144,48,MUTED); state(x+160,top,vals,field,128,21,INK,48)


def write_rom(filename, entries, digits):
    path = ROOT / "rtl/menu" / filename
    path.write_text("".join(f"{v:0{digits}x}\n" for v in entries),encoding="ascii")


assert len(tiles) < 4096 and len(variant_rows) < 1024
# Identical horizontal tile strips share a single BRAM row. A power-of-two
# stride makes the read address a concatenation and keeps the pixel path short.
strips = [tuple([0]*80)]
strip_ids = {strips[0]:0}
row_case = []
for page in range(7):
    for tile_y in range(45):
        start = page*4096 + tile_y*80
        strip = tuple(rom[start:start+80])
        if strip not in strip_ids:
            strip_ids[strip] = len(strips)
            strips.append(strip)
        if strip_ids[strip]:
            row_case.append(f"            9'd{page*64+tile_y}: row = 7'd{strip_ids[strip]};\n")
assert len(strips) <= 128
row_decoder = """// Generated by tools/make_ui_tiles.py.
module ui_720p_rows(input [2:0] scene, input [5:0] tile_y, output reg [6:0] row);
    always @* begin
        case ({scene,tile_y})
"""+"".join(row_case)+"""            default: row = 0;
        endcase
    end
endmodule
"""
(ROOT/"rtl/menu/ui_720p_rows.v").write_text(row_decoder,encoding="ascii")
map_words=[v for strip in strips for v in (*strip,*([0]*48))]
write_rom("ui_720p_map.mem",map_words,6)
write_rom("ui_720p_variants.mem",[v for row in variant_rows for v in row],3)
rows=[sum((raw[y*16+x]!=0) << (15-x) for x in range(16)) for raw in tiles for y in range(16)]
write_rom("ui_720p_glyphs.mem",rows,4)
# Size the synthesis memories to exactly match this font and these labels.
asset_rom = f"""// Generated by tools/make_ui_tiles.py. Each port has one registered read.
module ui_720p_assets(input clk,
    input [13:0] map_address, output reg [20:0] map_word,
    input [11:0] variant_address, output reg [10:0] variant_tile,
    input [14:0] font_address, output reg [15:0] font_word);
    (* rom_style="block" *) reg [20:0] tile_map [0:{len(map_words)-1}];
    (* rom_style="block" *) reg [10:0] variant [0:{len(variant_rows)*16-1}];
    (* rom_style="block" *) reg [15:0] glyph [0:{len(rows)-1}];
    initial begin
`ifdef ENV720_REPO_SIM
"""
for prefix in ["rtl/menu/", ""]:
    for filename,array in [("map","tile_map"),("variants","variant"),("glyphs","glyph")]:
        asset_rom+=f'        $readmemh("{prefix}ui_720p_{filename}.mem",{array});\n'
    asset_rom+="`else\n" if prefix else "`endif\n"
asset_rom+="""    end
    always @(posedge clk) begin
        map_word <= tile_map[map_address];
        variant_tile <= variant[variant_address];
        font_word <= glyph[font_address];
    end
endmodule
"""
assert len(tiles)<=2048 and len(variant_rows)<=256
(ROOT/"rtl/menu/ui_720p_assets.v").write_text(asset_rom,encoding="ascii")
print(f"{len(tiles)} unique glyph tiles, {len(variant_rows)} selector rows, {len(map_words)} map words")

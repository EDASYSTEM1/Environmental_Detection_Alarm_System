"""Draw the three native 512 x 144 panoramas and export the TF and FPGA images."""
import math
import random
import struct
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
W, H = 512, 144


def ink(r, g, b):
    """RGB332 DAC channel levels, each given as an integer code."""
    return r * 32 + g * 4 + b


class Panel:
    def __init__(self, background):
        self.rows = [bytearray([background]) * W for _ in range(H)]

    def span(self, y, x0, x1, color):
        if 0 <= y < H:
            a, b = max(0, int(x0)), min(W - 1, int(x1))
            if a <= b:
                self.rows[y][a:b+1] = bytes([color]) * (b-a+1)

    def polygon(self, points, color):
        # Fill through pixel centers. Adjacent faces share the same edge rule.
        edges = list(zip(points, points[1:] + points[:1]))
        for y in range(max(0, min(y for x, y in points)), min(H, max(y for x, y in points))):
            cy = y + 0.5
            cuts = sorted(x + (cy - a) * (z - x) / (b - a)
                          for (x, a), (z, b) in edges if min(a, b) <= cy < max(a, b))
            for left, right in zip(cuts[::2], cuts[1::2]):
                self.span(y, math.ceil(left - 0.5), math.ceil(right - 0.5) - 1, color)

    def disk(self, x, y, radius, color):
        for dy in range(-radius, radius + 1):
            dx = math.isqrt(radius * radius - dy * dy)
            self.span(y+dy, x-dx, x+dx, color)

    def ridge(self, points, color):
        self.polygon(points + [(W+1, H), (-1, H)], color)


def crest(anchors, seed, roughness, step=5):
    rng = random.Random(seed)
    outline = []
    for (x, y), (nx, ny) in zip(anchors, anchors[1:]):
        outline.append((x, y))
        for px in range(x+step, nx-1, step):
            py = y + (ny-y) * (px-x) / (nx-x)
            outline.append((px, round(py + rng.uniform(-roughness, roughness))))
    return outline + [anchors[-1]]


def pine(p, x, base, height, color, seed):
    # Unequal tiers and a short visible trunk give each tree a distinct silhouette.
    rng = random.Random(seed)
    top = base-height
    p.span(base-1, x-1, x+1, color)
    for y in range(max(0, top), min(base, H)):
        f = (y-top)/height
        tier = (f * 4.4) % 1
        half = max(0, int((0.8 + f*height*.20) * (.53+.47*tier)))
        if f > .92: half = max(0, height//20)
        p.span(y, x-half-rng.choice((0, 0, 1)), x+half, color)


def cloud(p, x, y, width, color):
    p.polygon([(x,y+4),(x+width//7,y+4),(x+width//5,y+2),(x+width*2//5,y+2),
               (x+width//2,y),(x+width*3//5,y),(x+width*4//5,y+3),(x+width*9//10,y+3),
               (x+width,y+5),(x+width-2,y+6),(x+2,y+6)],color)


def alpine():
    sky = ink(7,5,2); glow = ink(7,6,2); cream = ink(7,7,3)
    far = ink(6,4,2); rock = ink(5,2,1); sunrock = ink(6,3,1)
    shade = ink(4,2,2); plum = ink(3,1,2); dusk = ink(2,1,2); dark = ink(1,1,1)
    p = Panel(sky)
    p.disk(106,32,20,glow)
    for x,y,w in [(14,23,44),(75,34,72),(239,17,38),(389,29,54),(457,15,48)]:
        cloud(p,x,y,w,glow)
    distant = [(-1,90),(22,69),(54,75),(103,44),(139,65),(174,48),(204,70),
               (274,56),(303,68),(357,50),(400,57),(455,36),(494,55),(513,46)]
    p.ridge(crest(distant,17,2),far)
    outline = [(-1,102),(29,86),(53,95),(87,74),(109,82),(149,58),(166,63),
               (207,23),(223,42),(236,39),(265,67),(302,40),(325,12),(338,34),
               (345,29),(370,57),(390,43),(415,76),(463,56),(475,65),(513,48)]
    p.ridge(crest(outline,9,1.2,3),sunrock)
    for poly in [
        [(207,23),(223,42),(236,39),(265,67),(260,82),(226,60),(207,71),(216,52),(205,44),(196,48)],
        [(325,12),(338,34),(345,29),(370,57),(360,79),(337,64),(320,72),(328,50),(316,48)],
        [(390,43),(415,76),(421,85),(397,73),(386,83),(397,63)],
        [(149,58),(166,63),(163,77),(153,73),(140,85),(146,69)],
    ]: p.polygon(poly,rock)
    for poly in [
        [(184,45),(207,23),(216,36),(212,34),(211,41),(205,34),(201,40),(198,38),(191,48),(193,41)],
        [(308,33),(325,12),(338,34),(333,32),(329,26),(332,35),(323,27),(320,35),(319,28),(314,35)],
        [(338,37),(345,29),(354,41),(348,38),(346,41),(345,36),(340,40)],
        [(381,52),(390,43),(397,52),(391,49),(389,54),(388,49)],
    ]: p.polygon(poly,cream)
    p.ridge(crest([(-1,98),(34,92),(67,103),(102,94),(141,100),(177,80),(204,84),
                  (229,68),(250,78),(284,72),(317,85),(351,69),(374,78),(408,70),
                  (440,84),(481,68),(513,80)],122,1.7),shade)
    p.ridge(crest([(-1,113),(32,103),(59,110),(91,104),(128,114),(168,102),
                  (195,106),(238,85),(263,89),(303,101),(351,83),(380,90),
                  (411,81),(448,96),(482,78),(513,70)],84,1.5),plum)
    front = crest([(-1,108),(41,104),(79,118),(129,121),(174,136),(222,127),
                   (264,130),(318,120),(351,126),(389,110),(422,106),(469,94),(513,97)],14,1)
    p.ridge(front,dusk)
    for x,y in front[::2]:
        pine(p,x,y+2,3+((x*3)%6),dusk,x)
    p.ridge(crest([(-1,116),(33,122),(76,128),(113,140),(143,148),(323,148),
                   (363,137),(399,135),(432,119),(474,117),(513,105)],28,1),dark)
    for x,y,h in [(4,121,23),(16,124,14),(25,124,19),(43,129,11),(62,131,12),
                  (390,137,10),(422,128,15),(437,121,14),(461,122,23),(477,117,16),
                  (501,113,30),(515,117,25)]:
        pine(p,x,y,h,dark,x)
    return p


def lake():
    sky=ink(5,7,3); cloudlight=ink(7,7,3); haze=ink(4,6,3)
    far=ink(3,5,2); mid=ink(2,4,2); deep=ink(1,3,2); land=ink(1,2,1)
    water=ink(3,6,2); glint=ink(6,7,3); reflection=ink(2,5,2)
    p=Panel(sky)
    for x,y,w in [(-18,16,99),(79,27,55),(176,12,54),(308,22,101),(450,10,67)]:
        cloud(p,x,y,w,cloudlight)
    p.ridge(crest([(-1,58),(33,52),(68,55),(115,37),(145,44),(166,34),(188,36),
                  (220,52),(244,45),(282,57),(325,41),(356,47),(395,36),(440,52),
                  (480,44),(513,46)],251,.7),haze)
    p.ridge(crest([(-1,61),(38,59),(77,65),(122,51),(148,53),(173,45),(209,51),
                  (243,64),(277,60),(299,66),(353,53),(392,61),(427,53),
                  (460,55),(482,46),(513,41)],71,.8),far)
    p.polygon([(-1,55),(42,61),(75,67),(109,65),(165,65),(193,69),(220,70),
               (227,72),(-1,76)],mid)
    for x in range(-2,185,4):
        base=round(58+.07*x+2*math.sin(x/14))
        pine(p,x,base,3+(x*13%7),mid,x)
    for x in range(145,350,26):
        p.span(62+(x%3),x,x+12,sky)
    # The flat horizon is preserved behind the central mist.
    for y in range(73,H): p.span(y,0,W-1,water)
    p.polygon([(0,72),(77,72),(119,70),(172,72),(214,73),(191,75),(91,77),(0,76)],mid)
    p.polygon([(270,74),(291,71),(314,70),(339,65),(360,68),(379,68),(415,73),
               (440,75),(421,77),(309,77)],deep)
    for k,(x,h) in enumerate([(299,5),(313,9),(322,12),(330,9),(336,18),(342,12),
                               (350,9),(356,12),(369,7),(374,8),(387,5)]):
        pine(p,x,73,h,deep,k)
    p.polygon([(279,78),(414,78),(386,80),(369,79),(350,86),(347,81),(332,83),
               (322,82),(309,80),(296,81)],reflection)
    rng=random.Random(416)
    for i in range(206):
        y=rng.randrange(76,143)
        x=rng.randrange(2,510)
        length=1+rng.randrange(3+((y-76)//4))
        p.span(y,x,x+length,rng.choice((reflection,reflection,glint,haze)))
    p.polygon([(-1,89),(14,93),(27,101),(44,107),(63,109),(81,117),(116,124),
               (137,134),(163,138),(176,144),(-1,144)],deep)
    p.polygon([(-1,109),(29,116),(55,124),(70,130),(108,139),(120,144),(-1,144)],land)
    p.polygon([(290,144),(322,138),(344,138),(373,128),(399,125),(427,115),(444,116),
               (463,107),(483,109),(513,101),(513,144)],land)
    for x,base,h in [(9,100,11),(15,100,20),(24,104,13),(39,109,8),(435,119,14),
                     (451,117,25),(468,115,13),(474,112,27),(495,112,19),(505,106,25)]:
        pine(p,x,base,h,land,x)
    for x in range(335,509,7):
        if x % 3:
            y=round(143-(x-335)*.21)
            p.polygon([(x,y),(x-2,y-4-x%7),(x+1,y-1),(x+4,y-7),(x+2,y+1)],land)
    return p


def fields():
    sky=ink(7,6,2); haze=ink(7,5,1); shine=ink(7,7,3)
    far=ink(6,4,1); upland=ink(5,3,1); purple=ink(3,2,2); forest=ink(2,3,1)
    meadow=ink(4,5,1); sunfield=ink(6,6,1); green=ink(3,4,1); shadow=ink(1,2,1)
    p=Panel(sky)
    p.disk(354,36,24,shine)
    for x,y,w in [(-9,20,66),(71,37,69),(172,15,73),(277,32,35),(397,19,59)]:
        cloud(p,x,y,w,shine)
    p.span(41,329,343,sky); p.span(43,328,337,sky)
    p.ridge(crest([(-1,76),(39,67),(76,73),(117,55),(159,62),(196,47),(233,61),
                  (273,55),(310,60),(350,52),(387,58),(427,44),(476,54),(513,50)],94,1.3),haze)
    p.ridge(crest([(-1,86),(41,75),(86,82),(123,69),(163,72),(203,62),(249,68),
                  (283,76),(326,65),(360,64),(396,57),(431,62),(463,59),(513,64)],16,1),far)
    p.ridge(crest([(-1,90),(44,85),(73,91),(102,81),(155,79),(190,75),(241,82),
                  (284,87),(326,80),(378,75),(416,77),(452,72),(496,65),(513,66)],29,.8),upland)
    hill=[(-1,102),(42,97),(92,98),(138,94),(189,96),(234,92),(267,93),(312,85),
          (347,87),(391,81),(435,83),(468,76),(513,74)]
    p.ridge(crest(hill,64,.7),purple)
    for x,y in [(28,99),(34,99),(39,98),(211,94),(217,94),(234,94),(453,82),(459,80),(466,79)]:
        p.polygon([(x-1,y),(x-1,y-5),(x,y-9-x%5),(x+2,y-5),(x+1,y)],purple)
    # A farm on the far ridge supplies scale without imitating a dashboard icon.
    p.polygon([(320,85),(320,78),(330,78),(330,85)],shine)
    p.polygon([(317,79),(323,74),(328,74),(333,79)],upland)
    p.polygon([(332,85),(332,81),(340,81),(340,85)],haze)
    p.polygon([(330,81),(333,78),(338,78),(341,81)],purple)
    p.ridge([(-1,105),(51,102),(105,106),(161,99),(220,99),(270,95),
             (326,92),(364,91),(421,90),(464,86),(513,82)],meadow)
    # Long field boundaries sweep toward the gap beside the farmhouse.
    p.polygon([(-1,116),(56,107),(113,106),(153,103),(192,105),(124,112),(74,116),
               (18,124),(-1,125)],sunfield)
    p.polygon([(-1,135),(62,121),(148,114),(230,103),(282,100),(311,95),(345,92),
               (320,98),(280,105),(236,108),(165,122),(91,130),(30,143),(-1,144)],green)
    p.polygon([(60,144),(127,132),(192,127),(244,119),(290,111),(328,104),
               (362,98),(405,91),(425,91),(374,103),(332,112),(292,124),
               (222,137),(197,144)],sunfield)
    p.polygon([(207,144),(268,131),(324,123),(377,108),(422,96),(465,88),(501,84),
               (513,84),(513,87),(477,92),(429,104),(392,118),(355,130),
               (316,144)],green)
    p.polygon([(329,144),(362,136),(391,125),(433,114),(468,99),(513,90),
               (513,96),(485,102),(440,122),(406,133),(384,144)],sunfield)
    p.polygon([(435,144),(455,133),(485,122),(513,109),(513,144)],forest)
    for x,y,w in [(4,126,17),(32,122,14),(88,115,11),(144,111,12),
                  (257,125,14),(334,112,8),(400,116,13),(451,100,7)]:
        p.span(y,x,x+w,forest)
    p.polygon([(-1,131),(23,134),(36,139),(59,141),(79,144),(-1,144)],shadow)
    for x,y,h in [(1,135,17),(6,135,12),(13,136,20),(19,135,12),(29,140,12)]:
        p.polygon([(x-2,y),(x-2,y-h//2),(x,y-h),(x+2,y-h//3),(x+2,y)],shadow)
    return p


def export():
    rows = alpine().rows + lake().rows + fields().rows
    # Preserve the RGB332 bits exactly when the loader reads back the BGR24 BMP.
    def expand(code, bits):
        return round(code * 255 / ((1 << bits)-1))
    bgr = [bytes((expand(c & 3,2), expand((c>>2) & 7,3), expand(c>>5,3))) for c in range(256)]
    data = b''.join(bgr[c] for row in reversed(rows) for c in row)
    header = struct.pack('<2sIHHI',b'BM',54+len(data),0,0,54)
    header += struct.pack('<IiiHHIIiiII',40,W,len(rows),1,24,0,len(data),2835,2835,0,0)
    (ROOT/'tf_card'/'IMAGES'/'HDART.BMP').write_bytes(header+data)
    symbols = [f'{c:02x}\n' for c in range(256)]
    with (ROOT/'rtl'/'art720.mem').open('w',encoding='ascii',newline='\n') as f:
        for row in rows:
            f.write(''.join(symbols[c] for c in row))

    # Only the built-in artwork is dictionary-compressed. Arbitrary TF images
    # still use all eight RGB332 bits and are loaded into a separate pixel RAM.
    strips = [bytes(row[x:x+8]) for row in rows for x in range(0,W,8)]
    dictionary = dict.fromkeys(strips)
    if len(dictionary) > 1024:
        raise ValueError(f'The built-in atlas needs {len(dictionary)} distinct strips (limit 1024).')
    index = {strip: i for i, strip in enumerate(dictionary)}
    with (ROOT/'rtl'/'art720_map.mem').open('w',encoding='ascii',newline='\n') as f:
        f.writelines(f'{index[strip]:03x}\n' for strip in strips)
    with (ROOT/'rtl'/'art720_pixels.mem').open('w',encoding='ascii',newline='\n') as f:
        for strip in dictionary:
            f.writelines(symbols[c] for c in strip)
        f.write('00\n' * (8*(1024-len(dictionary))))


if __name__ == '__main__':
    export()

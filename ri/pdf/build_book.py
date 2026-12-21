"""สร้าง PDF รวมเล่ม เซียนแห่งกู่ จากไฟล์ใน export/

ใช้งาน:
    python build_book.py <ตอนแรก> <ตอนสุดท้าย> <เลขบท> "<ชื่อบท>"
ตัวอย่าง:
    python build_book.py 1 199 1 "ธรรมชาติของมารร้ายไม่แปรเปลี่ยน"
    python build_book.py 200 405 2 "มารร้ายออกจากภูเขา"

ต้องมี Microsoft Edge, Python + pypdf, ฟอนต์ Noto Serif Thai, Cordia New
และ A-OTF Sei Kaisho CB1 Std (ตัวพู่กันจีนบนปก)
"""
import html, re, sys, subprocess, tempfile
from pathlib import Path
from pypdf import PdfReader, PdfWriter

HERE = Path(__file__).resolve().parent
SRC = HERE.parent / "export" / "44b75d9a-3ba9-46be-b156-a788eebd6314"
OUT_DIR = HERE
import os, glob
_LOCAL = os.environ.get("LOCALAPPDATA", "")
_CANDIDATES = [
    r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
    r"C:\Program Files\Google\Chrome\Application\chrome.exe",
    *sorted(glob.glob(os.path.join(_LOCAL, "ms-playwright", "chromium-*", "chrome-win64", "chrome.exe")), reverse=True),
]
EDGE = next((p for p in _CANDIDATES if os.path.exists(p)), None)


def parse(path):
    text = path.read_text(encoding="utf-8")
    m = re.match(r"###\s*\n(.*?)\n###\s*\n", text, re.S)
    meta = dict(l.split(":", 1) for l in m.group(1).splitlines() if ":" in l)
    meta = {k.strip(): v.strip() for k, v in meta.items()}
    return int(meta["chapter_number"]), meta["title"], text[m.end():]


def inline(s):
    s = html.escape(s, quote=False)
    s = re.sub(r"\*\*(.+?)\*\*", r"<strong>\1</strong>", s)
    s = re.sub(r"\*(.+?)\*", r"<em>\1</em>", s)
    return s


def body_html(md):
    out = []
    for line in md.splitlines():
        line = line.strip()
        if not line:
            continue
        if re.fullmatch(r"(-{3,}|_{3,}|\*{3,}|\.{3,}|…+|◇+)", line):
            out.append('<p class="sep"><span>◇</span><span>◇</span><span>◇</span></p>')
        else:
            out.append(f"<p>{inline(line)}</p>")
    return "\n".join(out)


COVER_CSS = """
@page cover { margin: 0; @bottom-center { content: none; } }
.cover { page: cover; position: relative; width: 148mm; height: 210mm; overflow: hidden;
  break-after: page; -webkit-print-color-adjust: exact; print-color-adjust: exact;
  background:
    radial-gradient(ellipse 70% 45% at 50% 40%, rgba(140,22,22,.55), transparent 70%),
    radial-gradient(ellipse 90% 60% at 50% 110%, rgba(90,10,10,.6), transparent 70%),
    linear-gradient(180deg, #0d0a09 0%, #17100d 55%, #0a0707 100%);
  color: #e9dcc0; text-align: center; }
.cover .wm { position: absolute; left: 50%; top: 47%; transform: translate(-50%,-50%);
  font-family: 'A-OTF Sei Kaisho CB1 Std', 'MingLiU', 'SimSun', serif; font-size: 205mm; line-height: 1;
  color: rgba(190,40,30,.09); white-space: nowrap; }
.cover .frame { position: absolute; inset: 8mm; border: .6pt solid rgba(214,177,104,.75); }
.cover .frame::after { content: ''; position: absolute; inset: 1.6mm; border: .3pt solid rgba(214,177,104,.45); }
.cover .corner { position: absolute; width: 14mm; height: 14mm; }
.cover .corner.tl { top: 5.5mm; left: 5.5mm; } .cover .corner.tr { top: 5.5mm; right: 5.5mm; transform: scaleX(-1); }
.cover .corner.bl { bottom: 5.5mm; left: 5.5mm; transform: scaleY(-1); }
.cover .corner.br { bottom: 5.5mm; right: 5.5mm; transform: scale(-1,-1); }
.cover .side { position: absolute; top: 50%; transform: translateY(-50%); writing-mode: vertical-rl;
  font-family: 'A-OTF Sei Kaisho CB1 Std', 'MingLiU', serif; font-size: 13pt; letter-spacing: .5em;
  color: rgba(214,177,104,.7); }
.cover .side.l { left: 13mm; } .cover .side.r { right: 13mm; }
.cover .inner { position: absolute; inset: 0; display: flex; flex-direction: column; align-items: center; }
.cover .vno { margin-top: 24mm; font-size: 13pt; letter-spacing: .04em; color: #d6b168; font-weight: 600; }
.cover .vno span { color: rgba(214,177,104,.6); margin: 0 3mm; letter-spacing: 0; }
.cover .cicada { width: 62mm; margin-top: 12mm; }
.cover .title { margin-top: 6mm; font-size: 42pt; font-weight: 800; line-height: 1.3; color: #e2c27e;
  letter-spacing: .03em; text-shadow: 0 0 6mm rgba(200,40,30,.55); }
.cover .orn { display: flex; align-items: center; gap: 3mm; margin: 3mm 0 4mm; color: #d6b168; font-size: 8pt; }
.cover .orn i { display: block; width: 26mm; height: 0; border-top: .5pt solid rgba(214,177,104,.8); }
.cover .vtitle { font-size: 14.5pt; font-weight: 600; color: #f1e6cf; letter-spacing: .02em; }
.cover .author { margin-top: auto; margin-bottom: 22mm; font-size: 12pt; color: #cdbb94; letter-spacing: .02em; }
.cover .author small { display: block; font-size: 8.5pt; letter-spacing: 0; color: rgba(214,177,104,.7); margin-bottom: 1mm; }
"""

CORNER_SVG = """<svg class="corner {c}" viewBox="0 0 40 40" fill="none" stroke="#d6b168" stroke-width="1.1">
<path d="M2 38 V2 H38"/><path d="M7 30 V7 H30" stroke-opacity=".6"/>
<path d="M2 2 L13 13" stroke-opacity=".8"/><rect x="11" y="11" width="5" height="5" transform="rotate(45 13.5 13.5)" fill="#d6b168"/></svg>"""

CICADA_SVG = """<svg class="cicada" viewBox="0 0 220 170" fill="none" stroke="#d6b168" stroke-linecap="round">
<g stroke-width="1.2" fill="rgba(214,177,104,.10)">
 <path d="M104 58 C70 44 22 58 8 104 C30 108 74 92 102 70 Z"/>
 <path d="M116 58 C150 44 198 58 212 104 C190 108 146 92 118 70 Z"/>
 <path d="M104 72 C80 76 50 98 44 130 C62 126 88 108 104 84 Z" fill="rgba(214,177,104,.07)"/>
 <path d="M116 72 C140 76 170 98 176 130 C158 126 132 108 116 84 Z" fill="rgba(214,177,104,.07)"/>
</g>
<g stroke-width=".6" stroke-opacity=".7">
 <path d="M100 62 C74 62 40 76 16 102"/><path d="M84 60 C60 70 40 86 28 104"/><path d="M60 58 L52 76"/><path d="M40 66 L42 86"/>
 <path d="M120 62 C146 62 180 76 204 102"/><path d="M136 60 C160 70 180 86 192 104"/><path d="M160 58 L168 76"/><path d="M180 66 L178 86"/>
 <path d="M102 78 C84 88 62 106 50 126"/><path d="M118 78 C136 88 158 106 170 126"/>
</g>
<g stroke-width="1.3" fill="rgba(140,22,22,.55)">
 <ellipse cx="110" cy="44" rx="17" ry="10"/>
 <path d="M96 52 C96 64 124 64 124 52 C124 74 120 80 110 82 C100 80 96 74 96 52 Z"/>
 <path d="M100 82 C98 110 104 136 110 152 C116 136 122 110 120 82 Z"/>
</g>
<g stroke-width=".8" stroke-opacity=".8"><path d="M102 96 H118"/><path d="M103 108 H117"/><path d="M104 120 H116"/><path d="M106 132 H114"/></g>
<circle cx="94" cy="42" r="4.2" fill="#d6b168" stroke="none"/><circle cx="126" cy="42" r="4.2" fill="#d6b168" stroke="none"/>
<path d="M104 34 C100 22 92 16 84 14 M116 34 C120 22 128 16 136 14" stroke-width="1"/>
</svg>"""


def cover_html(vol_no, vol_title):
    corners = "".join(CORNER_SVG.format(c=c) for c in ("tl", "tr", "bl", "br"))
    return f"""<div class="cover">
<div class="wm">蠱</div>
<div class="frame"></div>
{corners}
<div class="side l">春秋蟬</div><div class="side r">蠱真人</div>
<div class="inner">
 <div class="vno"><span>◇</span>บทที่ {vol_no}<span>◇</span></div>
 {CICADA_SVG}
 <div class="title">เซียนแห่งกู่</div>
 <div class="orn"><i></i>◆<i></i></div>
 <div class="vtitle">{html.escape(vol_title)}</div>
 <div class="author"><small>เขียนโดย</small>กู่เจินเหริน</div>
</div></div>"""


# ---------- ปกแบบที่ 2: พระจันทร์สีเลือดเหนือขุนเขา (ใช้กับบทที่ 2 เป็นต้นไป) ----------
COVER2_CSS = """
.c2 { page: cover; position: relative; width: 148mm; height: 210mm; overflow: hidden;
  break-after: page; -webkit-print-color-adjust: exact; print-color-adjust: exact;
  background: linear-gradient(180deg, #0b0808 0%, #1a0f0c 45%, #120b09 70%, #070505 100%);
  color: #e9dcc0; text-align: center; }
.c2 svg.art { position: absolute; inset: 0; width: 148mm; height: 210mm; }
.c2 .side { position: absolute; top: 34mm; writing-mode: vertical-rl;
  font-family: 'A-OTF Sei Kaisho CB1 Std', 'MingLiU', serif; font-size: 12.5pt; letter-spacing: .45em;
  color: rgba(214,177,104,.72); }
.c2 .side.l { left: 14mm; } .c2 .side.r { right: 14mm; }
.c2 .vno { position: absolute; top: 17mm; left: 0; right: 0; font-size: 12.5pt; font-weight: 600;
  color: #d6b168; letter-spacing: .04em; }
.c2 .vno span { color: rgba(214,177,104,.6); margin: 0 3mm; }
.c2 .block { position: absolute; top: 99mm; left: 0; right: 0; display: flex; flex-direction: column; align-items: center; }
.c2 .title { font-size: 42pt; font-weight: 800; line-height: 1.3; color: #e8c983; letter-spacing: .03em;
  text-shadow: 0 .6mm 0 #3a0d08, 0 0 5mm rgba(0,0,0,.9); }
.c2 .orn { display: flex; align-items: center; gap: 3mm; margin: 2mm 0 3mm; color: #d6b168; font-size: 7.5pt; }
.c2 .orn i { display: block; width: 22mm; border-top: .5pt solid rgba(214,177,104,.8); }
.c2 .vtitle { font-size: 15pt; font-weight: 600; color: #f3e8d2; text-shadow: 0 0 3mm rgba(0,0,0,.9); }
.c2 .author { position: absolute; bottom: 17mm; left: 0; right: 0; font-size: 12pt; color: #d8c69e; }
.c2 .author small { display: block; font-size: 8.5pt; color: rgba(214,177,104,.75); margin-bottom: .5mm; }
"""

COVER2_ART = """<svg class="art" viewBox="0 0 148 210" preserveAspectRatio="none">
<defs>
 <radialGradient id="moon" cx="45%" cy="40%" r="60%">
  <stop offset="0" stop-color="#e0703f"/><stop offset=".55" stop-color="#a8261a"/><stop offset="1" stop-color="#5e0e0b"/>
 </radialGradient>
 <radialGradient id="halo"><stop offset=".45" stop-color="rgba(170,35,25,.55)"/><stop offset="1" stop-color="rgba(170,35,25,0)"/></radialGradient>
 <linearGradient id="mist" x1="0" x2="0" y1="0" y2="1">
  <stop offset="0" stop-color="rgba(200,170,140,0)"/><stop offset=".5" stop-color="rgba(200,170,140,.10)"/><stop offset="1" stop-color="rgba(200,170,140,0)"/>
 </linearGradient>
 <linearGradient id="river" x1="0" x2="0" y1="0" y2="1">
  <stop offset="0" stop-color="rgba(226,194,126,.08)"/><stop offset="1" stop-color="rgba(226,194,126,.45)"/>
 </linearGradient>
</defs>
<!-- พระจันทร์สีเลือด -->
<circle cx="74" cy="62" r="46" fill="url(#halo)"/>
<circle cx="74" cy="62" r="29" fill="url(#moon)"/>
<circle cx="74" cy="62" r="29" fill="none" stroke="rgba(226,194,126,.85)" stroke-width=".35"/>
<circle cx="74" cy="62" r="31.5" fill="none" stroke="rgba(226,194,126,.35)" stroke-width=".18" stroke-dasharray=".6 1.2"/>
<text x="74" y="73" text-anchor="middle" font-family="A-OTF Sei Kaisho CB1 Std, MingLiU, serif" font-size="34" fill="rgba(40,4,4,.42)">魔</text>
<!-- เมฆพาดพระจันทร์ -->
<g fill="none" stroke="rgba(30,8,6,.6)" stroke-linecap="round">
 <path d="M36 70 C48 67 58 71 70 69 S92 66 104 70" stroke-width="1.3"/>
 <path d="M52 77 C62 75 74 79 86 76 S100 75 112 78" stroke-width=".9"/>
</g>
<g fill="none" stroke="rgba(214,177,104,.55)" stroke-width=".22" stroke-linecap="round">
 <path d="M36 68.9 C48 65.9 58 69.9 70 67.9 S92 64.9 104 68.9"/>
 <path d="M52 76.3 C62 74.3 74 78.3 86 75.3 S100 74.3 112 77.3"/>
</g>
<!-- นกบินผ่าน -->
<g fill="none" stroke="rgba(214,177,104,.7)" stroke-width=".3" stroke-linecap="round">
 <path d="M101 40 q1.4 -1.2 2.8 0 q1.4 -1.2 2.8 0"/><path d="M108 45 q1 -.9 2 0 q1 -.9 2 0"/><path d="M96 46.5 q.8 -.7 1.6 0 q.8 -.7 1.6 0"/>
</g>
<g transform="translate(0 6)">
<!-- ภูเขาชั้นไกล -->
<path d="M7 150 L18 138 L26 143 L38 124 L47 136 L56 131 L66 142 L78 128 L88 139 L98 121 L110 135 L120 129 L131 140 L141 133 V210 H7 Z" fill="#2b1311"/>
<path d="M7 150 L18 138 L26 143 L38 124 L47 136 L56 131 L66 142 L78 128 L88 139 L98 121 L110 135 L120 129 L131 140 L141 133" fill="none" stroke="rgba(214,177,104,.35)" stroke-width=".25"/>
<rect x="7" y="136" width="134" height="16" fill="url(#mist)"/>
<!-- แม่น้ำคดเคี้ยว -->
<path d="M83.5 145 C80 150 87 153 82 158 S72 166 79 172 S94 182 88 196 L95 210 H104 C99 198 110 186 97 175 S86 166 90 160 S87 150 84.5 145 Z" fill="url(#river)"/>
<!-- ภูเขาชั้นกลาง -->
<path d="M7 166 C12 160 16 152 22 146 C26 152 28 156 33 158 C38 150 42 141 48 136 C53 145 56 152 62 156 L70 162 C66 172 62 186 60 210 H7 Z" fill="#170c0a"/>
<path d="M141 160 C136 154 131 147 126 140 C121 148 118 152 113 155 C109 150 105 146 101 145 C98 152 96 158 93 164 L96 176 L141 182 Z" fill="#170c0a"/>
<path d="M7 166 C12 160 16 152 22 146 C26 152 28 156 33 158 C38 150 42 141 48 136 C53 145 56 152 62 156 L70 162" fill="none" stroke="rgba(214,177,104,.6)" stroke-width=".3"/>
<path d="M141 160 C136 154 131 147 126 140 C121 148 118 152 113 155 C109 150 105 146 101 145 C98 152 96 158 93 164" fill="none" stroke="rgba(214,177,104,.6)" stroke-width=".3"/>
<!-- หน้าผาใกล้ + ร่างคนยืนมองพระจันทร์ -->
<path d="M7 210 V172 C14 170 20 166 26 160 L31 157 C33 162 36 170 44 176 C56 184 66 192 74 210 Z" fill="#0a0606"/>
<path d="M141 210 V178 C132 176 124 180 116 186 C108 192 102 200 98 210 Z" fill="#0a0606"/>
<path d="M7 172 C14 170 20 166 26 160 L31 157 C33 162 36 170 44 176 C56 184 66 192 74 210" fill="none" stroke="rgba(214,177,104,.75)" stroke-width=".32"/>
<path d="M141 178 C132 176 124 180 116 186 C108 192 102 200 98 210" fill="none" stroke="rgba(214,177,104,.55)" stroke-width=".28"/>
<g transform="translate(29.2 146.6)">
 <path d="M1.2 0 a1 1 0 1 1 .01 0 Z M.4 2 C-.2 4 -.6 7 -1.2 10.6 L3.4 10.6 C3 7.5 2.6 4.4 2 2 Z M2.1 2.4 L5.2 7.8" fill="#050303" stroke="rgba(214,177,104,.8)" stroke-width=".2"/>
</g>
</g>
<!-- กรอบตัดมุม -->
<path d="M14 7 H134 L141 14 V196 L134 203 H14 L7 196 V14 Z" fill="none" stroke="rgba(214,177,104,.8)" stroke-width=".28"/>
<path d="M15.5 9 H132.5 L139 15.5 V194.5 L132.5 201 H15.5 L9 194.5 V15.5 Z" fill="none" stroke="rgba(214,177,104,.4)" stroke-width=".15"/>
<g fill="#d6b168"><rect x="72.6" y="5.6" width="2.8" height="2.8" transform="rotate(45 74 7)"/>
 <rect x="72.6" y="201.6" width="2.8" height="2.8" transform="rotate(45 74 203)"/>
 <rect x="5.6" y="103.6" width="2.8" height="2.8" transform="rotate(45 7 105)"/>
 <rect x="139.6" y="103.6" width="2.8" height="2.8" transform="rotate(45 141 105)"/></g>
</svg>"""


def cover2_html(vol_no, vol_title):
    return f"""<div class="c2">
{COVER2_ART}
<div class="side l">第{'一二三四五六七八九十'[int(vol_no)-1] if vol_no.isdigit() and 0 < int(vol_no) <= 10 else vol_no}卷</div>
<div class="side r">蠱真人</div>
<div class="vno"><span>◇</span>บทที่ {vol_no}<span>◇</span></div>
<div class="block">
 <div class="title">เซียนแห่งกู่</div>
 <div class="orn"><i></i>◆<i></i></div>
 <div class="vtitle">{html.escape(vol_title)}</div>
</div>
<div class="author"><small>เขียนโดย</small>กู่เจินเหริน</div>
</div>"""


def any_cover(vol_no, vol_title):
    return cover_html(vol_no, vol_title) if vol_no == "1" else cover2_html(vol_no, vol_title)


def build_html(chapters, pages, vol_no, vol_title):
    toc = []
    for n, title, _ in chapters:
        pg = str(pages.get(n, 0)) if pages else "000"
        toc.append(f'<li><a href="#ch{n}"><span class="n">ตอนที่ {n}</span>'
                   f'<span class="t">{html.escape(title)}</span><span class="dots"></span>'
                   f'<span class="p">{pg}</span></a></li>')
    chs = []
    for n, title, md in chapters:
        chs.append(f'<section class="chapter" id="ch{n}">'
                   f'<h2><span class="cn">ตอนที่ {n}</span><span class="ct">{html.escape(title)}</span></h2>'
                   f'{body_html(md)}</section>')
    return f"""<!doctype html><html lang="th"><head><meta charset="utf-8">
<title>เซียนแห่งกู่ บทที่ {vol_no}</title>
<style>
@page {{ size: A5; margin: 18mm 15mm 20mm 15mm;
  @bottom-center {{ content: counter(page); font-family: 'Noto Serif Thai'; font-size: 9pt; color: #555; }} }}
@page front {{ @bottom-center {{ content: none; }} }}
html {{ font-family: 'Noto Serif Thai', serif; font-size: 11pt; line-height: 1.75; color: #111; }}
body {{ margin: 0; }}
.toc {{ page: front; }}
{COVER_CSS}
{COVER2_CSS}
.toc {{ break-after: page; }}
.toc h1 {{ text-align: center; font-size: 18pt; margin: 0 0 6mm; }}
.toc ol {{ list-style: none; padding: 0; margin: 0; font-size: 9.5pt; line-height: 1.6; }}
.toc a {{ display: flex; color: inherit; text-decoration: none; align-items: baseline; }}
.toc .n {{ flex: none; width: 19mm; }}
.toc .t {{ flex: 0 1 auto; overflow: hidden; white-space: nowrap; text-overflow: ellipsis; }}
.toc .dots {{ flex: 1 1 4mm; border-bottom: 1px dotted #888; margin: 0 2mm; min-width: 4mm; }}
.toc .p {{ flex: none; width: 9mm; text-align: right; font-variant-numeric: tabular-nums; }}
.chapter {{ break-before: page; }}
.chapter h2 {{ text-align: center; margin: 10mm 0 8mm; font-weight: 700; line-height: 1.5; }}
.chapter h2 .cn {{ display: block; font-size: 11pt; font-weight: 500; color: #555; }}
.chapter h2 .ct {{ display: block; font-size: 16pt; }}
.chapter p {{ font-family: 'Cordia New', 'Noto Serif Thai', serif; font-size: 15.5pt; line-height: 1.55;
  margin: 0 0 .3em; text-indent: 1.5em; text-align: left; }}
p.sep {{ display: flex; justify-content: center; gap: 2.2em; text-indent: 0; margin: 1.3em 0;
  color: #777; font-size: 10pt; font-family: 'Noto Serif Thai', serif; }}
</style></head><body>
{any_cover(vol_no, vol_title)}
<div class="toc"><h1>สารบัญ</h1><ol>{''.join(toc)}</ol></div>
{''.join(chs)}
</body></html>"""


def render(html_text, work, name):
    hp = work / f"{name}.html"
    pp = work / f"{name}.pdf"
    hp.write_text(html_text, encoding="utf-8")
    if pp.exists():
        pp.unlink()
    subprocess.run([EDGE, "--headless", "--disable-gpu", "--no-pdf-header-footer",
                    "--generate-pdf-document-outline", f"--print-to-pdf={pp}",
                    hp.as_uri()], check=True, timeout=1800,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return pp


def chapter_pages(pdf):
    r = PdfReader(str(pdf))
    pages = {}

    def walk(items):
        for it in items:
            if isinstance(it, list):
                walk(it)
                continue
            m = re.search(r"ตอนที่\s*(\d+)", it.title)
            if m:
                pages[int(m.group(1))] = r.get_destination_page_number(it) + 1
    walk(r.outline)
    return pages, len(r.pages)


def main():
    if len(sys.argv) != 5:
        sys.exit(__doc__)
    first, last, vol_no, vol_title = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3], sys.argv[4]
    chapters = sorted(c for c in (parse(f) for f in SRC.glob("*.md")) if first <= c[0] <= last)
    missing = sorted(set(range(first, last + 1)) - {c[0] for c in chapters})
    if missing:
        sys.exit(f"missing chapters: {missing}")
    work = Path(tempfile.mkdtemp(prefix="book_"))
    p1 = render(build_html(chapters, None, vol_no, vol_title), work, "pass1")
    pages, total = chapter_pages(p1)
    print("pass1 pages", total, "chapters found", len(pages))
    p2 = render(build_html(chapters, pages, vol_no, vol_title), work, "pass2")
    pages2, total2 = chapter_pages(p2)
    print("pass2 pages", total2, "toc consistent", pages == pages2)
    final = OUT_DIR / f"เซียนแห่งกู่ บทที่ {vol_no}.pdf"
    w = PdfWriter(clone_from=str(p2))
    w.add_metadata({"/Title": f"เซียนแห่งกู่ บทที่ {vol_no} {vol_title}", "/Author": "กู่เจินเหริน"})
    with open(final, "wb") as f:
        w.write(f)
    print("wrote", final)
    print("work dir", work)


if __name__ == "__main__":
    main()

"""สร้าง EPUB 3 รวมเล่ม เซียนแห่งกู่ จากไฟล์ใน export/

ใช้งาน:
    python build_epub.py <ตอนแรก> <ตอนสุดท้าย> <เลขบท> "<ชื่อบท>"
ตัวอย่าง:
    python build_epub.py 1 199 1 "ธรรมชาติของมารร้ายไม่แปรเปลี่ยน"
    python build_epub.py 200 405 2 "มารร้ายออกจากภูเขา"

ใช้เนื้อหาและดีไซน์ปกชุดเดียวกับ ../pdf/build_book.py
ภาพปกเรนเดอร์ด้วย Chromium (Edge/Chrome/Playwright) แล้วแปลงเป็น JPG ด้วย Pillow
ไม่ฝังฟอนต์: แอปอ่านจะใช้ฟอนต์ไทยของเครื่อง
"""
import html, sys, subprocess, tempfile, uuid, zipfile, io, datetime
from pathlib import Path
from PIL import Image

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "pdf"))
import build_book as bb  # noqa: E402

OUT_DIR = HERE
AUTHOR = "กู่เจินเหริน"
BOOK = "เซียนแห่งกู่"

CSS = """
@charset "utf-8";
body { margin: 0 4%; line-height: 1.75; text-align: left; }
p { margin: 0 0 .6em; text-indent: 1.5em; }
p.sep { text-align: center; text-indent: 0; margin: 1.4em 0; color: #888; word-spacing: 1.6em; }
h1.chapter { text-align: center; margin: 2.5em 0 1.6em; line-height: 1.5; font-size: 1.35em; font-weight: bold; }
h1.chapter .cn { display: block; font-size: .7em; font-weight: normal; color: #777; margin-bottom: .2em; }
h1.chapter .ct { display: block; }
.titlepage { text-align: center; margin-top: 25%; }
.titlepage .t { font-size: 2.2em; font-weight: bold; margin: 0; text-indent: 0; }
.titlepage .v { font-size: 1.1em; margin: 1.2em 0 .2em; text-indent: 0; color: #8a5a1a; }
.titlepage .vt { font-size: 1.3em; font-weight: bold; margin: 0; text-indent: 0; }
.titlepage .a { margin-top: 3em; text-indent: 0; color: #555; }
nav ol { list-style: none; padding-left: 0; }
nav li { margin: .3em 0; }
nav a { text-decoration: none; }
.cover { margin: 0; padding: 0; text-align: center; }
.cover img { max-width: 100%; max-height: 100%; }
"""


def xhtml(title, body, extra_ns=""):
    return f"""<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"{extra_ns} xml:lang="th" lang="th">
<head><meta charset="utf-8"/><title>{html.escape(title)}</title>
<link rel="stylesheet" type="text/css" href="style.css"/></head>
<body>
{body}
</body></html>"""


def render_cover(vol_no, vol_title, work):
    """เรนเดอร์ปกจากดีไซน์เดียวกับ PDF เป็น JPG 1600x2270"""
    page = f"""<!doctype html><html lang="th"><head><meta charset="utf-8"><style>
html, body {{ margin: 0; padding: 0; background: #0b0808; font-family: 'Noto Serif Thai', serif; }}
{bb.COVER_CSS}
{bb.COVER2_CSS}
</style></head><body>{bb.any_cover(vol_no, vol_title)}</body></html>"""
    hp = work / "cover.html"
    png = work / "cover.png"
    hp.write_text(page, encoding="utf-8")
    scale = 1600 / (148 / 25.4 * 96)
    subprocess.run([bb.EDGE, "--headless", "--disable-gpu", "--hide-scrollbars",
                    f"--force-device-scale-factor={scale:.4f}", "--window-size=560,794",
                    f"--screenshot={png}", hp.as_uri()], check=True, timeout=300,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    img = Image.open(png).convert("RGB")
    w = img.width
    img = img.crop((0, 0, w, round(w * 210 / 148)))
    buf = io.BytesIO()
    img.save(buf, "JPEG", quality=90, optimize=True)
    return buf.getvalue(), img.size


def build(first, last, vol_no, vol_title):
    chapters = sorted(c for c in (bb.parse(f) for f in bb.SRC.glob("*.md")) if first <= c[0] <= last)
    missing = sorted(set(range(first, last + 1)) - {c[0] for c in chapters})
    if missing:
        sys.exit(f"missing chapters: {missing}")

    work = Path(tempfile.mkdtemp(prefix="epub_"))
    cover_jpg, size = render_cover(vol_no, vol_title, work)
    full_title = f"{BOOK} บทที่ {vol_no} {vol_title}"
    book_id = f"urn:uuid:{uuid.uuid5(uuid.NAMESPACE_URL, 'gu-zhen-ren-th-vol-' + vol_no)}"
    modified = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    files = {}  # path inside OEBPS -> bytes/str
    files["style.css"] = CSS
    files["images/cover.jpg"] = cover_jpg
    files["cover.xhtml"] = xhtml(BOOK, f'<div class="cover"><img src="images/cover.jpg" alt="{html.escape(full_title)}"/></div>')
    files["title.xhtml"] = xhtml(full_title, f"""<div class="titlepage">
<p class="t">{BOOK}</p>
<p class="v">บทที่ {vol_no}</p>
<p class="vt">{html.escape(vol_title)}</p>
<p class="a">โดย {AUTHOR}</p>
</div>""")

    toc_items = []
    for n, title, md in chapters:
        name = f"ch{n:04d}.xhtml"
        full = f"ตอนที่ {n} {title}"
        files[name] = xhtml(full, f'<h1 class="chapter"><span class="cn">ตอนที่ {n}</span>'
                                  f'<span class="ct">{html.escape(title)}</span></h1>\n{bb.body_html(md)}')
        toc_items.append((name, full))

    nav_li = "\n".join(f'<li><a href="{f}">{html.escape(t)}</a></li>' for f, t in toc_items)
    files["nav.xhtml"] = xhtml("สารบัญ", f"""<nav epub:type="toc" id="toc"><h1>สารบัญ</h1>
<ol>
{nav_li}
</ol></nav>
<nav epub:type="landmarks" hidden=""><ol>
<li><a epub:type="cover" href="cover.xhtml">ปก</a></li>
<li><a epub:type="toc" href="nav.xhtml">สารบัญ</a></li>
<li><a epub:type="bodymatter" href="{toc_items[0][0]}">เริ่มอ่าน</a></li>
</ol></nav>""")

    ncx_points = "\n".join(
        f'<navPoint id="np{i}" playOrder="{i}"><navLabel><text>{html.escape(t)}</text></navLabel>'
        f'<content src="{f}"/></navPoint>' for i, (f, t) in enumerate(toc_items, 1))
    files["toc.ncx"] = f"""<?xml version="1.0" encoding="utf-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1" xml:lang="th">
<head><meta name="dtb:uid" content="{book_id}"/></head>
<docTitle><text>{html.escape(full_title)}</text></docTitle>
<navMap>
{ncx_points}
</navMap></ncx>"""

    manifest = [
        '<item id="css" href="style.css" media-type="text/css"/>',
        '<item id="cover-image" href="images/cover.jpg" media-type="image/jpeg" properties="cover-image"/>',
        '<item id="cover" href="cover.xhtml" media-type="application/xhtml+xml"/>',
        '<item id="title" href="title.xhtml" media-type="application/xhtml+xml"/>',
        '<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>',
        '<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>',
    ]
    spine = ['<itemref idref="cover" linear="yes"/>', '<itemref idref="title"/>', '<itemref idref="nav"/>']
    for f, _ in toc_items:
        cid = f[:-6]
        manifest.append(f'<item id="{cid}" href="{f}" media-type="application/xhtml+xml"/>')
        spine.append(f'<itemref idref="{cid}"/>')

    opf = f"""<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid" xml:lang="th">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:identifier id="bookid">{book_id}</dc:identifier>
<dc:title id="t1">{html.escape(full_title)}</dc:title>
<dc:creator id="c1">{AUTHOR}</dc:creator>
<dc:language>th</dc:language>
<meta property="belongs-to-collection" id="series">{BOOK}</meta>
<meta refines="#series" property="collection-type">series</meta>
<meta refines="#series" property="group-position">{vol_no}</meta>
<meta property="dcterms:modified">{modified}</meta>
<meta name="cover" content="cover-image"/>
</metadata>
<manifest>
{chr(10).join(manifest)}
</manifest>
<spine toc="ncx">
{chr(10).join(spine)}
</spine>
</package>"""

    container = """<?xml version="1.0" encoding="utf-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>"""

    out = OUT_DIR / f"{BOOK} บทที่ {vol_no}.epub"
    with zipfile.ZipFile(out, "w") as z:
        z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip", compress_type=zipfile.ZIP_STORED)
        z.writestr("META-INF/container.xml", container, compress_type=zipfile.ZIP_DEFLATED)
        z.writestr("OEBPS/content.opf", opf, compress_type=zipfile.ZIP_DEFLATED)
        for name, data in files.items():
            comp = zipfile.ZIP_STORED if name.endswith(".jpg") else zipfile.ZIP_DEFLATED
            z.writestr("OEBPS/" + name, data, compress_type=comp)
    (work / "cover.jpg").write_bytes(cover_jpg)
    print(f"wrote {out}  chapters={len(chapters)} cover={size} work={work}")


if __name__ == "__main__":
    if len(sys.argv) != 5:
        sys.exit(__doc__)
    build(int(sys.argv[1]), int(sys.argv[2]), sys.argv[3], sys.argv[4])

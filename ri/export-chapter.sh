#!/usr/bin/env bash
# Export ตอนนิยายทั้งเรื่องจาก Supabase ออกมาเป็นไฟล์ .md ทีละตอน
# วางไฟล์นี้ไว้ที่ไหนก็ได้ (ไม่จำเป็นต้องอยู่ในโปรเจกต์)
# ใช้: bash export-chapter.sh <novel_id> [โฟลเดอร์ปลายทาง]
# ได้ draft ด้วย: INCLUDE_DRAFTS=1 bash export-chapter.sh <novel_id>
set -euo pipefail

if [ $# -lt 1 ]; then
  echo "ใช้: $0 <novel_id> [output-folder]" >&2
  exit 1
fi

NOVEL_ID="$1"

# โฟลเดอร์ที่ไฟล์สคริปต์นี้อยู่ (ไม่ว่าจะรันจากที่ไหน)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# โฟลเดอร์โปรเจกต์ — แก้ตรงนี้ถ้าย้ายโปรเจกต์ หรือส่ง PROJECT_DIR=... ตอนรัน
PROJECT_DIR="${PROJECT_DIR:-/e/My_personal_project/novel-reader-web}"
ENV_FILE="${ENV_FILE:-$PROJECT_DIR/.env.local}"

# ไฟล์ export ไปอยู่ข้าง ๆ สคริปต์ (หรือกำหนดเองด้วย argument ที่ 2)
OUTDIR="${2:-$SCRIPT_DIR/export/$NOVEL_ID}"

if [ ! -f "$ENV_FILE" ]; then
  echo "ไม่พบ $ENV_FILE — ตรวจ PROJECT_DIR ในสคริปต์" >&2
  exit 1
fi

# อ่านค่าจาก .env.local (ตัด \r ของ Windows และเครื่องหมายคำพูดที่ครอบอยู่ออก)
get_env() {
  grep -E "^$1=" "$ENV_FILE" | head -n 1 | cut -d= -f2- | tr -d '\r' | sed -E 's/^"(.*)"$/\1/'
}

SUPABASE_URL=$(get_env NEXT_PUBLIC_SUPABASE_URL)

if [ "${INCLUDE_DRAFTS:-0}" = "1" ]; then
  KEY=$(get_env SUPABASE_SERVICE_ROLE_KEY)   # ข้าม RLS → เห็น draft ด้วย
  echo "⚠ ใช้ service role key (รวมตอน draft)"
else
  KEY=$(get_env NEXT_PUBLIC_SUPABASE_ANON_KEY) # ตาม RLS → เห็นเฉพาะ published
fi

if [ -z "$SUPABASE_URL" ] || [ -z "$KEY" ]; then
  echo "อ่านค่า Supabase จาก $ENV_FILE ไม่ได้" >&2
  exit 1
fi

# 1) ดึงทุกตอนของนิยายเรื่องนี้ เรียงตามเลขตอน
#    volume:volumes(...) = join ตาราง volumes (บท) ผ่าน chapters.volume_id (null = ไม่มีบท)
json=$(curl -fsS \
  -H "apikey: $KEY" \
  "$SUPABASE_URL/rest/v1/chapters?novel_id=eq.$NOVEL_ID&select=chapter_number,title,content,publication_status,volume:volumes(volume_number,title)&order=chapter_number.asc")

count=$(printf '%s' "$json" | jq 'length')
if [ "$count" -eq 0 ]; then
  echo "ไม่พบตอนของนิยาย $NOVEL_ID (id ผิด หรือยังไม่มีตอนที่ published)" >&2
  exit 1
fi

mkdir -p "$OUTDIR"

# 2) jq -c '.[]' = แตก array ออกเป็น object ละบรรทัด (newline ใน content ถูก escape เป็น \n จึงไม่แตกบรรทัด)
printf '%s' "$json" | jq -c '.[]' | while IFS= read -r row; do
  num=$(jq -r '.chapter_number + 0' <<< "$row")
  title=$(jq -r '.title' <<< "$row")
  status=$(jq -r '.publication_status' <<< "$row")
  # บท: อ้างด้วยเลขบท (id ย้ายข้ามฐานข้อมูลไม่ได้) — ไม่มีบท = เว้นว่าง
  vol_num=$(jq -r '(.volume.volume_number // empty) + 0' <<< "$row")
  vol_title=$(jq -r '.volume.title // empty' <<< "$row")

  # ชื่อไฟล์ = เลขตอน เติม 0 ให้ครบ 3 หลัก + ทศนิยมเฉพาะเมื่อมี (1 → 001, 1.5 → 001.5)
  # ให้ตรงกับ export-chapter.ps1 — %03d ใช้กับทศนิยมไม่ได้
  int_part="${num%%.*}"
  frac=""
  [[ "$num" == *.* ]] && frac=".${num#*.}"
  file=$(printf '%s/%03d%s.md' "$OUTDIR" "$((10#$int_part))" "$frac")

  # 3) เขียนไฟล์: ส่วนหัว ### ... ### (รูปแบบเดียวกับ export-chapter.ps1 / import-chapter.ps1) + เนื้อหาตรงจาก DB
  {
    echo "###"
    echo "chapter_number: $num"
    echo "title: $title"
    echo "status: $status"
    echo "volume_number: $vol_num"
    echo "volume_title: $vol_title"
    echo "###"
    jq -r '.content' <<< "$row" | tr -d '\r'   # jq บน Windows เขียน CRLF → ให้เป็น LF เหมือน export-chapter.ps1
  } > "$file"

  echo "✓ ตอนที่ $num: $title${vol_num:+ [บท $vol_num]} → $file"
done

echo "เสร็จ: $count ตอน → $OUTDIR"
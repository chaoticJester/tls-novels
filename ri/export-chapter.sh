#!/usr/bin/env bash
# Export ตอนนิยายทั้งเรื่องจาก Supabase ออกมาเป็นไฟล์ .md ทีละตอน
# วางไฟล์นี้ไว้ที่ไหนก็ได้ (ไม่จำเป็นต้องอยู่ในโปรเจกต์)
# ใช้: bash export-chapters.sh <novel_id> [โฟลเดอร์ปลายทาง]
# ได้ draft ด้วย: INCLUDE_DRAFTS=1 bash export-chapters.sh <novel_id>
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
json=$(curl -fsS \
  -H "apikey: $KEY" \
  "$SUPABASE_URL/rest/v1/chapters?novel_id=eq.$NOVEL_ID&select=chapter_number,title,content,publication_status&order=chapter_number.asc")

count=$(printf '%s' "$json" | jq 'length')
if [ "$count" -eq 0 ]; then
  echo "ไม่พบตอนของนิยาย $NOVEL_ID (id ผิด หรือยังไม่มีตอนที่ published)" >&2
  exit 1
fi

mkdir -p "$OUTDIR"

# 2) jq -c '.[]' = แตก array ออกเป็น object ละบรรทัด (newline ใน content ถูก escape เป็น \n จึงไม่แตกบรรทัด)
printf '%s' "$json" | jq -c '.[]' | while IFS= read -r row; do
  num=$(jq -r '.chapter_number' <<< "$row")
  title=$(jq -r '.title' <<< "$row")
  status=$(jq -r '.publication_status' <<< "$row")
  file=$(printf '%s/%03d.md' "$OUTDIR" "$num")   # ใช้เลขตอนเป็นชื่อไฟล์ (ชื่อตอนอาจมี : ? ที่ Windows ห้ามใช้)

  # 3) เขียนไฟล์: ส่วนหัว (front matter) + เนื้อหาต้นฉบับตรงจาก DB
  {
    echo "---"
    echo "chapter_number: $num"
    echo "title: $title"
    echo "status: $status"
    echo "---"
    jq -r '.content' <<< "$row"
  } > "$file"

  echo "✓ ตอนที่ $num: $title → $file"
done

echo "เสร็จ: $count ตอน → $OUTDIR"
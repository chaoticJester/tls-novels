<#
.SYNOPSIS
  Export ตอนนิยายจาก Supabase ออกมาเป็นไฟล์ .md ทีละตอน
.EXAMPLE
  .\export-chapter.ps1 -NovelId abc-123
  (ทั้งเรื่อง)
.EXAMPLE
  .\export-chapter.ps1 -NovelId abc-123 -Chapters 100-115
  (ตอน 100 ถึง 115)
.EXAMPLE
  .\export-chapter.ps1 -NovelId abc-123 -Chapters 11,13
  (ตอน 11 และ 13)
.EXAMPLE
  .\export-chapter.ps1 -NovelId abc-123 -Chapters 1-5,8,10.5 -IncludeDrafts
  (ผสมกันได้ รวม draft ด้วย)
#>
param(
    [Parameter(Mandatory)]
    [string]$NovelId,

    # ตอนที่ต้องการ: 100-115 = ช่วง, 11,13 = เฉพาะตอน, ผสมกันได้ เช่น 1-5,8 (ไม่ใส่ = ทั้งเรื่อง)
    [string[]]$Chapters,

    # ที่เก็บไฟล์ export (ไม่ใส่ = โฟลเดอร์ export ข้าง ๆ สคริปต์)
    [string]$OutDir,

    # โฟลเดอร์โปรเจกต์ — แก้ตรงนี้ถ้าย้ายโปรเจกต์ หรือส่ง -ProjectDir ตอนรัน
    [string]$ProjectDir = 'E:\My_personal_project\novel-reader-web',

    # ใส่สวิตช์นี้ = ใช้ service role key เพื่อดึงตอน draft ด้วย
    [switch]$IncludeDrafts
)

$ErrorActionPreference = 'Stop'
$inv = [Globalization.CultureInfo]::InvariantCulture   # ให้ทศนิยมใช้ "." เสมอ

# ---------- ฟังก์ชัน: แปลง "100-115,11,13" เป็นตัวกรองของ PostgREST ----------
# ผลลัพธ์: Filter = "or=(...)" สำหรับต่อท้าย URL, Singles = ตอนเดี่ยว ๆ ที่ขอ (ไว้เช็กว่าหาเจอไหม)
function ConvertTo-ChapterFilter([string[]]$Spec) {
    $num     = '\d+(?:\.\d{1,2})?'          # เลขตอน: จำนวนเต็ม หรือทศนิยมไม่เกิน 2 ตำแหน่ง
    $singles = @()

    # -Chapters 11,13 (ไม่ใส่คำพูด) จะมาเป็น array → ต่อกลับด้วย , แล้วค่อยแยก
    $conds = foreach ($token in (($Spec -join ',') -split ',')) {
        $t = $token.Trim()
        if (-not $t) { continue }

        if ($t -match "^($num)\s*-\s*($num)$") {
            # แบบช่วง: 100-115 → ตอน >= 100 และ <= 115
            $a = [decimal]::Parse($Matches[1], $inv)
            $b = [decimal]::Parse($Matches[2], $inv)
            if ($a -gt $b) { throw "ช่วง '$t' ผิด: ตัวแรกต้องไม่มากกว่าตัวหลัง" }
            "and(chapter_number.gte.$($a.ToString($inv)),chapter_number.lte.$($b.ToString($inv)))"
        }
        elseif ($t -match "^$num$") {
            # แบบตอนเดียว: 11 → ตอน = 11
            $n = [decimal]::Parse($t, $inv)
            $singles += $n
            "chapter_number.eq.$($n.ToString($inv))"
        }
        else {
            throw "อ่านเลขตอน '$t' ไม่ออก (ตัวอย่างที่ถูก: 100-115 หรือ 11,13)"
        }
    }

    if (-not $conds) { throw 'ใส่ -Chapters แล้วแต่ไม่มีเลขตอน' }

    [pscustomobject]@{
        Filter  = 'or=(' + ($conds -join ',') + ')'   # เงื่อนไขทั้งหมดเชื่อมกันด้วย "หรือ"
        Singles = $singles
    }
}

# ---------- 1) อ่านค่าจาก .env.local ของโปรเจกต์ ----------
$envFile = Join-Path $ProjectDir '.env.local'
if (-not (Test-Path $envFile)) {
    throw "ไม่พบ $envFile — ตรวจ -ProjectDir"
}

function Get-EnvValue([string]$Name) {
    $line = Get-Content $envFile |
        Where-Object { $_ -match "^$Name=" } |
        Select-Object -First 1
    if (-not $line) { return $null }
    return ($line -replace "^$Name=", '').Trim().Trim('"')
}

$supabaseUrl = Get-EnvValue 'NEXT_PUBLIC_SUPABASE_URL'

if ($IncludeDrafts) {
    Write-Warning 'ใช้ service role key (รวมตอน draft)'
    $key = Get-EnvValue 'SUPABASE_SERVICE_ROLE_KEY'      # ข้าม RLS
} else {
    $key = Get-EnvValue 'NEXT_PUBLIC_SUPABASE_ANON_KEY'  # ตาม RLS → เฉพาะ published
}

if (-not $supabaseUrl -or -not $key) {
    throw "อ่านค่า Supabase จาก $envFile ไม่ได้"
}

# ---------- 2) สร้าง query (ตรวจ -Chapters ก่อนสร้างโฟลเดอร์ ถ้าพิมพ์ผิดจะได้ไม่มีโฟลเดอร์ว่างค้าง) ----------
$params = @("novel_id=eq.$NovelId")

$chapterFilter = $null
if ($Chapters) {
    $chapterFilter = ConvertTo-ChapterFilter $Chapters
    $params += $chapterFilter.Filter
    Write-Host "เลือกตอน: $($Chapters -join ',')" -ForegroundColor Cyan
}

# volume:volumes(...) = join ตาราง volumes (บท) ผ่าน chapters.volume_id → ได้เลขบท + ชื่อบท (null = ไม่มีบท)
$params += 'select=chapter_number,title,content,publication_status,volume:volumes(volume_number,title)'
$params += 'order=chapter_number.asc'
$query = $params -join '&'

# ---------- 3) กำหนดโฟลเดอร์ปลายทาง ----------
if (-not $OutDir) {
    $OutDir = Join-Path $PSScriptRoot "export\$NovelId"
}
$OutDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutDir)
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

# ---------- 4) ดึงตอนจาก Supabase ----------
# Invoke-RestMethod ส่ง JSON array ออกมาเป็น "ก้อนเดียว" → รับใส่ตัวแปรก่อน แล้วค่อย @($ตัวแปร)
$response = Invoke-RestMethod -Uri "$supabaseUrl/rest/v1/chapters?$query" -Headers @{ apikey = $key }
$rows = @($response)

if ($rows.Count -eq 0) {
    $hint = if ($Chapters) { 'ไม่มีตอนตามที่ระบุ' } else { 'id ผิด หรือยังไม่มีตอนที่ published' }
    throw "ไม่พบตอนของนิยาย $NovelId ($hint — ถ้าเป็นตอน draft ให้ใส่ -IncludeDrafts)"
}

# เตือนถ้าตอนเดี่ยว ๆ ที่ขอไว้หาไม่เจอ (เช่น ขอ 11,13 แต่ไม่มีตอน 13)
if ($chapterFilter) {
    $found = $rows | ForEach-Object { [decimal]$_.chapter_number }
    foreach ($n in $chapterFilter.Singles) {
        if ($found -notcontains $n) {
            Write-Warning "ไม่พบตอนที่ $($n.ToString($inv))"
        }
    }
}

# ---------- 5) เขียนไฟล์ทีละตอน ----------
$utf8NoBom = New-Object System.Text.UTF8Encoding $false

foreach ($ch in $rows) {
    # เลขตอนเป็นทศนิยมได้ (1.5, 10.25) → ห้ามแปลงเป็น [int] เพราะจะปัดจนชื่อไฟล์ชนกัน
    # '000.##' = จำนวนเต็มเติม 0 ให้ครบ 3 หลัก + ทศนิยมเฉพาะเมื่อมี: 1 → 001, 1.5 → 001.5
    $num  = [decimal]$ch.chapter_number
    $file = Join-Path $OutDir ($num.ToString('000.##', $inv) + '.md')

    # บท (volume): อ้างด้วยเลขบท ไม่ใช้ id เพราะ id ย้ายข้ามฐานข้อมูลไม่ได้ — ไม่มีบท = เว้นว่าง
    $volNum = ''; $volTitle = ''
    if ($ch.volume) {
        $volNum   = ([decimal]$ch.volume.volume_number).ToString($inv)
        $volTitle = $ch.volume.title
    }

    $text = @(
        '###'
        "chapter_number: $($num.ToString($inv))"
        "title: $($ch.title)"
        "status: $($ch.publication_status)"
        "volume_number: $volNum"
        "volume_title: $volTitle"
        '###'
        $ch.content
    ) -join "`n"

    [System.IO.File]::WriteAllText($file, $text + "`n", $utf8NoBom)
    $volLabel = if ($volNum) { " [บท $volNum]" } else { '' }
    Write-Host "✓ ตอนที่ $($num.ToString($inv)): $($ch.title)$volLabel → $file"
}

Write-Host "เสร็จ: $($rows.Count) ตอน → $OutDir"
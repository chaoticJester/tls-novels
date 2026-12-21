<#
.SYNOPSIS
  อ่านไฟล์ .md ที่ export มา แล้วสร้าง/อัปเดตตอนนิยายใน Supabase
.DESCRIPTION
  - หาตอนเดิมจาก novel_id + chapter_number
  - ยังไม่มี → สร้างใหม่ / มีแล้ว → ข้าม (หรือแก้ทับถ้าใส่ -Update)
  - ใส่ -Chapters เพื่อเลือกเฉพาะบางตอน (ดูเลขตอนจากส่วนหัวในไฟล์)
  - ใส่ -WhatIf เพื่อดูว่าจะทำอะไร โดยไม่เขียนลง DB จริง
  - บท (volume) อ่านจากส่วนหัว volume_number / volume_title:
      * ไม่มีบรรทัด volume_number เลย (ไฟล์รุ่นเก่า) → ไม่แตะบทของตอน (ตอนใหม่ = ไม่มีบท)
      * volume_number: (เว้นว่าง)              → เอาตอนออกจากบท
      * volume_number: 2                       → ใส่ในบทเลข 2 ของนิยายนี้
        ถ้ายังไม่มีบทเลขนั้น และมี volume_title → สร้างบทใหม่ให้ / ไม่มี volume_title → ผิดพลาด
      * ชื่อบทใน DB ที่ต่างจาก volume_title จะไม่ถูกแก้ (แค่เตือน) — แก้ชื่อบทที่หน้า author
.EXAMPLE
  .\import-chapter.ps1 -NovelId abc-123 -InputDir .\export\abc-123 -WhatIf
.EXAMPLE
  .\import-chapter.ps1 -NovelId abc-123 -InputDir .\export\abc-123 -Chapters 100-115
.EXAMPLE
  .\import-chapter.ps1 -NovelId abc-123 -InputDir .\export\abc-123 -Chapters 11,13 -Update
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)]
    [string]$NovelId,

    # โฟลเดอร์ที่มีไฟล์ .md (รูปแบบเดียวกับที่ export-chapter.ps1 สร้าง)
    [Parameter(Mandatory)]
    [string]$InputDir,

    # ตอนที่ต้องการ: 100-115 = ช่วง, 11,13 = เฉพาะตอน, ผสมกันได้ เช่น 1-5,8 (ไม่ใส่ = ทุกไฟล์)
    [string[]]$Chapters,

    [string]$ProjectDir = 'E:\My_personal_project\novel-reader-web',

    # ใส่สวิตช์นี้ = ตอนที่มีอยู่แล้วจะถูกแก้ทับ (ไม่ใส่ = ข้าม)
    [switch]$Update,

    # URL ของเว็บ เพื่อเรียก /api/revalidate-chapter ล้างแคช (ไม่ใส่ = ไม่เรียก)
    [string]$SiteUrl
)

$ErrorActionPreference = 'Stop'
$inv = [Globalization.CultureInfo]::InvariantCulture   # ให้ทศนิยมใช้ "." เสมอ

# ---------- ฟังก์ชัน: แปลง "100-115,11,13" เป็นรายการช่วง ----------
# ตอนเดี่ยว = ช่วงที่ Min = Max (Single = $true ไว้เช็กว่าหาไฟล์เจอไหม)
function ConvertTo-ChapterRanges([string[]]$Spec) {
    $num = '\d+(?:\.\d{1,2})?'   # เลขตอน: จำนวนเต็ม หรือทศนิยมไม่เกิน 2 ตำแหน่ง

    # -Chapters 11,13 (ไม่ใส่คำพูด) จะมาเป็น array → ต่อกลับด้วย , แล้วค่อยแยก
    $ranges = foreach ($token in (($Spec -join ',') -split ',')) {
        $t = $token.Trim()
        if (-not $t) { continue }

        if ($t -match "^($num)\s*-\s*($num)$") {
            $a = [decimal]::Parse($Matches[1], $inv)
            $b = [decimal]::Parse($Matches[2], $inv)
            if ($a -gt $b) { throw "ช่วง '$t' ผิด: ตัวแรกต้องไม่มากกว่าตัวหลัง" }
            [pscustomobject]@{ Min = $a; Max = $b; Single = $false }
        }
        elseif ($t -match "^$num$") {
            $n = [decimal]::Parse($t, $inv)
            [pscustomobject]@{ Min = $n; Max = $n; Single = $true }
        }
        else {
            throw "อ่านเลขตอน '$t' ไม่ออก (ตัวอย่างที่ถูก: 100-115 หรือ 11,13)"
        }
    }

    if (-not $ranges) { throw 'ใส่ -Chapters แล้วแต่ไม่มีเลขตอน' }
    return @($ranges)
}

# เลขตอนนี้อยู่ในช่วงไหนสักช่วงไหม
function Test-InRanges([decimal]$Number, $Ranges) {
    foreach ($r in $Ranges) {
        if ($Number -ge $r.Min -and $Number -le $r.Max) { return $true }
    }
    return $false
}

# ตรวจ -Chapters ก่อนทำอย่างอื่น — พิมพ์ผิดจะได้รู้ทันที
$ranges = $null
if ($Chapters) {
    $ranges = ConvertTo-ChapterRanges $Chapters
    Write-Host "เลือกตอน: $($Chapters -join ',')" -ForegroundColor Cyan
}

# ---------- 1) อ่านค่าจาก .env.local ----------
$envFile = Join-Path $ProjectDir '.env.local'
if (-not (Test-Path $envFile)) { throw "ไม่พบ $envFile — ตรวจ -ProjectDir" }

function Get-EnvValue([string]$Name) {
    $line = Get-Content $envFile | Where-Object { $_ -match "^$Name=" } | Select-Object -First 1
    if (-not $line) { return $null }
    return ($line -replace "^$Name=", '').Trim().Trim('"')
}

$supabaseUrl      = Get-EnvValue 'NEXT_PUBLIC_SUPABASE_URL'
$key              = Get-EnvValue 'SUPABASE_SERVICE_ROLE_KEY'   # เขียนข้อมูลต้องใช้ตัวนี้ (ข้าม RLS)
$revalidateSecret = Get-EnvValue 'REVALIDATE_SECRET'

if (-not $supabaseUrl -or -not $key) { throw "อ่านค่า Supabase จาก $envFile ไม่ได้" }
if ($SiteUrl -and -not $revalidateSecret) { throw 'ใส่ -SiteUrl แต่ไม่พบ REVALIDATE_SECRET ใน .env.local' }

$rest    = "$supabaseUrl/rest/v1"
$headers = @{ apikey = $key; Authorization = "Bearer $key" }

# ---------- 2) ฟังก์ชันช่วย ----------

# ส่ง JSON เป็น UTF-8 bytes — กันภาษาไทย/ญี่ปุ่นเพี้ยนใน PowerShell 5.1
function Send-Json([string]$Method, [string]$Uri, $Data) {
    $json  = $Data | ConvertTo-Json -Compress
    $bytes = [Text.Encoding]::UTF8.GetBytes($json)
    $h = $headers.Clone()
    $h['Prefer'] = 'return=representation'   # ให้ Supabase ส่งแถวที่สร้าง/แก้กลับมา (จะได้ id)
    $res = Invoke-RestMethod -Method $Method -Uri $Uri -Headers $h `
        -ContentType 'application/json; charset=utf-8' -Body $bytes
    return @($res)   # รับใส่ตัวแปรก่อนแล้วค่อย @() — กันบั๊ก array ซ้อน
}

# แยกไฟล์ .md เป็นส่วนหัว (front matter) + เนื้อหา แล้วตรวจข้อมูลตามกฎเดียวกับหน้า author
function Read-ChapterFile([string]$Path) {
    $raw = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8)
    $raw = $raw.TrimStart([char]0xFEFF) -replace "`r`n", "`n"   # ตัด BOM และแปลง CRLF → LF

    # ส่วนหัวคือ ### แรก ถึง ### ที่สอง ที่เหลือทั้งหมดคือเนื้อหา (เนื้อหามี ### ได้ ไม่กระทบ)
    $m = [regex]::Match($raw, '^###\n(.*?)\n###\n(.*)$', 'Singleline')
    if (-not $m.Success) { throw 'ไม่พบส่วนหัว ### ... ### ที่ต้นไฟล์' }

    $meta = @{}
    foreach ($line in $m.Groups[1].Value -split "`n") {
        # แยกที่ ":" ตัวแรกเท่านั้น — ชื่อตอนที่มี ":" ข้างในจึงไม่พัง
        if ($line -match '^\s*([a-z_]+)\s*:\s*(.*)$') { $meta[$Matches[1]] = $Matches[2].Trim() }
    }

    $title  = $meta['title']
    $numRaw = $meta['chapter_number']
    $status = if ($meta['status'] -eq 'published') { 'published' } else { 'draft' }

    # เหมือน chapterContent(): ตัดบรรทัดว่างด้านบน + ช่องว่างท้าย แต่เก็บย่อหน้าบรรทัดแรกไว้
    $content = ($m.Groups[2].Value -replace '^(?:[ \t]*\n)+', '').TrimEnd()

    if (-not $title)             { throw 'ไม่มี title' }
    if ($title.Length -gt 200)   { throw 'title ยาวเกิน 200 ตัวอักษร' }
    if ($numRaw -notmatch '^\d+(\.\d{1,2})?$') {
        throw "chapter_number '$numRaw' ไม่ถูกต้อง (0 ขึ้นไป ทศนิยมไม่เกิน 2 ตำแหน่ง)"
    }
    if (-not $content.Trim())    { throw 'เนื้อหาว่าง' }

    # บท: แยก "ไม่มีบรรทัดนี้" (ไม่แตะ) ออกจาก "มีแต่เว้นว่าง" (เอาออกจากบท)
    $hasVolume   = $meta.ContainsKey('volume_number')
    $volumeNum   = $null
    $volumeTitle = $meta['volume_title']
    if ($hasVolume -and $meta['volume_number']) {
        $volRaw = $meta['volume_number']
        if ($volRaw -notmatch '^\d+(\.\d{1,2})?$') {
            throw "volume_number '$volRaw' ไม่ถูกต้อง (0 ขึ้นไป ทศนิยมไม่เกิน 2 ตำแหน่ง)"
        }
        $volumeNum = [decimal]::Parse($volRaw, $inv)
        if ($volumeTitle -and $volumeTitle.Length -gt 200) { throw 'volume_title ยาวเกิน 200 ตัวอักษร' }
    }

    [pscustomobject]@{
        chapter_number     = [decimal]::Parse($numRaw, $inv)
        title              = $title
        content            = $content
        publication_status = $status
        HasVolume          = $hasVolume
        VolumeNumber       = $volumeNum     # $null = ไม่มีบท
        VolumeTitle        = $volumeTitle
    }
}

function Invoke-Revalidate([string]$ChapterId) {
    if (-not $SiteUrl) { return }
    try {
        $body = @{ id = $ChapterId; novel_id = $NovelId } | ConvertTo-Json -Compress
        Invoke-RestMethod -Method Post -Uri "$($SiteUrl.TrimEnd('/'))/api/revalidate-chapter" `
            -Headers @{ 'x-webhook-secret' = $revalidateSecret } `
            -ContentType 'application/json' -Body $body | Out-Null
    } catch {
        Write-Warning "  ล้างแคชไม่สำเร็จ: $($_.Exception.Message)"
    }
}

# ---------- 3) เช็กว่านิยายมีอยู่จริง ----------
$novelRes = Invoke-RestMethod -Uri "$rest/novels?id=eq.$NovelId&select=id,title" -Headers $headers
$novel = @($novelRes)
if ($novel.Count -eq 0) { throw "ไม่พบนิยาย id $NovelId" }
Write-Host "นิยาย: $($novel[0].title)" -ForegroundColor Cyan

# ---------- 3.5) โหลดบท (volumes) ของนิยายนี้ไว้ครั้งเดียว: key = เลขบท ----------
$volumesRes = Invoke-RestMethod -Headers $headers `
    -Uri "$rest/volumes?novel_id=eq.$NovelId&select=id,volume_number,title"
$volumes = @{}
foreach ($v in @($volumesRes)) { $volumes[([decimal]$v.volume_number).ToString($inv)] = $v }
$volumesCreated = 0
$volumeWarned   = @{}   # เตือนชื่อบทไม่ตรงครั้งเดียวต่อบท

# เลขบท → volume id (สร้างบทใหม่ถ้ายังไม่มีและรู้ชื่อบท)
# คืน $null ได้เฉพาะตอน -WhatIf ที่บทยังไม่ถูกสร้างจริง
function Resolve-VolumeId([decimal]$Number, [string]$Title) {
    $k = $Number.ToString($inv)

    if ($volumes.ContainsKey($k)) {
        $v = $volumes[$k]
        if ($Title -and $v.title -and $Title -ne $v.title -and -not $volumeWarned[$k]) {
            Write-Warning "บท $k ใน DB ชื่อ '$($v.title)' แต่ไฟล์เขียน '$Title' — ใช้ชื่อใน DB (แก้ชื่อที่หน้า author)"
            $volumeWarned[$k] = $true
        }
        return $v.id
    }

    if (-not $Title) {
        throw "ไม่มีบทเลข $k ในนิยายนี้ — ใส่ volume_title ในไฟล์เพื่อให้สร้างบทใหม่ หรือสร้างบทที่หน้า author ก่อน"
    }

    if ($PSCmdlet.ShouldProcess("บท ${k}: $Title", 'สร้างบทใหม่')) {
        $row = Send-Json 'Post' "$rest/volumes" @{ novel_id = $NovelId; volume_number = $Number; title = $Title }
        $volumes[$k] = $row[0]
        $script:volumesCreated++
        Write-Host "✓ สร้างบท ${k}: $Title" -ForegroundColor Green
        return $row[0].id
    }

    # -WhatIf: จำไว้ว่า "จะสร้าง" จะได้ไม่ถามซ้ำทุกตอน
    $volumes[$k] = [pscustomobject]@{ id = $null; volume_number = $Number; title = $Title }
    return $null
}

# ใส่ volume_id ลง $Fields เฉพาะเมื่อไฟล์มีบรรทัด volume_number — ไฟล์รุ่นเก่าจะไม่ไปล้างบทเดิมใน DB
# (เรียกเฉพาะตอนที่จะเขียนจริง — ตอนที่ถูกข้ามจะได้ไม่สร้างบทค้างไว้)
function Add-VolumeField($Chapter, [hashtable]$Fields) {
    if (-not $Chapter.HasVolume) { return }
    $Fields['volume_id'] = if ($null -ne $Chapter.VolumeNumber) {
        Resolve-VolumeId $Chapter.VolumeNumber $Chapter.VolumeTitle
    } else { $null }
}

# ---------- 4) อ่านไฟล์ทีละไฟล์ แล้วสร้าง/แก้/ข้าม ----------
$files = @(Get-ChildItem -LiteralPath $InputDir -Filter '*.md' | Sort-Object Name)
if ($files.Count -eq 0) { throw "ไม่พบไฟล์ .md ใน $InputDir" }

$created = 0; $updated = 0; $skipped = 0; $failed = 0; $selected = 0
$foundNumbers = @()   # เลขตอนที่เจอในไฟล์ (ไว้เตือนตอนเดี่ยวที่ขอแต่ไม่มีไฟล์)

foreach ($f in $files) {
    try {
        $ch = Read-ChapterFile $f.FullName

        # ไม่อยู่ในตอนที่เลือก → ข้ามเงียบ ๆ (ไม่นับใน "ข้าม")
        if ($ranges -and -not (Test-InRanges $ch.chapter_number $ranges)) { continue }

        $selected++
        $foundNumbers += $ch.chapter_number

        $numStr = $ch.chapter_number.ToString($inv)
        $label  = "ตอนที่ ${numStr}: $($ch.title)"

        $fields = @{
            chapter_number     = $ch.chapter_number
            title              = $ch.title
            content            = $ch.content
            publication_status = $ch.publication_status
        }

        # ใส่ volume_id เฉพาะเมื่อไฟล์มีบรรทัด volume_number — ไฟล์รุ่นเก่าจะไม่ไปล้างบทเดิมใน DB
        if ($ch.HasVolume -and $null -ne $ch.VolumeNumber) {
            $label += " [บท $($ch.VolumeNumber.ToString($inv))]"
        }

        # หาตอนเดิมที่เลขตอนเดียวกัน
        $existRes = Invoke-RestMethod -Headers $headers `
            -Uri "$rest/chapters?novel_id=eq.$NovelId&chapter_number=eq.$numStr&select=id"
        $existing = @($existRes)

        if ($existing.Count -gt 1) {
            Write-Warning "ข้าม $($f.Name): ใน DB มี $label ซ้ำ $($existing.Count) แถว — ไปเคลียร์ในหน้า author ก่อน"
            $skipped++
        }
        elseif ($existing.Count -eq 1) {
            if (-not $Update) {
                Write-Host "· ข้าม $label (มีอยู่แล้ว — ใส่ -Update ถ้าต้องการแก้ทับ)" -ForegroundColor DarkGray
                $skipped++
            }
            else {
                Add-VolumeField $ch $fields   # หา/สร้างบทก่อน (ตอน -WhatIf จะแสดงว่าจะสร้างบทไหน)
                if ($PSCmdlet.ShouldProcess($label, 'แก้ทับตอนเดิม')) {
                    $id = $existing[0].id
                    Send-Json 'Patch' "$rest/chapters?id=eq.$id" $fields | Out-Null
                    Invoke-Revalidate $id
                    Write-Host "✎ แก้ $label" -ForegroundColor Yellow
                    $updated++
                }
            }
        }
        else {
            Add-VolumeField $ch $fields
            if ($PSCmdlet.ShouldProcess($label, 'สร้างตอนใหม่')) {
                $fields['novel_id'] = $NovelId
                $row = Send-Json 'Post' "$rest/chapters" $fields
                Invoke-Revalidate $row[0].id
                Write-Host "✓ สร้าง $label" -ForegroundColor Green
                $created++
            }
        }
    }
    catch {
        # ไฟล์ที่อ่านไม่ออกจะไม่รู้เลขตอน จึงเตือนเสมอ แม้ใส่ -Chapters
        Write-Warning "✗ $($f.Name): $($_.Exception.Message)"
        $failed++
    }
}

# เตือนตอนเดี่ยวที่ขอไว้แต่ไม่มีไฟล์ (เช่น ขอ 11,13 แต่ในโฟลเดอร์ไม่มีตอน 13)
if ($ranges) {
    foreach ($r in $ranges | Where-Object Single) {
        if ($foundNumbers -notcontains $r.Min) {
            Write-Warning "ไม่พบไฟล์ของตอนที่ $($r.Min.ToString($inv)) ใน $InputDir"
        }
    }
    if ($selected -eq 0) {
        Write-Warning 'ไม่มีไฟล์ไหนตรงกับ -Chapters เลย'
    }
}

Write-Host ''
$scope = if ($ranges) { "เลือก $selected จาก $($files.Count) ไฟล์" } else { "จาก $($files.Count) ไฟล์" }
Write-Host "สรุป: สร้าง $created / แก้ $updated / ข้าม $skipped / ผิดพลาด $failed ($scope)"
if ($volumesCreated) { Write-Host "สร้างบทใหม่ $volumesCreated บท" }
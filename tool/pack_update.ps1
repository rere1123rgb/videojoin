# 업데이트 묶음 만들기·올리기.
#
#   개인판: powershell -ExecutionPolicy Bypass -File tool\pack_update.ps1 -Edition family [-Change fix] [-Items '바뀐 것 1','바뀐 것 2'] [-Publish]
#   공개용: powershell -ExecutionPolicy Bypass -File tool\pack_update.ps1 -Edition web -Tag v2026.12.01 [-Publish]
#
# 먼저 build_release.ps1 (공개용은 -Web) 로 정식 빌드를 해 둔다(build-stamp.txt 가 있어야 함).
# 만드는 것(dist\update\<edition>\):
#   videojoin-app.zip     ffmpeg·ffprobe 를 뺀 프로그램
#   videojoin-ffmpeg.zip  ffmpeg.exe·ffprobe.exe
#   version.json          판 정보
# -Publish:
#   family  드라이브의 같은 파일에 덮어쓴다(zip 먼저, 판 정보 나중). 파일 ID·폴더는 별도 설정 파일에서 읽는다.
#   web     GitHub 릴리스(-Tag, 미리 만들어 둠)에 올린다(zip 먼저, version.json 나중).
# -Items: 업데이트한 뒤 앱이 보여 주는 바뀐 것(유저 입장에서 짧게 한 줄씩, 10개까지).
# 이 파일은 한글이 있어서 BOM 있는 UTF-8 로 저장한다(PowerShell 5.1).
param(
  [ValidateSet('family', 'web')][string]$Edition = 'family',
  [ValidateSet('fix', 'behavior', 'display', 'wording', 'improve', 'feature')][string]$Change = 'fix',
  [string]$Tag = '',
  [string]$SourceDir = '',
  [string[]]$Items = @(),
  [switch]$Publish
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem

$repo = Split-Path -Parent $PSScriptRoot
$notes = @{
  fix      = '버그를 수정했습니다'
  behavior = '비정상 동작을 수정했습니다'
  display  = '표시되는 내용의 오류를 수정했습니다'
  wording  = '문구를 수정했습니다'
  improve  = '기능을 개선했습니다'
  feature  = '새로운 기능을 추가했습니다'
}

if (-not $SourceDir) {
  $SourceDir = if ($Edition -eq 'web') { 'C:\vjpub\dist\web\videojoin' } else { Join-Path $repo 'dist\videojoin' }
}
$stampFile = Join-Path (Split-Path -Parent $SourceDir) 'build-stamp.txt'
if (-not (Test-Path -LiteralPath (Join-Path $SourceDir 'videojoin.exe'))) { throw "빌드 결과가 없습니다: $SourceDir" }
if (-not (Test-Path -LiteralPath $stampFile)) { throw "build-stamp.txt 가 없습니다. build_release.ps1 로 정식 빌드를 하세요(-DartOnly 는 안 됨)." }
$version = [long]((Get-Content -LiteralPath $stampFile -Raw).Trim())
$date = '{0}.{1}.{2}' -f "$version".Substring(0, 4), "$version".Substring(4, 2), "$version".Substring(6, 2)

# 업데이트 창의 [업데이트 내역 보기] 는 프로그램에 넣어 둔 목록을 보여 준다. 이번 것을 빠뜨리지 않게 한다.
$history = Join-Path $repo 'lib\engine\release_history.dart'
if (-not (Get-Content -LiteralPath $history -Raw -Encoding UTF8).Contains("ReleaseNote('$date'")) {
  throw "release_history.dart 에 $date 내역이 없습니다. 맨 앞에 적고 다시 빌드하세요."
}

# 판이 섞이지 않게: 개인판은 서명이 있어야 하고, 공개용은 없어야 한다.
$so = [IO.File]::ReadAllBytes((Join-Path $SourceDir 'data\app.so'))
# 실행 파일 안의 글자는 UTF-8 이나 UTF-16 으로 들어 있다. 둘 다 본다.
$soText = [Text.Encoding]::UTF8.GetString($so) + [Text.Encoding]::Unicode.GetString($so)
# 서명 글자는 '만든 사람 : …' 꼴이다(화면 안내의 '만든 사람에게' 와 구분).
$hasAuthor = $soText.Contains('만든 사람 :')
if ($Edition -eq 'family' -and -not $hasAuthor) { throw '서명 판인데 서명이 없습니다(공개용 빌드를 가리키고 있음).' }
if ($Edition -eq 'web' -and $hasAuthor) { throw '공개용인데 서명이 들어 있습니다.' }
if ($Edition -eq 'web' -and $soText.Contains('C:/Users/')) { throw '공개용 실행 파일에 사용자 폴더 경로가 들어 있습니다(C:\vjpub 에서 빌드).' }

$personal = $null
if ($Edition -eq 'family') {
  $pj = Join-Path $repo 'personal.json'
  if (-not (Test-Path -LiteralPath $pj)) { throw 'personal.json 이 없습니다.' }
  $personal = Get-Content -LiteralPath $pj -Raw -Encoding UTF8 | ConvertFrom-Json
}

$out = Join-Path $repo "dist\update\$Edition"
if (Test-Path -LiteralPath $out) { Remove-Item -LiteralPath $out -Recurse -Force }
New-Item -ItemType Directory -Force $out | Out-Null
$stage = Join-Path $out 'stage-app'
$stageFf = Join-Path $out 'stage-ffmpeg'
robocopy $SourceDir $stage /E /XF ffmpeg.exe ffprobe.exe /NFL /NDL /NJH /NJS /NP | Out-Null
if ($LASTEXITCODE -ge 8) { throw "robocopy 실패 $LASTEXITCODE" }
New-Item -ItemType Directory -Force $stageFf | Out-Null
Copy-Item -LiteralPath (Join-Path $SourceDir 'ffmpeg.exe') -Destination $stageFf
Copy-Item -LiteralPath (Join-Path $SourceDir 'ffprobe.exe') -Destination $stageFf

$appZip = Join-Path $out 'videojoin-app.zip'
$ffZip = Join-Path $out 'videojoin-ffmpeg.zip'
$utf8 = [Text.Encoding]::UTF8
[IO.Compression.ZipFile]::CreateFromDirectory($stage, $appZip, [IO.Compression.CompressionLevel]::Optimal, $false, $utf8)
[IO.Compression.ZipFile]::CreateFromDirectory($stageFf, $ffZip, [IO.Compression.CompressionLevel]::Optimal, $false, $utf8)
Remove-Item -LiteralPath $stage, $stageFf -Recurse -Force

function Sha($f) { (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash.ToLower() }

if ($Edition -eq 'family') {
  foreach ($k in 'VJ_DRIVE_APP_ID', 'VJ_DRIVE_FFMPEG_ID', 'VJ_DRIVE_DIR') {
    if (-not $personal.$k) { throw "personal.json 에 $k 가 없습니다." }
  }
  $dl = 'https://drive.usercontent.google.com/download?export=download&confirm=t&id='
  $appUrl = $dl + $personal.VJ_DRIVE_APP_ID
  $ffUrl = $dl + $personal.VJ_DRIVE_FFMPEG_ID
} else {
  if (-not $Tag) { throw '공개용은 -Tag (예: v2026.12.01) 가 필요합니다.' }
  $base = "https://github.com/rere1123rgb/videojoin/releases/download/$Tag"
  $appUrl = "$base/videojoin-app.zip"
  $ffUrl = "$base/videojoin-ffmpeg.zip"
}

# 지난 판 정보. ffmpeg 가 같으면 ffmpeg 묶음은 다시 올리지 않고 지난 것을 가리킨다.
$prev = $null
try {
  if ($Edition -eq 'family') {
    $pf = Join-Path $personal.VJ_DRIVE_DIR '영상합치기-판정보.json'
    if (Test-Path -LiteralPath $pf) { $prev = Get-Content -LiteralPath $pf -Raw -Encoding UTF8 | ConvertFrom-Json }
  } else {
    # 'latest' 는 방금 만든 이번 릴리스(아직 version.json 없음)일 수 있어서, 이번 태그를 뺀 가장 최근 릴리스를 본다.
    $prevTag = gh release list --repo rere1123rgb/videojoin --json tagName,createdAt --jq '.[].tagName' |
      Where-Object { $_ -and $_ -ne $Tag } | Select-Object -First 1
    if ($prevTag) {
      $prev = Invoke-RestMethod -UseBasicParsing "https://github.com/rere1123rgb/videojoin/releases/download/$prevTag/version.json"
    }
  }
} catch { $prev = $null }
$ffId = Sha (Join-Path $SourceDir 'ffmpeg.exe')
$ffEntry = [ordered]@{ url = $ffUrl; size = (Get-Item -LiteralPath $ffZip).Length; sha256 = (Sha $ffZip); id = $ffId }
$ffSame = $false
if ($prev -and $prev.ffmpeg -and $prev.ffmpeg.id -eq $ffId -and $prev.ffmpeg.url -and $prev.ffmpeg.sha256) {
  $ffEntry = [ordered]@{ url = $prev.ffmpeg.url; size = [long]$prev.ffmpeg.size; sha256 = $prev.ffmpeg.sha256; id = $ffId }
  $ffSame = $true
  Write-Output '  ffmpeg 가 지난 판과 같아서 지난 묶음을 그대로 씁니다(다시 올리지 않음).'
}

$manifest = [ordered]@{
  version = $version
  date    = $date
  note    = $notes[$Change]
  items   = @($Items | Where-Object { $_ -and $_.Trim() } | ForEach-Object { $_.Trim() })
  app     = [ordered]@{ url = $appUrl; size = (Get-Item -LiteralPath $appZip).Length; sha256 = (Sha $appZip) }
  ffmpeg  = $ffEntry
}
$json = Join-Path $out 'version.json'
[IO.File]::WriteAllText($json, (ConvertTo-Json $manifest -Depth 4), (New-Object Text.UTF8Encoding $false))
Write-Output "판 $version ($date, $($notes[$Change]))"
foreach ($i in $manifest.items) { Write-Output "  * $i" }
Write-Output ("  app    {0:N1} MB" -f ((Get-Item -LiteralPath $appZip).Length / 1MB))
Write-Output ("  ffmpeg {0:N1} MB" -f ((Get-Item -LiteralPath $ffZip).Length / 1MB))
Write-Output "  -> $out"

if (-not $Publish) { return }

if ($Edition -eq 'family') {
  $dir = $personal.VJ_DRIVE_DIR
  if (-not (Test-Path -LiteralPath $dir)) { throw "드라이브 폴더가 없습니다: $dir" }
  # zip 먼저, 판 정보 나중. 같은 이름에 덮어써야 공유 링크(파일 ID)가 그대로다.
  Copy-Item -LiteralPath $appZip -Destination (Join-Path $dir '영상합치기-app.zip') -Force
  if (-not $ffSame) { Copy-Item -LiteralPath $ffZip -Destination (Join-Path $dir '영상합치기-ffmpeg.zip') -Force }
  Write-Output '  zip 을 드라이브 폴더에 덮어씀. 올라가는 동안 잠시 기다린 뒤 판 정보를 올립니다.'
  Start-Sleep -Seconds 60
  Copy-Item -LiteralPath $json -Destination (Join-Path $dir '영상합치기-판정보.json') -Force
  Write-Output '  판 정보를 덮어씀. 드라이브 동기화가 끝나면 받는 쪽에 보입니다.'
} else {
  $up = @($appZip); if (-not $ffSame) { $up += $ffZip }
  gh release upload $Tag @up --repo rere1123rgb/videojoin --clobber
  if ($LASTEXITCODE -ne 0) { throw 'zip 올리기 실패' }
  gh release upload $Tag $json --repo rere1123rgb/videojoin --clobber
  if ($LASTEXITCODE -ne 0) { throw 'version.json 올리기 실패' }
  Write-Output "  $Tag 에 올림."
}

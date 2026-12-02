# Release build + distribution packaging.
#
# NOTE: messages here are intentionally ASCII-only.
# Windows PowerShell 5.1 reads a BOM-less UTF-8 .ps1 as the ANSI codepage
# (CP949 here), which mangles Korean text inside the script itself.
#
# JUNCTION (only for non-ASCII project paths):
#   The junction below is created ONLY if the project path is non-ASCII,
#   so the build runs through an ASCII path.
#
#   The underlying problem:
#   Debug builds work, but `flutter build windows --release` fails:
#       CUSTOMBUILD : error : Unable to read file: ...\app.dill
#   MSBuild/gen_snapshot resolve the path through the ANSI codepage and lose
#   the non-ASCII characters. This is a known Flutter issue:
#       https://github.com/flutter/flutter/issues/111446
#
#   Copying the tree to an ASCII path was tried first and caused endless
#   trouble (stale caches, plugin symlinks that could not be recreated).
#   A directory junction is far cleaner: the build runs entirely through an
#   ASCII path while reading and writing the ORIGINAL directory, so build
#   outputs land in the project as usual and nothing needs syncing back.
#
# Usage:
#   powershell -ExecutionPolicy Bypass -File build_release.ps1

# -NoPackage: build only; do not touch dist\ (deploy only when asked).
# -DartOnly:
#   Rebuilds only the Dart code (data\app.so + assets) and reuses the native
#   runner exe from the last full build. Use it when `flutter build` cannot
#   find Visual Studio ("Unable to find suitable Visual Studio toolchain"):
#   e.g. when the installer registration is gone, so vswhere/CMake sees no
#   instance.
#   MSBuild itself still works, and Dart-only changes do not need the C++
#   toolchain. Limits: changes under windows\ and the exe's file-version
#   resource are NOT picked up. Repair Visual Studio for a full build.
# -Web:
#   Public/web edition. Builds WITHOUT personal.json, so the signature
#   and the hidden greeting are not compiled in, and packages into dist\web#   instead of dist\ (the family build there is left alone). Always a full
#   build (Dart defines cannot be changed with -DartOnly).
#
# personal.json (git-ignored, never published) holds the signature text:
#   {"VJ_AUTHOR": "...", "VJ_CHEER": "..."}
#   A normal build passes it with --dart-define-from-file.
param([switch]$DartOnly, [switch]$NoPackage, [switch]$Web)

$ErrorActionPreference = "Stop"

$src  = Split-Path -Parent $MyInvocation.MyCommand.Path
$link = "C:\vjsrc"
$dist = Join-Path $src "dist"
if ($Web) { $dist = Join-Path $src "dist\web" }
$appName = "videojoin"
$personal = Join-Path $src "personal.json"
if ($Web -and $DartOnly) { throw "-Web needs a full build (do not combine with -DartOnly)" }
# The compiler embeds the absolute project path in app.so
# (file:///.../.dart_tool/flutter_build/dart_plugin_registrant.dart).
# Under C:\Users\<name> that would publish the Windows user name, so build
# the public edition from a neutral folder, e.g. the public worktree at C:\vjpub.
if ($Web -and ($src -match '\\Users\\')) { throw "-Web: build from a folder outside C:\Users (the project path is compiled into app.so), e.g. C:\vjpub" }

# A running instance locks its DLLs, so dist\ cannot be replaced
# ("Access is denied" on desktop_drop_plugin.dll). Close it first - testing
# the app and rebuilding right after is a common sequence.
Get-Process $appName -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep -Milliseconds 600

Write-Output "source   : $src"

# 1) ASCII junction, only when the project path contains non-ASCII characters.
if ($src -match '[^\x00-\x7F]') {
  Write-Output "[1/4] non-ASCII path: preparing ASCII junction $link ..."
  if (Test-Path $link) { cmd /c rmdir "$link" 2>$null | Out-Null }
  cmd /c mklink /J "$link" "$src" | Out-Null
  if (-not (Test-Path (Join-Path $link "pubspec.yaml"))) { throw "junction failed: $link" }
} else {
  Write-Output "[1/4] ASCII path: building in place"
  $link = $src
}
Write-Output "build in : $link"
Write-Output ""

# Build stamp (yyyyMMddHHmm) = the update version number of this build.
# Written next to the package as build-stamp.txt for tool\pack_update.ps1.
$stamp = Get-Date -Format 'yyyyMMddHHmm'
$stampFile = Join-Path $dist 'build-stamp.txt'
# Public edition checks GitHub; the family edition gets VJ_UPDATE_URL
# (Google Drive) from personal.json. A build without either never checks.
$webUpdateUrl = 'https://github.com/rere1123rgb/videojoin/releases/latest/download/version.json'

# 2) Build through the junction.
Write-Output "[2/4] building release (this takes a few minutes)..."
Push-Location $link
try {
  if ($DartOnly) {
    # Find MSBuild through vswhere (VS 2022); fall back to the old 2019 path.
    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    $msb = $null
    if (Test-Path $vswhere) {
      $msb = & $vswhere -latest -products * -requires Microsoft.Component.MSBuild -find "MSBuild\**\Bin\MSBuild.exe" | Select-Object -First 1
    }
    if (-not $msb) { $msb = "C:\Program Files (x86)\Microsoft Visual Studio\2019\BuildTools\MSBuild\Current\Bin\MSBuild.exe" }
    $bdir = Join-Path $link "build\windows\x64"
    if (-not (Test-Path $msb)) { throw "MSBuild not found: $msb" }
    if (-not (Test-Path (Join-Path $bdir "runner\Release\$appName.exe"))) {
      throw "-DartOnly needs a previous full build (no runner exe yet)"
    }
    $soFile = Join-Path $link "build\windows\app.so"
    # Newest Dart source. An up-to-date app.so is not rewritten, so "was it
    # rewritten" is the wrong test; "is it at least as new as the sources" is.
    $newestSrc = (Get-ChildItem (Join-Path $link "lib") -Recurse -Filter *.dart | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1).LastWriteTimeUtc

    & flutter pub get | Out-Null
    # This project also carries a CMake re-run step that fails without a
    # registered VS instance, so MSBuild exits non-zero even though the Dart
    # step succeeded. Judge by whether app.so was actually rewritten.
    # -DartOnly reuses the Dart defines of the last full build (stored in
    # generated_config.cmake). After a -Web build those lack the signature,
    # so refuse instead of silently shipping a family build without it.
    if (Test-Path $personal) {
      $cfg = Get-Content (Join-Path $link "windows\flutter\ephemeral\generated_config.cmake") -Raw
      $hasAuthor = $false
      if ($cfg -match 'DART_DEFINES=([^"]*)"') {
        foreach ($e in $Matches[1].Split(',')) {
          try { $t = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($e)) } catch { continue }
          if ($t.StartsWith('VJ_AUTHOR=')) { $hasAuthor = $true }
        }
      }
      if (-not $hasAuthor) { throw "-DartOnly: last full build had no personal.json defines; run a full build first" }
    }
    & $msb (Join-Path $bdir "flutter\flutter_assemble.vcxproj") /p:Configuration=Release /p:Platform=x64 /p:BuildProjectReferences=false /nologo /v:quiet | Out-Null
    $after = if (Test-Path $soFile) { (Get-Item $soFile).LastWriteTimeUtc } else { [datetime]::MinValue }
    if ($after -lt $newestSrc) { throw "Dart build failed: app.so is older than the Dart sources" }

    & $msb (Join-Path $bdir "INSTALL.vcxproj") /p:Configuration=Release /p:Platform=x64 /p:BuildProjectReferences=false /nologo /v:quiet | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "install step failed" }
    $LASTEXITCODE = 0
    Write-Output "      Dart-only build ok (native runner reused)"
    # The update stamp of the last full build is reused, so this build must
    # not be published as an update.
    Remove-Item $stampFile -Force -ErrorAction SilentlyContinue
    $stamp = $null
  } else {
    $fbArgs = @("build", "windows", "--release", "--dart-define=VJ_BUILD=$stamp")
    if ($Web) { $fbArgs += "--dart-define=VJ_UPDATE_URL=$webUpdateUrl" }
    if ((-not $Web) -and (Test-Path $personal)) {
      $fbArgs += "--dart-define-from-file=$personal"
      Write-Output "      with personal.json (signature)"
    } else {
      Write-Output "      without personal.json (no signature)"
    }
    & flutter @fbArgs
    if ($LASTEXITCODE -ne 0) { throw "flutter build failed (if Visual Studio is not found, try -DartOnly)" }
  }
} finally {
  Pop-Location
}

# -NoPackage: build only, leave dist\ alone. dist\ (and the zip) are updated
# only when the user says to deploy.
if ($NoPackage) {
  Write-Output ""
  Write-Output ("DONE (no package): " + (Join-Path $src "build\windows\x64\runner\Release\$appName.exe"))
  exit 0
}

$out = Join-Path $src "build\windows\x64\runner\Release"
if (-not (Test-Path (Join-Path $out "$appName.exe"))) { throw "no build output at $out" }

# 3) ffmpeg must ship next to the exe. windows/CMakeLists.txt installs it, but
#    verify so a silent packaging mistake cannot reach the user.
Write-Output "[3/4] verifying bundled ffmpeg..."
foreach ($f in @("ffmpeg.exe", "ffprobe.exe")) {
  $dstFile = Join-Path $out $f
  if (-not (Test-Path $dstFile)) {
    Copy-Item (Join-Path $src "tools\$f") $dstFile -Force
    Write-Output "      copied $f"
  } else {
    Write-Output "      ok     $f"
  }
}

# 3b) Visual C++ runtime.
#     videojoin.exe links against MSVCP140 / VCRUNTIME140 / VCRUNTIME140_1.
#     They exist on THIS machine only because Visual Studio is installed.
#     The target PC very likely does not have them, and the app would die at
#     launch with "MSVCP140.dll was not found".
#     Shipping them next to the exe (app-local deployment) is the supported
#     way to avoid making the user run vc_redist.exe.
Write-Output "[3b/4] bundling Visual C++ runtime..."
$crtNeeded = @("msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll")
$vcRoot = "C:\Program Files (x86)\Microsoft Visual Studio\2019\BuildTools\VC\Redist\MSVC"
$crtDir = $null
if (Test-Path $vcRoot) {
  $crtDir = Get-ChildItem $vcRoot -Directory |
    Sort-Object Name -Descending |
    ForEach-Object { Join-Path $_.FullName "x64\Microsoft.VC142.CRT" } |
    Where-Object { Test-Path $_ } |
    Select-Object -First 1
}
foreach ($d in $crtNeeded) {
  $dst = Join-Path $out $d
  if (Test-Path $dst) { Write-Output "      ok     $d"; continue }
  $srcDll = $null
  if ($crtDir) { $cand = Join-Path $crtDir $d; if (Test-Path $cand) { $srcDll = $cand } }
  if (-not $srcDll) {
    $cand = Join-Path $env:SystemRoot "System32\$d"
    if (Test-Path $cand) { $srcDll = $cand }
  }
  if ($srcDll) {
    Copy-Item $srcDll $dst -Force
    Write-Output "      copied $d"
  } else {
    throw "missing Visual C++ runtime DLL: $d (app will not start on a clean PC)"
  }
}

# 4) Collect into dist\videojoin
Write-Output "[4/4] packaging into dist..."
$appDir = Join-Path $dist $appName
if (Test-Path $appDir) { cmd /c rd /s /q "$appDir" 2>$null | Out-Null }
New-Item -ItemType Directory -Force $appDir | Out-Null
robocopy $out $appDir /E /NFL /NDL /NJH /NJS /nc /ns /np | Out-Null
if ($LASTEXITCODE -ge 8) { throw "robocopy failed ($LASTEXITCODE)" }
$LASTEXITCODE = 0

# Licenses: the app (MIT) and the bundled ffmpeg (GPLv3) with its source location.
Copy-Item (Join-Path $src "LICENSE") (Join-Path $appDir "LICENSE.txt") -Force
Copy-Item (Join-Path $src "licenses") (Join-Path $appDir "licenses") -Recurse -Force
Write-Output "      added  LICENSE.txt + licenses\"

# Double-clickable shortcut maker, placed INSIDE the app folder so that
# copying that one folder to the target PC is all that is needed.
#
# The .bat only launches install_shortcut.ps1, which lives in the same folder.
# Inlining the PowerShell into the batch was tried first and broke: caret line
# continuations inside a quoted -Command argument get mangled.
#
# The Korean filename is generated here rather than stored in the repo, so the
# source tree stays ASCII-friendly.
$helper = Join-Path $src "install_shortcut.ps1"
$batSrc = Join-Path $src "tools\make_shortcut.bat"
if ((Test-Path $batSrc) -and (Test-Path $helper)) {
  Copy-Item $helper $appDir -Force
  $batName = [string][char]0xBC14 + [char]0xB85C + [char]0xAC00 + [char]0xAE30 +
             ' ' + [char]0xB9CC + [char]0xB4E4 + [char]0xAE30 + '.bat'
  Copy-Item $batSrc (Join-Path $appDir $batName) -Force
  Write-Output "      added  $batName (+ install_shortcut.ps1)"
} else {
  throw "shortcut helper missing: $batSrc / $helper"
}

# Also keep a copy beside the app folder for advanced use (custom install path).
if (Test-Path $helper) { Copy-Item $helper $dist -Force }

# Remove the junction only. On an ASCII path $link IS the project folder:
# rmdir used to be called on it here (it failed only because the folder was
# not empty, and that error aborted the script before the summary).
if ($link -ne $src) { cmd /c rmdir "$link" 2>$null | Out-Null }

$size = (Get-ChildItem $appDir -Recurse -File | Measure-Object -Property Length -Sum).Sum
Write-Output ""
if ($stamp) {
  [IO.File]::WriteAllText($stampFile, $stamp)
  Write-Output "build stamp: $stamp"
}
Write-Output "DONE: $appDir"
Write-Output ("size: {0:N0} MB" -f ($size / 1MB))
Write-Output ""
Write-Output "To install on the user's PC:"
Write-Output "  1. copy the '$appName' folder anywhere (e.g. C:\Program Files\videojoin)"
Write-Output "  2. run install_shortcut.ps1 to create desktop + start menu shortcuts"

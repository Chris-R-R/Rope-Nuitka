#Requires -Version 5.1
<#
.SYNOPSIS
    Replicates the full Rope -> Nuitka standalone -> Inno Setup installer
    pipeline, end to end, on Windows.

.DESCRIPTION
    Stages (as performed on 2026-12-29 against Hillobar/Rope, branch Rope-Bronze):

      1.  Pre-checks: Windows, disk space, Python 3.12, git, curl, tar, winget
      2.  Clone the repo (shallow) into the work directory
      3.  Create a Python 3.12 venv and install requirements.lock.txt
          (torch 2.11+cu128 stack) plus imageio-ffmpeg and nuitka
      4.  Nuitka standalone build of Rope.py -> Rope.dist\
      5.  Post-build packaging fixes:
            - tensorrt_libs package copied into the dist (ORT TensorRT-EP
              needs nvinfer_10.dll; rope loads it via a dynamic import that
              Nuitka cannot see statically)
            - PyNvVideoCodec version-specific .pyd files + bundled FFmpeg
              DLLs copied into the dist
            - verification checklist of key files
      6.  Download the Bronze "Models" release (models.zip, ~1.5 GB),
          verify SHA-256, extract into Rope.dist\models
      7.  Generate a multi-size rope.ico from rope/media/rope.png
      8.  Write default_data.json (models_folder placeholder template)
      9.  Write Rope-Nuitka.iss (Inno Setup script)
     10.  Locate or install Inno Setup (winget: JRSoftware.InnoSetup)
     11.  Compile the installer (Rope-Nuitka.exe + data .bin disks)
     12.  Silent test install, verify data.json/models, launch smoke test

    The installer writes data.json at install time with the ABSOLUTE path
    of the chosen install directory + \models, so models are found
    automatically on first run no matter where the user installs.

.EXAMPLE
    .\build-rope-nuitka.ps1
    .\build-rope-nuitka.ps1 -WorkDir D\rope-out -SkipInstallTest
    .\build-rope-nuitka.ps1 -Force   # redo Nuitka build + installer compile

.NOTES
    First run takes roughly 45-75 minutes (large downloads, LTO compile,
    LZMA2 compression of ~9 GB). Re-runs reuse caches and are faster.
    Requires an internet connection; no NVIDIA GPU needed to BUILD,
    but the tested app needs one at runtime.
#>
[CmdletBinding()]
param(
    [string]$WorkDir = (Join-Path (Get-Location).Path 'Rope-Nuitka-Build'),
    [string]$RepoUrl = 'https://github.com/Hillobar/Rope.git',
    [string]$ModelsZipUrl = 'https://github.com/Hillobar/Rope/releases/download/Bronze/models.zip',
    [string]$ModelsSha256 = '7AF5C588579C5593919C7387AEDF058A9CDBE70548A741EE73039AC75EF1AEEA',
    [switch]$SkipInstallTest,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$script:Stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
$TotalStages = 12

function Write-Stage {
    param([string]$Title)
    $script:Stopwatch.Restart()
    Write-Host ''
    Write-Host "=== $Title ===" -ForegroundColor Cyan
}
function Write-StageDone {
    $m = [math]::Floor($script:Stopwatch.Elapsed.TotalMinutes)
    $s = $script:Stopwatch.Elapsed.Seconds
    Write-Host ("    done in {0}m {1}s" -f $m, $s) -ForegroundColor DarkGray
}
function Assert-True {
    param($Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}
function Get-DirSizeGB {
    param([string]$Path)
    if (-not (Test-Path $Path)) { return 0 }
    $sum = (Get-ChildItem $Path -Recurse -File -ErrorAction SilentlyContinue |
            Measure-Object Length -Sum).Sum
    return [math]::Round($sum / 1GB, 2)
}

# ---------------------------------------------------------------------
Write-Stage "[1/$TotalStages] Pre-checks"
# ---------------------------------------------------------------------
if ($env:OS -ne 'Windows_NT') { throw 'Windows only.' }

New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
$root = [System.IO.Path]::GetPathRoot($WorkDir)
$driveName = $root.TrimEnd('\').TrimEnd(':')
$freeGB = [math]::Round((Get-PSDrive $driveName).Free / 1GB, 1)
Write-Host "Work directory : $WorkDir"
Write-Host "Free disk      : $freeGB GB"
Assert-True ($freeGB -ge 35) "Need at least 35 GB free (found $freeGB GB)."

# git
$git = 'git'
if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
    Write-Host 'git not on PATH - installing via winget...'
    winget install --id Git.Git -e --accept-source-agreements --accept-package-agreements | Out-Null
    $gitCandidates = @(
        'C:\Program Files\Git\cmd\git.exe',
        'C:\Program Files (x86)\Git\cmd\git.exe',
        (Join-Path $env:LOCALAPPDATA 'Programs\Git\cmd\git.exe')
    )
    $git = $gitCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1
    Assert-True $git 'git not available after install attempt.'
}

# Python 3.12
$pyCmd = $null; $pyArgs = @()
if (Get-Command py -ErrorAction SilentlyContinue) {
    $listed = & py -0p 2>$null | Out-String
    if ($listed -match '3\.12') { $pyCmd = 'py'; $pyArgs = @('-3.12') }
}
if (-not $pyCmd) {
    $pyExe = Get-Command python -ErrorAction SilentlyContinue
    if ($pyExe) {
        $v = & $pyExe.Source --version 2>$null | Out-String
        if ($v -match '3\.12') { $pyCmd = $pyExe.Source }
    }
}
if (-not $pyCmd) {
    Write-Host 'Python 3.12 not found - installing via winget...'
    winget install --id Python.Python.3.12 -e --accept-source-agreements --accept-package-agreements | Out-Null
    foreach ($c in @("$env:LOCALAPPDATA\Programs\Python\Python312\python.exe",
                     'C:\Program Files\Python312\python.exe')) {
        if (Test-Path $c) { $pyCmd = $c; break }
    }
}
Assert-True $pyCmd 'Python 3.12 not available after install attempt.'
Write-Host "Python 3.12   : $pyCmd"

foreach ($t in @('curl.exe', 'tar.exe')) {
    Assert-True (Get-Command $t -ErrorAction SilentlyContinue) "$t not available (standard on Windows 10+)."
}
Write-StageDone

# ---------------------------------------------------------------------
Write-Stage "[2/$TotalStages] Clone repository"
# ---------------------------------------------------------------------
if (-not (Test-Path (Join-Path $WorkDir 'Rope.py'))) {
    $cloneSrc = Join-Path $WorkDir 'repo-src'
    if (Test-Path $cloneSrc) { Remove-Item $cloneSrc -Recurse -Force }
    & $git clone --depth 1 $RepoUrl $cloneSrc
    Assert-True (Test-Path (Join-Path $cloneSrc 'Rope.py')) 'Clone failed.'
    Copy-Item -Recurse -Force (Join-Path $cloneSrc '*') $WorkDir
    Remove-Item $cloneSrc -Recurse -Force
    Write-Host 'Cloned (default branch = Rope-Bronze) into work directory.'
} else {
    Write-Host 'Repo files already present - reusing.'
}
Assert-True (Test-Path (Join-Path $WorkDir 'requirements.lock.txt')) 'requirements.lock.txt missing.'
Write-StageDone

# ---------------------------------------------------------------------
Write-Stage "[3/$TotalStages] Virtual environment + dependencies"
# ---------------------------------------------------------------------
$venvPy = Join-Path $WorkDir 'venv\Scripts\python.exe'
if (-not (Test-Path $venvPy)) {
    & $pyCmd @pyArgs -m venv (Join-Path $WorkDir 'venv')
    Assert-True (Test-Path $venvPy) 'venv creation failed.'
}
& $venvPy -m pip install --upgrade pip
# requirements.lock.txt pins everything (torch==2.11.0+cu128 etc.) and
# carries its own --extra-index-url for the PyTorch CUDA wheels.
& $venvPy -m pip install -r (Join-Path $WorkDir 'requirements.lock.txt') imageio-ffmpeg nuitka
Assert-True (Test-Path (Join-Path $WorkDir 'venv\Lib\site-packages\torch')) 'torch install failed.'
Assert-True (Test-Path (Join-Path $WorkDir 'venv\Lib\site-packages\nuitka')) 'nuitka install failed.'
Write-Host 'Dependencies installed (torch cu128 ~2.8 GB download on first run).'
Write-StageDone

# ---------------------------------------------------------------------
Write-Stage "[4/$TotalStages] Nuitka standalone build"
# ---------------------------------------------------------------------
$dist = Join-Path $WorkDir 'Rope.dist'
if ((Test-Path (Join-Path $dist 'Rope.exe')) -and -not $Force) {
    Write-Host 'Rope.dist already present - skipping rebuild (use -Force to redo).'
} else {
    Push-Location $WorkDir
    try {
        # --assume-yes-for-downloads: auto-accepts the Dependency Walker
        #    download prompt (required for standalone mode on Windows).
        # MSVC >= 14.3 is used when available; otherwise Nuitka
        # auto-downloads MinGW-w64 (this is normal).
        & $venvPy -m nuitka Rope.py `
            --standalone `
            --output-filename=Rope.exe `
            --enable-plugin=pyside6 `
            --assume-yes-for-downloads `
            --nofollow-import-to=matplotlib `
            --include-data-dir=rope\media=rope/media `
            --include-data-files=rope\qt\rope.qss=rope/qt/rope.qss `
            --include-data-dir=venv\Lib\site-packages\imageio_ffmpeg=imageio_ffmpeg `
            --python-flag=no_docstrings,-O `
            --lto=yes `
            --windows-console-mode=attach
        Assert-True ($LASTEXITCODE -eq 0) "Nuitka build failed (exit $LASTEXITCODE)."
    } finally { Pop-Location }
}
Assert-True (Test-Path (Join-Path $dist 'Rope.exe')) 'Rope.exe not produced.'
Write-Host ("Rope.exe: {0} MB" -f [math]::Round((Get-Item (Join-Path $dist 'Rope.exe')).Length / 1MB, 1))
Write-StageDone

# ---------------------------------------------------------------------
Write-Stage "[5/$TotalStages] Post-build packaging fixes"
# ---------------------------------------------------------------------
$sp = Join-Path $WorkDir 'venv\Lib\site-packages'

# ORT's TensorrtExecutionProvider loads nvinfer_10.dll via the OS loader;
# rope/_native_dlls.py registers the tensorrt_libs package directory, but
# it does so through a dynamic import Nuitka cannot resolve statically.
$trtDst = Join-Path $dist 'tensorrt_libs'
if (-not (Test-Path $trtDst)) {
    Copy-Item -Recurse -Force (Join-Path $sp 'tensorrt_libs') $trtDst
    Write-Host 'tensorrt_libs copied into dist.'
}

# PyNvVideoCodec ships version-specific .pyd files and bundled FFmpeg DLLs
# that its loader expects on disk next to the package directory.
$nvcDst = Join-Path $dist 'PyNvVideoCodec'
Copy-Item -Recurse -Force (Join-Path $sp 'PyNvVideoCodec\*') $nvcDst
Write-Host 'PyNvVideoCodec files copied into dist.'

# Verification checklist
$checks = @(
    'Rope.exe',
    'python312.dll',
    'torch\lib\cudnn64_9.dll',
    'torch\lib\cublas64_12.dll',
    'torch\lib\torch_cuda.dll',
    'onnxruntime\capi\onnxruntime.dll',
    'onnxruntime\capi\onnxruntime_providers_cuda.dll',
    'onnxruntime\capi\onnxruntime_providers_tensorrt.dll',
    'tensorrt_libs\nvinfer_10.dll',
    'PySide6\qt-plugins\platforms\qwindows.dll',
    'rope\qt\rope.qss',
    'rope\media\splash.png',
    '_sounddevice_data\portaudio-binaries\libportaudio64bit.dll'
)
foreach ($c in $checks) {
    Assert-True (Test-Path (Join-Path $dist $c)) "Missing after build: $c"
}
$ff = Get-ChildItem (Join-Path $dist 'imageio_ffmpeg\binaries') -Filter 'ffmpeg-*.exe' -ErrorAction SilentlyContinue
Assert-True ($ff) 'Bundled ffmpeg.exe missing.'
Assert-True (Test-Path (Join-Path $dist 'av.libs')) 'av.libs (PyAV FFmpeg DLLs) missing.'

# torch ships ~9,300 dev-only C++ headers in torch\include. Rope never uses
# torch.utils.cpp_extension or torch.compile, so they are dead weight and
# account for ~93% of the dist file count. Removing them is safe.
$torchInc = Join-Path $dist 'torch\include'
if (Test-Path $torchInc) {
    Remove-Item $torchInc -Recurse -Force
    Write-Host 'torch\include removed (dev-only C++ headers).'
}
Write-Host ("Dist file count: {0}" -f (Get-ChildItem $dist -Recurse -File).Count)
Write-Host 'All key files present.'
Write-StageDone

# ---------------------------------------------------------------------
Write-Stage "[6/$TotalStages] Download + extract models"
# ---------------------------------------------------------------------
$modelsDir = Join-Path $dist 'models'
if (-not (Test-Path (Join-Path $modelsDir 'inswapper_128.fp16.onnx'))) {
    $zip = Join-Path $WorkDir 'models.zip'
    if (-not (Test-Path $zip)) {
        Write-Host 'Downloading models.zip (~1.5 GB) from the Bronze release...'
        curl.exe -L --progress-bar -o $zip $ModelsZipUrl
        Assert-True ($LASTEXITCODE -eq 0) 'models.zip download failed.'
    }
    $hash = (Get-FileHash $zip -Algorithm SHA256).Hash
    Write-Host "SHA-256: $hash"
    Assert-True ($hash -eq $ModelsSha256) "Checksum mismatch! Expected $ModelsSha256"
    New-Item -ItemType Directory -Force -Path $modelsDir | Out-Null
    tar -xf $zip -C $modelsDir
    Assert-True ($LASTEXITCODE -eq 0) 'Extraction failed.'
    Remove-Item $zip -Force
    Write-Host 'models.zip extracted and removed.'
} else {
    Write-Host 'Models already present - reusing.'
}
$expectedModels = @(
    'det_10g.onnx', 'scrfd_2.5g_bnkps.onnx', 'w600k_r50.onnx',
    'inswapper_128.fp16.onnx', 'GFPGANv1.4.onnx', 'GPEN-BFR-256.onnx',
    'GPEN-BFR-512.onnx', 'codeformer_fp16.onnx', 'occluder.onnx',
    'faceparser_resnet34.onnx', 'dfl_xseg.onnx', 'res50.onnx'
)
foreach ($m in $expectedModels) {
    Assert-True (Test-Path (Join-Path $modelsDir $m)) "Missing model: $m"
}
Write-Host ("Models: {0} files, {1} GB" -f (Get-ChildItem $modelsDir -File).Count, (Get-DirSizeGB $modelsDir))
Write-StageDone

# ---------------------------------------------------------------------
Write-Stage "[7/$TotalStages] Generate rope.ico"
# ---------------------------------------------------------------------
Add-Type -AssemblyName System.Drawing
$srcImg = [System.Drawing.Bitmap]::FromFile((Join-Path $dist 'rope\media\rope.png'))
$sizes = @(16, 24, 32, 48, 64, 128, 256)
$images = @()
foreach ($s in $sizes) {
    $bmp = New-Object System.Drawing.Bitmap $s, $s
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
    $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
    $g.DrawImage($srcImg, 0, 0, $s, $s)
    $g.Dispose()
    $ms = New-Object System.IO.MemoryStream
    $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
    $images += ,@($s, $ms.ToArray())
}
$srcImg.Dispose()
$out = New-Object System.IO.MemoryStream
$w = New-Object System.IO.BinaryWriter $out
$w.Write([uint16]0); $w.Write([uint16]1); $w.Write([uint16]$images.Count)
$offset = 6 + 16 * $images.Count
foreach ($img in $images) {
    $s = $img[0]; $data = $img[1]
    $wh = if ($s -ge 256) { 0 } else { $s }
    $w.Write([byte]$wh); $w.Write([byte]$wh); $w.Write([byte]0); $w.Write([byte]0)
    $w.Write([uint16]1); $w.Write([uint16]32)
    $w.Write([uint32]$data.Length); $w.Write([uint32]$offset)
    $offset += $data.Length
}
foreach ($img in $images) { $w.Write($img[1]) }
$icoPath = Join-Path $WorkDir 'rope.ico'
[System.IO.File]::WriteAllBytes($icoPath, $out.ToArray())
Write-Host ("rope.ico: {0} KB, {1} entries" -f [math]::Round((Get-Item $icoPath).Length / 1KB, 1), $images.Count)
Write-StageDone

# ---------------------------------------------------------------------
Write-Stage "[8/$TotalStages] Write default_data.json template"
# ---------------------------------------------------------------------
$defaultData = @'
{
  "source videos": null,
  "source faces": null,
  "saved videos": null,
  "merged_embeddings_file": null,
  "models_folder": "@@INSTALLDIR@@\\models",
  "dock_win_geom": [1600, 950, 100, 80],
  "splitter_main_sizes": [340, 880, 380],
  "splitter_left_sizes": [500, 400],
  "splitter_center_sizes": [700, 180],
  "params_collapsed": {},
  "model_backends": {}
}
'@
[System.IO.File]::WriteAllText((Join-Path $WorkDir 'default_data.json'), $defaultData)
Write-Host 'default_data.json written (placeholder @@INSTALLDIR@@ is rewritten by the installer).'
Write-StageDone

# ---------------------------------------------------------------------
Write-Stage "[9/$TotalStages] Write Rope-Nuitka.iss"
# ---------------------------------------------------------------------
$issContent = @'
; ===================================================================
; Rope-Nuitka — Inno Setup installer for the Nuitka standalone build
; of Hillobar/Rope (Rope-Bronze).
;
; Installs the full Rope.dist layout (exe + runtime DLLs + models) and
; writes a default data.json whose "models_folder" points at the chosen
; install directory, so models are found automatically on first run.
; ===================================================================

#define AppName "Rope-Nuitka"
#define AppVersion "1.0.0"

[Setup]
AppId={{B7E4C2A1-9D3F-4E8B-A6C5-1F2D8E9B0A73}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
AppPublisher=Hillobar/Rope - Nuitka standalone build
DefaultDirName={autopf}\Rope-Nuitka
DefaultGroupName={#AppName}
OutputDir=.
OutputBaseFilename=Rope-Nuitka
SetupIconFile=rope.ico
UninstallDisplayIcon={app}\Rope.exe
Compression=lzma2
SolidCompression=yes
DiskSpanning=yes
WizardStyle=modern
PrivilegesRequired=admin
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
ShowLanguageDialog=no

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: checkedonce

[Files]
; Everything from the standalone distribution: Rope.exe, runtime DLLs,
; PySide6/torch/ONNX Runtime/TensorRT folders, bundled ffmpeg, and the
; models folder (12 ONNX weights, ~1.6 GB).
Source: "Rope.dist\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion createallsubdirs
; Template settings file; rewritten with the absolute models path in [Code].
Source: "default_data.json"; DestDir: "{app}"; DestName: "data.json"; Flags: ignoreversion

[Icons]
Name: "{group}\{#AppName}"; Filename: "{app}\Rope.exe"; WorkingDir: "{app}"
Name: "{group}\Uninstall {#AppName}"; Filename: "{uninstallexe}"
Name: "{userdesktop}\{#AppName}"; Filename: "{app}\Rope.exe"; WorkingDir: "{app}"; Tasks: desktopicon

[Run]
Filename: "{app}\Rope.exe"; WorkingDir: "{app}"; Description: "Launch {#AppName}"; Flags: nowait postinstall skipifsilent

[Code]
procedure CurStepChanged(CurStep: TSetupStep);
var
  DataPath: String;
  AppDirEsc: String;
  Lines: TArrayOfString;
  ResultCode: Integer;
begin
  if CurStep <> ssPostInstall then
    Exit;

  DataPath := ExpandConstant('{app}\data.json');

  { Escape backslashes for JSON embedding, e.g. C:\Program Files\... }
  AppDirEsc := ExpandConstant('{app}');
  StringChangeEx(AppDirEsc, '\', '\\', False);

  { Schema matches rope/qt/settings.py Settings.load()/save(). }
  SetArrayLength(Lines, 13);
  Lines[0]  := '{';
  Lines[1]  := '  "source videos": null,';
  Lines[2]  := '  "source faces": null,';
  Lines[3]  := '  "saved videos": null,';
  Lines[4]  := '  "merged_embeddings_file": null,';
  Lines[5]  := '  "models_folder": "' + AppDirEsc + '\\models",';
  Lines[6]  := '  "dock_win_geom": [1600, 950, 100, 80],';
  Lines[7]  := '  "splitter_main_sizes": [340, 880, 380],';
  Lines[8]  := '  "splitter_left_sizes": [500, 400],';
  Lines[9]  := '  "splitter_center_sizes": [700, 180],';
  Lines[10] := '  "params_collapsed": {},';
  Lines[11] := '  "model_backends": {}';
  Lines[12] := '}';

  if not SaveStringsToUTF8FileWithoutBOM(DataPath, Lines, False) then
    MsgBox('Could not write ' + DataPath, mbError, MB_OK);

  { Let a non-admin user write data.json (and future settings) in the install directory: grant the Users group modify with inheritance. }
  if not Exec(ExpandConstant('{sys}\icacls.exe'),
              '"' + ExpandConstant('{app}') + '" /grant *S-1-5-32-545:(OI)(CI)(M)',
              '', SW_HIDE, ewWaitUntilTerminated, ResultCode) then
    ResultCode := ResultCode; { ignore failures; defaults still work }
end;
'@
[System.IO.File]::WriteAllText((Join-Path $WorkDir 'Rope-Nuitka.iss'), $issContent)
Write-Host 'Rope-Nuitka.iss written.'
Write-StageDone

# ---------------------------------------------------------------------
Write-Stage "[10/$TotalStages] Locate or install Inno Setup"
# ---------------------------------------------------------------------
$isccCandidates = @(
    'C:\Program Files (x86)\Inno Setup 6\ISCC.exe',
    'C:\Program Files\Inno Setup 6\ISCC.exe',
    (Join-Path $env:LOCALAPPDATA 'Programs\Inno Setup 6\ISCC.exe')
)
$iscc = $isccCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $iscc) {
    Write-Host 'Inno Setup not found - installing via winget...'
    winget install --id JRSoftware.InnoSetup -e --accept-source-agreements --accept-package-agreements | Out-Null
    $iscc = $isccCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1
}
Assert-True $iscc 'ISCC.exe not found after install attempt.'
Write-Host "ISCC: $iscc"
Write-StageDone

# ---------------------------------------------------------------------
Write-Stage "[11/$TotalStages] Compile installer"
# ---------------------------------------------------------------------
$installerExe = Join-Path $WorkDir 'Rope-Nuitka.exe'
if ((Test-Path $installerExe) -and -not $Force) {
    Write-Host 'Installer already present - skipping compile (use -Force to redo).'
} else {
    Push-Location $WorkDir
    try {
        & $iscc (Join-Path $WorkDir 'Rope-Nuitka.iss')
        Assert-True ($LASTEXITCODE -eq 0) "ISCC failed (exit $LASTEXITCODE)."
    } finally { Pop-Location }
}
Assert-True (Test-Path $installerExe) 'Rope-Nuitka.exe not produced.'
$bins = Get-ChildItem $WorkDir -Filter 'Rope-Nuitka-*.bin' | Sort-Object Name
Write-Host ("Installer files: Rope-Nuitka.exe + {0} data disks, {1} GB total" -f $bins.Count,
           ([math]::Round(((Get-Item $installerExe).Length + ($bins | Measure-Object Length -Sum).Sum) / 1GB, 2)))
Write-StageDone

# ---------------------------------------------------------------------
Write-Stage "[12/$TotalStages] Silent test install + launch check"
# ---------------------------------------------------------------------
if ($SkipInstallTest) {
    Write-Host 'Skipped (-SkipInstallTest).'
} else {
    $test = Join-Path $WorkDir 'TestInstall'
    if (Test-Path $test) { Remove-Item $test -Recurse -Force }

    # PrivilegesRequired=admin: a UAC prompt may appear if the shell is
    # not elevated. That is expected.
    $p = Start-Process -FilePath $installerExe -PassThru -Wait -ArgumentList @(
        '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', "/DIR=$test"
    )
    Assert-True ($p.ExitCode -eq 0) "Installer exited with code $($p.ExitCode)."
    Write-Host 'Install finished (exit 0).'

    $djPath = Join-Path $test 'data.json'
    Assert-True (Test-Path $djPath) 'data.json not written by installer.'
    $dj = Get-Content $djPath -Raw
    $testEsc = $test.Replace('\', '\\')
    Assert-True ($dj.Contains($testEsc)) 'data.json models_folder does not point at the install dir.'
    Write-Host 'data.json:'
    Write-Host ($dj.Trim())

    Assert-True (Test-Path (Join-Path $test 'Rope.exe')) 'Rope.exe missing from install.'
    $installedModels = Get-ChildItem (Join-Path $test 'models') -Filter '*.onnx'
    Assert-True ($installedModels.Count -eq 12) "Expected 12 models, found $($installedModels.Count)."
    Write-Host ("Installed: {0} files, {1} GB" -f (Get-ChildItem $test -Recurse -File).Count, (Get-DirSizeGB $test))

    # Stop any stale instances from previous runs, then launch.
    Get-Process Rope -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep -Seconds 2
    $app = Start-Process -FilePath (Join-Path $test 'Rope.exe') -WorkingDirectory $test -PassThru
    Start-Sleep -Seconds 30
    $alive = Get-Process -Id $app.Id -ErrorAction SilentlyContinue
    Assert-True $alive 'Rope.exe exited during launch test.'
    Write-Host ("App running: PID {0}, window '{1}', working set {2} MB" -f `
        $alive.Id, $alive.MainWindowTitle, [math]::Round($alive.WorkingSet64 / 1MB, 0))
}
Write-StageDone

# ---------------------------------------------------------------------
Write-Host ''
Write-Host '=== SUMMARY ===' -ForegroundColor Green
Write-Host ("Work dir        : {0}" -f $WorkDir)
Write-Host ("Distribution    : {0}  ({1} GB)" -f $dist, (Get-DirSizeGB $dist))
Write-Host ("Installer       : {0} (+ {1} .bin disks)" -f $installerExe, $bins.Count)
if (-not $SkipInstallTest) {
    Write-Host ("Test install    : {0}" -f $test)
}
Write-Host ''
Write-Host 'To deploy: copy Rope-Nuitka.exe + the .bin files to any Windows'
Write-Host 'machine (NVIDIA driver >= 570.65), run the installer, done.'
Write-Host ('Total script time: {0}m {1}s' -f [math]::Floor($script:Stopwatch.Elapsed.TotalMinutes), $script:Stopwatch.Elapsed.Seconds)
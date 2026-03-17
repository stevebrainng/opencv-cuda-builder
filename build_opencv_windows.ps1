# =============================================================================
#  build_opencv_windows.ps1
#  OpenCV + CUDA automated builder for Windows
#  Supports: CUDA 11.x / 12.x  |  Python 3.9 – 3.12  |  OpenCV 4.x
# =============================================================================
#  Usage:
#    .\build_opencv_windows.ps1                          # interactive prompts
#    .\build_opencv_windows.ps1 -CudaVersion 11.8 `
#                               -OpenCVVersion 4.9.0 `
#                               -PythonVersion 3.10 `
#                               -CondaEnv avatarify-ng   # fully non-interactive
# =============================================================================

param(
    [string]$CudaVersion    = "",
    [string]$OpenCVVersion  = "",
    [string]$PythonVersion  = "",
    [string]$CondaEnv       = "",
    [string]$BuildDir       = "$env:USERPROFILE\opencv-cuda-build",
    [string]$CudaArch       = "",       # leave blank = auto-detect from GPU
    [switch]$SkipClone      = $false,   # reuse existing clone
    [switch]$DryRun         = $false    # print config only, do not build
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# ─── Colour helpers ──────────────────────────────────────────────────────────
function Write-Header  { param($m) Write-Host "`n══ $m ══" -ForegroundColor Cyan }
function Write-Step    { param($m) Write-Host "  ► $m"    -ForegroundColor Yellow }
function Write-Success { param($m) Write-Host "  ✔ $m"    -ForegroundColor Green }
function Write-Warn    { param($m) Write-Host "  ⚠ $m"    -ForegroundColor Magenta }
function Write-Err     { param($m) Write-Host "  ✘ $m"    -ForegroundColor Red }

# ─── GPU SM → CUDA arch map ───────────────────────────────────────────────────
# Returns the compute-capability string for cmake CUDA_ARCH_BIN
function Get-CudaArchFromGPU {
    try {
        $name = (& nvidia-smi --query-gpu=name --format=csv,noheader 2>$null).Trim()
        if (-not $name) { return "Auto" }
        Write-Step "Detected GPU: $name"
        $archMap = @{
            "RTX 40"  = "8.9"   # Ada Lovelace
            "RTX 30"  = "8.6"   # Ampere (desktop)
            "RTX A"   = "8.6"   # Ampere (workstation)
            "A100"    = "8.0"   # Ampere (datacenter)
            "RTX 20"  = "7.5"   # Turing
            "GTX 16"  = "7.5"
            "GTX 10"  = "6.1"   # Pascal
            "GTX 9"   = "5.2"   # Maxwell
            "Tesla T" = "7.5"
            "Tesla V" = "7.0"   # Volta
        }
        foreach ($key in $archMap.Keys) {
            if ($name -match [regex]::Escape($key)) { return $archMap[$key] }
        }
        return "Auto"
    } catch { return "Auto" }
}

# ─── Prerequisite checks ──────────────────────────────────────────────────────
function Test-Prerequisites {
    Write-Header "Checking prerequisites"

    # cmake
    if (-not (Get-Command cmake -ErrorAction SilentlyContinue)) {
        Write-Err "cmake not found. Install via: winget install Kitware.CMake"
        exit 1
    }
    Write-Success "cmake $(cmake --version | Select-String '\d+\.\d+\.\d+' | ForEach-Object { $_.Matches[0].Value })"

    # git
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        Write-Err "git not found. Install via: winget install Git.Git"
        exit 1
    }
    Write-Success "git $(git --version)"

    # nvcc
    if (-not (Get-Command nvcc -ErrorAction SilentlyContinue)) {
        Write-Err "nvcc not found. Ensure CUDA Toolkit is installed and on PATH."
        exit 1
    }
    $nvccOut = nvcc --version 2>&1
    $nvccVer = ($nvccOut | Select-String "release (\d+\.\d+)").Matches[0].Groups[1].Value
    Write-Success "nvcc $nvccVer"

    # Visual Studio / MSBuild
    $vsWhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    if (Test-Path $vsWhere) {
        $vsInfo = & $vsWhere -latest -property displayName 2>$null
        Write-Success "Visual Studio: $vsInfo"
    } else {
        Write-Warn "vswhere not found — Visual Studio Build Tools may be missing."
        Write-Warn "Install from: https://aka.ms/vs/17/release/vs_buildtools.exe"
    }

    # python / conda
    if ($script:CondaEnv) {
        $condaBase = & conda info --base 2>$null
        if (-not $condaBase) { Write-Err "conda not found on PATH."; exit 1 }
        Write-Success "conda base: $condaBase"
    }
}

# ─── Interactive prompts (only when params not passed) ────────────────────────
function Prompt-Config {
    Write-Header "Build Configuration"

    if (-not $script:CudaVersion) {
        $detected = (nvcc --version 2>&1 | Select-String "release (\d+\.\d+)").Matches[0].Groups[1].Value
        $input = Read-Host "  CUDA version [$detected]"
        $script:CudaVersion = if ($input) { $input } else { $detected }
    }

    if (-not $script:OpenCVVersion) {
        $input = Read-Host "  OpenCV version [4.9.0]"
        $script:OpenCVVersion = if ($input) { $input } else { "4.9.0" }
    }

    if (-not $script:PythonVersion) {
        $pyVer = (python --version 2>&1) -replace "Python ", "" -replace "\.\d+$", ""
        $input = Read-Host "  Python version [$pyVer]"
        $script:PythonVersion = if ($input) { $input } else { $pyVer }
    }

    if (-not $script:CondaEnv) {
        $input = Read-Host "  Conda env name (blank = use system Python)"
        $script:CondaEnv = $input
    }

    if (-not $script:CudaArch) {
        $autoArch = Get-CudaArchFromGPU
        if ($autoArch -ne "Auto") {
            Write-Success "Auto-detected CUDA arch: $autoArch"
            $script:CudaArch = $autoArch
        } else {
            $input = Read-Host "  CUDA arch bin (e.g. 8.9 for RTX 40, 8.6 for RTX 30) [8.6]"
            $script:CudaArch = if ($input) { $input } else { "8.6" }
        }
    }
}

# ─── Resolve Python paths from conda env ──────────────────────────────────────
function Get-PythonPaths {
    if ($script:CondaEnv) {
        $condaBase = (conda info --base 2>$null).Trim()
        $envPath = Join-Path $condaBase "envs\$script:CondaEnv"
        if (-not (Test-Path $envPath)) {
            Write-Err "Conda env '$script:CondaEnv' not found at $envPath"
            exit 1
        }
        return @{
            Executable   = "$envPath\python.exe"
            IncludeDir   = "$envPath\include"
            Library      = "$envPath\libs\python$($script:PythonVersion -replace '\.','').lib"
            NumpyInclude = "$envPath\Lib\site-packages\numpy\core\include"
            SitePackages = "$envPath\Lib\site-packages"
        }
    } else {
        $pyExe = (Get-Command python).Source
        $pyBase = Split-Path $pyExe
        return @{
            Executable   = $pyExe
            IncludeDir   = "$pyBase\include"
            Library      = "$pyBase\libs\python$($script:PythonVersion -replace '\.','').lib"
            NumpyInclude = "$pyBase\Lib\site-packages\numpy\core\include"
            SitePackages = "$pyBase\Lib\site-packages"
        }
    }
}

# ─── Resolve CUDA Toolkit root ────────────────────────────────────────────────
function Get-CudaRoot {
    # Prefer env var, fall back to standard install path
    $fromEnv = $env:CUDA_PATH
    if ($fromEnv -and (Test-Path $fromEnv)) { return $fromEnv }

    $standard = "C:\Program Files\NVIDIA GPU Computing Toolkit\CUDA\v$script:CudaVersion"
    if (Test-Path $standard) { return $standard }

    # Search for any versioned CUDA path
    $parent = "C:\Program Files\NVIDIA GPU Computing Toolkit\CUDA"
    if (Test-Path $parent) {
        $found = Get-ChildItem $parent -Directory | Where-Object { $_.Name -match "^v" } | Select-Object -Last 1
        if ($found) {
            Write-Warn "Exact CUDA $script:CudaVersion not found. Using $($found.FullName)"
            return $found.FullName
        }
    }

    Write-Err "CUDA Toolkit not found. Set CUDA_PATH or install CUDA $script:CudaVersion."
    exit 1
}

# ─── Main build ───────────────────────────────────────────────────────────────
function Start-Build {
    $pyPaths  = Get-PythonPaths
    $cudaRoot = Get-CudaRoot

    # Derive cmake generator from installed VS
    $vsWhere  = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    $vsYear   = if (Test-Path $vsWhere) {
        $ver = & $vsWhere -latest -property installationVersion 2>$null
        if ($ver -match "^17") { "17 2022" }
        elseif ($ver -match "^16") { "16 2019" }
        else { "17 2022" }
    } else { "17 2022" }

    $srcDir   = Join-Path $BuildDir "opencv"
    $contDir  = Join-Path $BuildDir "opencv_contrib"
    $bldDir   = Join-Path $BuildDir "opencv_build"
    $majorMinor = ($script:OpenCVVersion -split "\.")[ 0..1 ] -join "."

    Write-Header "Build Summary"
    Write-Host "  OpenCV version : $script:OpenCVVersion"
    Write-Host "  CUDA version   : $script:CudaVersion"
    Write-Host "  CUDA arch      : $script:CudaArch"
    Write-Host "  Python         : $script:PythonVersion  ($($pyPaths.Executable))"
    Write-Host "  Conda env      : $(if ($script:CondaEnv) { $script:CondaEnv } else { '(system)' })"
    Write-Host "  VS Generator   : $vsYear"
    Write-Host "  Build dir      : $BuildDir"
    Write-Host "  CUDA root      : $cudaRoot"

    if ($DryRun) { Write-Warn "Dry-run mode — exiting before clone/build."; return }

    # ── Clone sources ──────────────────────────────────────────────────────────
    New-Item -ItemType Directory -Force -Path $BuildDir | Out-Null

    if (-not $SkipClone) {
        Write-Header "Cloning OpenCV $script:OpenCVVersion"
        if (Test-Path $srcDir)  { Remove-Item $srcDir  -Recurse -Force }
        if (Test-Path $contDir) { Remove-Item $contDir -Recurse -Force }

        Write-Step "Cloning opencv core..."
        git clone --branch $script:OpenCVVersion --depth 1 https://github.com/opencv/opencv.git $srcDir

        Write-Step "Cloning opencv_contrib..."
        git clone --branch $script:OpenCVVersion --depth 1 https://github.com/opencv/opencv_contrib.git $contDir
    } else {
        Write-Warn "SkipClone set — reusing existing source at $srcDir"
    }

    # ── Uninstall existing opencv from target env ──────────────────────────────
    Write-Header "Removing existing OpenCV from target env"
    $pipExe = if ($script:CondaEnv) {
        $condaBase = (conda info --base 2>$null).Trim()
        "$condaBase\envs\$script:CondaEnv\Scripts\pip.exe"
    } else { "pip" }
    & $pipExe uninstall opencv-python opencv-contrib-python opencv-python-headless -y 2>$null
    Write-Success "Old wheels removed (if any)"

    # ── CMake configure ────────────────────────────────────────────────────────
    Write-Header "Configuring CMake"
    New-Item -ItemType Directory -Force -Path $bldDir | Out-Null
    Set-Location $bldDir

    $cmakeArgs = @(
        $srcDir,
        "-G", "Visual Studio $vsYear", "-A", "x64",
        "-DCMAKE_BUILD_TYPE=Release",
        "-DOPENCV_EXTRA_MODULES_PATH=$contDir\modules",
        "-DWITH_CUDA=ON",
        "-DWITH_CUDNN=ON",
        "-DOPENCV_DNN_CUDA=ON",
        "-DCUDA_ARCH_BIN=$script:CudaArch",
        "-DCUDA_ARCH_PTX=",
        "-DCUDA_TOOLKIT_ROOT_DIR=$cudaRoot",
        "-DBUILD_opencv_python3=ON",
        "-DBUILD_opencv_python2=OFF",
        "-DPYTHON3_EXECUTABLE=$($pyPaths.Executable)",
        "-DPYTHON3_INCLUDE_DIR=$($pyPaths.IncludeDir)",
        "-DPYTHON3_LIBRARY=$($pyPaths.Library)",
        "-DPYTHON3_NUMPY_INCLUDE_DIRS=$($pyPaths.NumpyInclude)",
        "-DBUILD_TESTS=OFF",
        "-DBUILD_PERF_TESTS=OFF",
        "-DBUILD_EXAMPLES=OFF",
        "-DBUILD_JAVA=OFF",
        "-DBUILD_opencv_apps=OFF",
        "-DOPENCV_GENERATE_PKGCONFIG=ON"
    )

    cmake @cmakeArgs
    if ($LASTEXITCODE -ne 0) { Write-Err "CMake configure failed."; exit 1 }

    # ── Build ──────────────────────────────────────────────────────────────────
    Write-Header "Building (this takes 15–30 minutes)"
    cmake --build . --config Release --parallel $env:NUMBER_OF_PROCESSORS
    if ($LASTEXITCODE -ne 0) { Write-Err "Build failed."; exit 1 }

    # ── Install ────────────────────────────────────────────────────────────────
    Write-Header "Installing"
    cmake --install . --config Release
    if ($LASTEXITCODE -ne 0) { Write-Err "Install failed."; exit 1 }

    # ── Copy .pyd to site-packages if needed ──────────────────────────────────
    $pydFiles = Get-ChildItem "$bldDir\lib\python3\Release" -Filter "cv2*.pyd" -ErrorAction SilentlyContinue
    if ($pydFiles) {
        foreach ($pyd in $pydFiles) {
            $dest = Join-Path $pyPaths.SitePackages $pyd.Name
            Copy-Item $pyd.FullName $dest -Force
            Write-Success "Copied $($pyd.Name) → $dest"
        }
    }

    # ── Verify ────────────────────────────────────────────────────────────────
    Write-Header "Verification"
    $verifyScript = @"
import cv2, sys
print(f'OpenCV version : {cv2.__version__}')
print(f'CUDA devices   : {cv2.cuda.getCudaEnabledDeviceCount()}')
for fn in ['createGaussianFilter','resize','cvtColor']:
    ok = hasattr(cv2.cuda, fn)
    mark = 'OK' if ok else 'MISSING'
    print(f'  cv2.cuda.{fn}: {mark}')
"@
    & $pyPaths.Executable -c $verifyScript

    Write-Header "Done"
    Write-Success "OpenCV $script:OpenCVVersion with CUDA $script:CudaVersion built successfully."
    Write-Host "`n  Build artefacts : $bldDir"
    Write-Host "  To rebuild later  : .\build_opencv_windows.ps1 -SkipClone (reuses clone)"
}

# ─── Entry point ──────────────────────────────────────────────────────────────
Test-Prerequisites
Prompt-Config
Start-Build

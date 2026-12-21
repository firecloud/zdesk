<#
.SYNOPSIS
    ZDesk / RustDesk 企业运维版 Windows 本地一键构建脚本
.DESCRIPTION
    1. 自动检测并校验 Windows 本地编译依赖（Rust、Flutter、vcpkg、LLVM/Clang、VS Build Tools、bridge 生成文件）
    2. 注入企业默认服务器编译期环境变量（RENDEZVOUS_SERVER / API_SERVER / RS_PUB_KEY）
    3. 自动执行 vcpkg 依赖检查、Flutter 依赖同步及 Release 构建
.EXAMPLE
    .\build-windows-local.ps1
    .\build-windows-local.ps1 -InstallVcpkgDeps
    .\build-windows-local.ps1 -RendezvousServer "zwz.zvirgil.com:22226" -ApiServer "https://rd.zvirgil.com"
#>
param(
    [string]$AppName = "ZDesk",
    [string]$BinaryName = "zdesk",
    [string]$RendezvousServer = "zwz.zvirgil.com:22226",
    [string]$RelayServer = "",
    [string]$ApiServer = "https://rd.zvirgil.com",
    [string]$RsPubKey = "VFTMxkkCJ24rRsdqz1SaWZK1oI9HBTwwdL3NGZ6CwC4=",
    [string]$VcpkgRoot = $env:VCPKG_ROOT,
    [switch]$InstallVcpkgDeps,
    [switch]$CheckOnly
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $RepoRoot

Write-Host "========================================" -ForegroundColor Cyan
Write-Host " ZDesk 企业运维版 Windows 本地构建检查" -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan

# 自动补充常见工具路径（VS 2022 内置 CMake/Ninja、默认 LLVM/vcpkg 路径）
$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
if (Test-Path $vswhere) {
    $vsPath = & $vswhere -latest -products * -property installationPath 2>$null
    if ($vsPath) {
        $extraBins = @(
            "$vsPath\Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin",
            "$vsPath\Common7\IDE\CommonExtensions\Microsoft\CMake\Ninja",
            "$vsPath\VC\Tools\Llvm\x64\bin"
        )
        foreach ($bin in $extraBins) {
            if (Test-Path $bin) {
                if ($env:PATH -notlike "*$bin*") { $env:PATH = "$bin;$env:PATH" }
            }
        }
        if (-not $env:LIBCLANG_PATH -and (Test-Path "$vsPath\VC\Tools\Llvm\x64\bin\libclang.dll")) {
            $env:LIBCLANG_PATH = "$vsPath\VC\Tools\Llvm\x64\bin"
        }
    }
}
if (-not $env:LIBCLANG_PATH -and (Test-Path "C:\Program Files\LLVM\bin\libclang.dll")) {
    $env:LIBCLANG_PATH = "C:\Program Files\LLVM\bin"
    $env:PATH = "C:\Program Files\LLVM\bin;$env:PATH"
}
if (-not $VcpkgRoot) {
    foreach ($cand in @("C:\vcpkg", "D:\vcpkg", "H:\vcpkg")) {
        if (Test-Path "$cand\vcpkg.exe") {
            $VcpkgRoot = $cand
            break
        }
    }
}

$missing = @()

# 1. Rust & Cargo
if (Get-Command cargo -ErrorAction SilentlyContinue) {
    Write-Host "[OK] Rust/Cargo: $(rustc --version)" -ForegroundColor Green
} else {
    $missing += "Rust / Cargo（请安装 https://rustup.rs/ ）"
}

# 2. Flutter
if (Get-Command flutter -ErrorAction SilentlyContinue) {
    $flutterVer = (flutter --version 2>&1 | Select-Object -First 1)
    Write-Host "[OK] Flutter: $flutterVer" -ForegroundColor Green
} else {
    $missing += "Flutter SDK 3.24.5（下载后将 flutter\bin 加入 PATH）"
}

# 3. Python
if (Get-Command python -ErrorAction SilentlyContinue) {
    Write-Host "[OK] Python: $(python --version 2>&1)" -ForegroundColor Green
} else {
    $missing += "Python 3（用于执行 build.py）"
}

# 4. LLVM / libclang
if ($env:LIBCLANG_PATH -and (Test-Path "$($env:LIBCLANG_PATH)\libclang.dll")) {
    Write-Host "[OK] LIBCLANG_PATH: $($env:LIBCLANG_PATH)" -ForegroundColor Green
} else {
    $missing += "LLVM / Clang（执行: winget install LLVM.LLVM，并设置 LIBCLANG_PATH=C:\Program Files\LLVM\bin）"
}

# 5. vcpkg
if ($VcpkgRoot -and (Test-Path "$VcpkgRoot\vcpkg.exe")) {
    $env:VCPKG_ROOT = $VcpkgRoot
    Write-Host "[OK] VCPKG_ROOT: $VcpkgRoot" -ForegroundColor Green
} else {
    $missing += "vcpkg（执行: git clone https://github.com/microsoft/vcpkg C:\vcpkg; C:\vcpkg\bootstrap-vcpkg.bat，并设置 VCPKG_ROOT=C:\vcpkg）"
}

# 6. CMake / Ninja
if (Get-Command cmake -ErrorAction SilentlyContinue) {
    Write-Host "[OK] CMake: $((cmake --version | Select-Object -First 1))" -ForegroundColor Green
} else {
    $missing += "CMake（在 Visual Studio Installer 中勾选 C++ 桌面开发与 CMake 工具）"
}

# 7. Submodule & Flutter Rust Bridge 生成文件
if (-not (Test-Path "$RepoRoot\libs\hbb_common\Cargo.toml")) {
    $missing += "git submodule libs/hbb_common 未初始化（执行: git submodule update --init --depth 1）"
}
$bridgeReady = (Test-Path "$RepoRoot\src\bridge_generated.rs") -and (Test-Path "$RepoRoot\flutter\lib\generated_bridge.dart")
if ($bridgeReady) {
    Write-Host "[OK] flutter_rust_bridge 桥接文件已存在" -ForegroundColor Green
} else {
    $missing += "bridge 桥接文件缺失（src/bridge_generated.rs 与 flutter/lib/generated_bridge.dart）。可直接从 GitHub Actions 的 bridge-artifact 下载解压至 rustdesk 根目录，或在安装 flutter_rust_bridge_codegen 1.80.1 后生成。"
}

if ($missing.Count -gt 0) {
    Write-Host "`n[警告] 检测到以下依赖未就绪：" -ForegroundColor Yellow
    foreach ($item in $missing) {
        Write-Host "  - $item" -ForegroundColor Red
    }
    if ($CheckOnly) {
        exit 0
    }
    Write-Host "`n请补齐上述依赖后重新运行 .\build-windows-local.ps1" -ForegroundColor Yellow
    exit 1
}

if ($CheckOnly) {
    Write-Host "`n所有 Windows 本地编译依赖均已就绪！" -ForegroundColor Green
    exit 0
}

# 可选：安装 vcpkg x64-windows-static 依赖
$vcpkgInstalled = "$VcpkgRoot\installed\x64-windows-static"
if ($InstallVcpkgDeps -or -not (Test-Path $vcpkgInstalled)) {
    Write-Host "`n[步骤 1/3] 安装 vcpkg x64-windows-static 依赖（首次较慢）..." -ForegroundColor Cyan
    & "$VcpkgRoot\vcpkg.exe" install --triplet x64-windows-static --x-install-root="$VcpkgRoot\installed"
    if ($LASTEXITCODE -ne 0) { throw "vcpkg install 失败" }
}

# 注入编译期企业默认服务器配置
$env:APP_NAME = $AppName
$env:ZDESK_BINARY_NAME = $BinaryName
$env:RENDEZVOUS_SERVER = $RendezvousServer
$env:RELAY_SERVER = $RelayServer
$env:API_SERVER = $ApiServer
$env:RS_PUB_KEY = $RsPubKey
$env:VCPKG_DEFAULT_HOST_TRIPLET = "x64-windows-static"

Write-Host "`n[步骤 2/3] 拉取 Flutter 依赖..." -ForegroundColor Cyan
Push-Location "$RepoRoot\flutter"
try {
    flutter pub get --enforce-lockfile
    if ($LASTEXITCODE -ne 0) { throw "flutter pub get 失败" }
} finally {
    Pop-Location
}

Write-Host "`n[步骤 3/3] 执行 Windows Release 本地构建..." -ForegroundColor Cyan
Write-Host "  RENDEZVOUS_SERVER = $($env:RENDEZVOUS_SERVER)" -ForegroundColor DarkGray
Write-Host "  API_SERVER        = $($env:API_SERVER)" -ForegroundColor DarkGray
Write-Host "  RS_PUB_KEY        = $($env:RS_PUB_KEY)" -ForegroundColor DarkGray

python .\build.py --portable --flutter --skip-portable-pack --hwcodec
if ($LASTEXITCODE -ne 0) { throw "build.py 执行失败" }

Write-Host "`n========================================" -ForegroundColor Green
Write-Host " 构建完成！产物目录：" -ForegroundColor Green
Write-Host " $RepoRoot\flutter\build\windows\x64\runner\Release" -ForegroundColor Green
Write-Host "========================================" -ForegroundColor Green

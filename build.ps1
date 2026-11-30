param(
    [string]$Entry = "src/game/main.ce",
    [string]$Out = "build/robotron.exe",
    [switch]$KeepC,
    [switch]$RunSmoke
)

$ErrorActionPreference = "Stop"

$CeExe = "E:\projects\c_extended\build\sdk\bin\ce.exe"
if (-not (Test-Path $CeExe)) {
    throw "ce.exe not found at $CeExe"
}

$OutDir = Split-Path -Parent $Out
if ($OutDir -and -not (Test-Path $OutDir)) {
    New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
}

$argsList = @(
    "build", $Entry,
    "-o", $Out
)
if ($KeepC) {
    $argsList += "--keep-c"
}
$argsList += @(
    "-I", "third_party/SDL3/include",
    "-I", "shaders",
    "-L", "third_party/SDL3/lib",
    "-lSDL3",
    "-O2"
)

Write-Host "Running: $CeExe $($argsList -join ' ')"
& $CeExe @argsList
if ($LASTEXITCODE -ne 0) {
    exit $LASTEXITCODE
}

$SdlDllSrc = "third_party/SDL3/bin/SDL3.dll"
$SdlDllDst = Join-Path $OutDir "SDL3.dll"
if ((Test-Path $SdlDllSrc) -and -not (Test-Path $SdlDllDst)) {
    Copy-Item $SdlDllSrc $SdlDllDst -Force
}

Write-Host "Build succeeded: $Out"

if ($RunSmoke) {
    Write-Host "Running smoke test..."
    & $Out --smoke
    exit $LASTEXITCODE
}

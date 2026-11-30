$ErrorActionPreference = "Stop"

$Dxc = "third_party/dxc/dxc.exe"
if (-not (Test-Path $Dxc)) {
    throw "dxc.exe not found at $Dxc"
}

function Compile-ShaderToHeader {
    param(
        [string]$Source,
        [string]$Profile,
        [string]$OutHeader,
        [string]$VarName
    )
    $tmpBin = "$OutHeader.dxil"
    & $Dxc -T $Profile -E main -Zpc -Fo $tmpBin $Source
    if ($LASTEXITCODE -ne 0) {
        throw "DXC failed compiling $Source"
    }
    $bytes = [System.IO.File]::ReadAllBytes($tmpBin)
    Remove-Item $tmpBin -Force

    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine("#ifndef ${VarName}_H")
    [void]$sb.AppendLine("#define ${VarName}_H")
    [void]$sb.AppendLine("#include <stdint.h>")
    [void]$sb.AppendLine("static const uint8_t ${VarName}[] = {")
    for ($i = 0; $i -lt $bytes.Length; $i += 16) {
        $end = [Math]::Min($i + 15, $bytes.Length - 1)
        $line = ($bytes[$i..$end] | ForEach-Object { "0x{0:x2}" -f $_ }) -join ", "
        if ($end -lt $bytes.Length - 1) { $line += "," }
        [void]$sb.AppendLine("    $line")
    }
    [void]$sb.AppendLine("};")
    [void]$sb.AppendLine("static const uint32_t ${VarName}_len = $($bytes.Length)u;")
    [void]$sb.AppendLine("#endif")
    [System.IO.File]::WriteAllText($OutHeader, $sb.ToString())
    Write-Host "Compiled $Source -> $OutHeader ($($bytes.Length) bytes)"
}

Compile-ShaderToHeader "shaders/mesh3d.vert.hlsl"    "vs_6_0" "shaders/mesh3d_vs_dxil.h"    "g_mesh3d_vs_dxil"
Compile-ShaderToHeader "shaders/mesh3d.frag.hlsl"    "ps_6_0" "shaders/mesh3d_fs_dxil.h"    "g_mesh3d_fs_dxil"
Compile-ShaderToHeader "shaders/overlay2d.vert.hlsl" "vs_6_0" "shaders/overlay2d_vs_dxil.h" "g_overlay2d_vs_dxil"
Compile-ShaderToHeader "shaders/overlay2d.frag.hlsl" "ps_6_0" "shaders/overlay2d_fs_dxil.h" "g_overlay2d_fs_dxil"

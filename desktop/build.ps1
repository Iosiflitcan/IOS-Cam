$ErrorActionPreference = 'Stop'
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (!(Test-Path -LiteralPath $compiler)) { throw 'Este necesar .NET Framework 4.x.' }
$icon = Join-Path $PSScriptRoot 'ios-camera.ico'
$source = Join-Path $PSScriptRoot 'CameraDesk.cs'
$output = Join-Path (Split-Path -Parent $PSScriptRoot) 'IOS-Camera-Desk-iOS.exe'
& $compiler /nologo /target:winexe /optimize+ "/out:$output" "/win32icon:$icon" "/resource:$icon,IOS.icon" `
    /reference:System.Windows.Forms.dll /reference:System.Drawing.dll /reference:System.Web.Extensions.dll /reference:System.Core.dll $source
if ($LASTEXITCODE -ne 0) { throw 'Compilarea aplicației Windows a eșuat.' }
Write-Output $output

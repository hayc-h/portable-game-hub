# Compiles the launcher with the C# compiler that ships with Windows. -Package also builds the release zip in dist\.
#   powershell -ExecutionPolicy Bypass -File build.ps1 [-Package]
param([switch]$Package, [string]$Version = '1.0.0')
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$dist = Join-Path $root 'dist'
New-Item -ItemType Directory -Force $dist | Out-Null

$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
$exe = Join-Path $dist 'Portable Game Hub.exe'
& $csc /nologo /target:winexe /optimize+ "/out:$exe" /reference:System.Windows.Forms.dll (Join-Path $root 'src\launcher\Launcher.cs')
if ($LASTEXITCODE -ne 0) { throw "csc failed ($LASTEXITCODE)" }
"Built $exe"

if ($Package) {
    # explicit list: nothing else can end up in the zip
    $files = @('Portable Game Hub.ps1', 'Start Portable Game Hub.vbs', 'README.md', 'CHANGES.md', 'PortableGameHub.example.json' |
        ForEach-Object { Join-Path $root $_ }) + $exe
    $zip = Join-Path $dist "Portable-Game-Hub-v$Version.zip"
    Compress-Archive -LiteralPath $files -DestinationPath $zip -Force
    "Packaged $zip"
}

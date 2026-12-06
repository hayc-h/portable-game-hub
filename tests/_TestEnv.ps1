# Shared test paths. Dot-sourced by every test entry script. Everything the tests create goes under
# <repo>\.testdata (ignored by git), or under PGH_TEST_ROOT if you set it.
$PghRepo = Split-Path -Parent $PSScriptRoot
if (-not $env:PGH_TEST_ROOT) { $env:PGH_TEST_ROOT = Join-Path $PghRepo '.testdata' }
New-Item -ItemType Directory -Force (Join-Path $env:PGH_TEST_ROOT '_out'), (Join-Path $env:PGH_TEST_ROOT '_shots\scale') | Out-Null
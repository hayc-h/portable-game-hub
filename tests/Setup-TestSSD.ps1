. "$PSScriptRoot\_TestEnv.ps1"
# Builds a fresh dummy SSD + two fake PC profiles under the test data folder. Touches nothing outside the test data folder.
$ErrorActionPreference = 'Stop'
$T = "$env:PGH_TEST_ROOT"
$S = Join-Path $T 'SSD'   # fake SSD root; the fake PCs live next to it, never inside it
$Build = if ($env:PGH_BUILD_DIR) { $env:PGH_BUILD_DIR } else { $PghRepo }

function Reset-Dir([string]$p) {
    if (-not $p.StartsWith("$env:PGH_TEST_ROOT\", [StringComparison]::OrdinalIgnoreCase)) { throw "refusing to reset $p" }
    # rmdir /s does not follow junctions (Remove-Item -Recurse in PS 5.1 can).
    if (Test-Path -LiteralPath $p) { cmd.exe /c "rmdir /s /q `"$p`"" | Out-Null }
    if (Test-Path -LiteralPath $p) { throw "could not reset $p" }
}
foreach ($d in 'SSD','FakePC1','FakePC2','SomewhereElse') { Reset-Dir (Join-Path $T $d) }

# dummy game exe
$exe = Join-Path $T '_out\DummyGame.exe'
if (-not (Test-Path $exe)) {
    Add-Type -TypeDefinition (Get-Content (Join-Path $PSScriptRoot 'DummyGame.cs') -Raw) -OutputAssembly $exe -OutputType WindowsApplication
}
function W([string]$path, [string]$text) { New-Item -ItemType Directory -Force (Split-Path -Parent $path) | Out-Null; Set-Content -LiteralPath $path -Value $text -Encoding ASCII }
function Game([string]$rel, [string]$plan) {
    $p = Join-Path $S "Games\$rel"
    New-Item -ItemType Directory -Force (Split-Path -Parent $p) | Out-Null
    Copy-Item $exe $p
    if ($plan) { Set-Content -LiteralPath ([IO.Path]::ChangeExtension($p, $null).TrimEnd('.') + '.pgh-test.txt') -Value $plan -Encoding ASCII }
}

# Portable System: the build under test + dummy config fixtures
$ps = Join-Path $S 'Portable System'
New-Item -ItemType Directory -Force $ps | Out-Null
Copy-Item (Join-Path $Build 'Portable Game Hub.ps1') $ps
Copy-Item (Join-Path $Build 'Start Portable Game Hub.vbs') $ps -ErrorAction SilentlyContinue
Copy-Item (Join-Path $PSScriptRoot 'fixtures\config.fixture.json') (Join-Path $ps 'PortableGameHub.json')
Copy-Item (Join-Path $PSScriptRoot 'fixtures\oldrules.fixture.json') (Join-Path $ps 'PortableSaves.json')

# --- Games (plans are written per scenario by the test runner; defaults here)
Game 'Ember Blade Falls Twice GOTY Edition\emberblade.exe' 'sleep 1500'
Game 'Harbor City IV\Harbor City IV\HarborCity\HarborCity.exe' 'sleep 1500'
Game 'Schoolyard - Scholarship Edition\Schoolyard.exe' 'sleep 1500'
Game 'Cave Crawlers II\Cave Crawlers II\Crawlers.exe' 'sleep 1500'
Game 'Cave Crawlers II\Cave Crawlers II\Uninstall.exe' ''
Game 'Inkwell\Inkwell.exe' 'sleep 1000'
Game 'Outer Zone - Rogue\OuterZoneApp.exe' 'sleep 1000'
Game 'Brawlforce\Brawlforce_beta.exe' 'sleep 1000'
W (Join-Path $S 'Games\Brawlforce\Saves\save0.sav') 'brawlforce save'
Game 'Hollow Test Game\HollowTest.exe' 'sleep 1000'
Game 'Unknown Game\unknown.exe' 'sleep 1000'
Game 'Copy Test Game\CopyTest.exe' 'sleep 1000'
Game 'Paw Quest III\PawQuest.exe' 'sleep 500'               # v3 rule, but NO Game Saves\Paw Quest III on the SSD (must stop, never create one)
Game 'Arena Clash - Fighting Souls\Arena.exe' 'sleep 500'   # 3.1 'Manual' game
Game 'Street Tales 4\StreetTales4.exe' 'sleep 500'                       # 3.1 'Manual' game
Game 'Junction Found Game\JFG.exe' 'sleep 500'              # new game; PC1 already has a junction into Game Saves for it

# --- Portable saves on the "SSD"
$GS = Join-Path $S 'Game Saves'
W "$GS\Ember Blade\10000000000000001\slot0.dat" 'EMBER PORTABLE SAVE'
W "$GS\Ember Blade\10000000000000001\slot0.dat.bak" 'EMBER PORTABLE SAVE BAK'
W "$GS\Harbor City\savegames\SAVE40001" 'Harbor City CHAPTER TWO PROGRESS (portable)'
W "$GS\Schoolyard Scholarship Edition\SchoolFile1" 'SCHOOLYARD PORTABLE'
W "$GS\Cave Crawlers II\SaveGames\slot1.sav" 'CC2 PORTABLE v1'
W "$GS\Cave Crawlers II\Settings.json" '{"md2":"portable"}'
W "$GS\Inkwell\inkwell_player_data_v1_slot_0.sav" 'INKWELL PORTABLE'
W "$GS\Outer Zone - Rogue\profile.sav" 'OUTERZONE PORTABLE'
W "$GS\Arena Clash\SAVE.sav" 'arena'
W "$GS\Junction Found Game\a.sav" 'JFG PORTABLE'

# --- FakePC1 = main PC (has old arrangements)
$P1 = Join-Path $T 'FakePC1'
foreach ($d in 'AppData\Roaming','AppData\Local','AppData\LocalLow','Documents','Saved Games','Public\Documents') { New-Item -ItemType Directory -Force (Join-Path $P1 $d) | Out-Null }
# Ember Blade: stale junction whose target no longer exists (like the SSD's old drive letter)
cmd.exe /c "mklink /J `"$P1\AppData\Roaming\Ember Blade`" `"$T\OldDriveLetter\Game Saves\Ember Blade`"" | Out-Null
# Outer Zone: junction pointing at a DIFFERENT existing folder (must stop, never follow)
New-Item -ItemType Directory -Force "$T\SomewhereElse\Outer Zone" | Out-Null
W "$T\SomewhereElse\Outer Zone\other.sav" 'OTHER DATA'
cmd.exe /c "mklink /J `"$P1\AppData\Roaming\Outer Zone - Rogue`" `"$T\SomewhereElse\Outer Zone`"" | Out-Null
# Inkwell: correct junction already present
cmd.exe /c "mklink /J `"$P1\AppData\Roaming\Inkwell`" `"$GS\Inkwell`"" | Out-Null
# Schoolyard: real local folder identical to the portable save
W "$P1\Documents\Schoolyard Scholarship Edition\SchoolFile1" 'SCHOOLYARD PORTABLE'
# CC2: local store save with older data + an extra local-only file
$store = "$P1\Public\Documents\SampleStore\Cave Crawlers II\1000000000000001"
W "$store\SaveGames\slot1.sav" 'CC2 LOCAL OLD'
W "$store\SaveGames\local-only.sav" 'CC2 LOCAL ONLY'
# Harbor City: nothing locally (like the second PC)
# Hollow Test Game: a new game with a local save folder for detection
W "$P1\AppData\Roaming\Hollow Test Game\slot_0.sav" 'HOLLOW LOCAL SAVE'
W "$P1\AppData\Roaming\Hollow Test Game\settings.ini" 'fullscreen=1'
W "$P1\AppData\Roaming\Hollow Test Game\logs\output.log" 'junk'
# Copy Test Game: chosen manually, copy+sync method
W "$P1\AppData\Local\CTG Studio\Profile\save.dat" 'CTG LOCAL'
cmd.exe /c "mklink /J `"$P1\AppData\Roaming\JFG Data`" `"$GS\Junction Found Game`"" | Out-Null

# --- FakePC2 = second PC (empty profile)
$P2 = Join-Path $T 'FakePC2'
foreach ($d in 'AppData\Roaming','AppData\Local','AppData\LocalLow','Documents','Saved Games','Public\Documents') { New-Item -ItemType Directory -Force (Join-Path $P2 $d) | Out-Null }
"TestSSD ready."


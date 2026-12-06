param([int]$Port = 8765)
# Mock of the SteamGridDB API v2 for the hub's tests. Listens on http://127.0.0.1:<port>/ ; never touches the internet.
#   good key = GOODKEY123456 (anything else -> 401).  /_stats shows request counters, /_reset clears them, /_ping answers ok.
Add-Type -AssemblyName System.Drawing
$GoodKey = 'GOODKEY123456'
function New-Png([int]$w, [int]$h, [string]$label, [int]$argb) {
    $bmp = New-Object System.Drawing.Bitmap($w, $h); $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.Clear([System.Drawing.Color]::FromArgb($argb))
    $br = [System.Drawing.Brushes]::White; $fs = [Math]::Max(12, [int]($h / 7))
    $f = New-Object System.Drawing.Font('Segoe UI', $fs, [System.Drawing.FontStyle]::Bold)
    $g.DrawString($label, $f, $br, ($w / 12), ($h / 3)); $g.Dispose()
    $ms = New-Object IO.MemoryStream; $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose(); return $ms.ToArray()
}
$imgs = @{
    'portrait.png'  = (New-Png 600 900 'GRID 600x900' (0xFF8A2B55)); 'portrait-b.png' = (New-Png 600 900 'GRID B' (0xFF2B6E8A)); 'portrait-c.png' = (New-Png 600 900 'GRID C' (0xFF6E8A2B))
    'thumb-p.png'   = (New-Png 150 225 'p' (0xFF8A2B55)); 'landscape.png' = (New-Png 920 430 'GRID 920x430' (0xFF2B558A))
    'hero.png'      = (New-Png 1920 620 'HERO' (0xFF1F3A5F)); 'logo.png' = (New-Png 400 160 'LOGO' (0xFF000000)); 'icon.png' = (New-Png 256 256 'ICON' (0xFF5F3A1F))
    'notimage.png'  = [Text.Encoding]::ASCII.GetBytes('this is not a picture, just text pretending to be one')
}
$big = New-Object byte[] (9 * 1024 * 1024); [Array]::Copy([byte[]](0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A), $big, 8)
$base = "http://127.0.0.1:$Port"
$script:stats = @{ api = 0; img = 0; paths = New-Object System.Collections.ArrayList; rate = 0; auth = New-Object System.Collections.ArrayList }
function Item($id, $score, $w, $h, $img, $extra) {
    $o = [ordered]@{ id = $id; score = $score; style = 'alternate'; width = $w; height = $h; url = "$base/img/$img"; thumb = "$base/img/$img"; mime = 'image/png'; nsfw = $false; humor = $false; epilepsy = $false; tags = @(); author = @{ name = 'mock' } }
    if ($extra) { foreach ($k in $extra.Keys) { $o[$k] = $extra[$k] } }
    return $o
}
function Grids($gid) {
    switch ($gid) {
        950 { return @() }                                                             # matched, but no pictures at all
        200 { return @((Item 21 90 600 900 'big.png'), (Item 22 70 600 900 'portrait-b.png'), (Item 23 10 600 900 'portrait.png')) }          # best one is far too large
        300 { return @((Item 31 90 600 900 'notimage.png'), (Item 32 70 600 900 'portrait-c.png')) }                                         # best one is not a picture
        400 { return @((Item 41 80 920 430 'landscape.png'), (Item 42 20 460 215 'landscape.png')) }                                         # only landscape grids
        default {
            return @((Item 1 10 600 900 'portrait.png'), (Item 2 999 600 900 'portrait.png' @{ nsfw = $true }), (Item 3 998 600 900 'portrait.png' @{ humor = $true }),
                     (Item 4 997 600 900 'portrait.png' @{ epilepsy = $true }), (Item 5 996 600 900 'portrait.webm' @{ mime = 'image/webp' }), (Item 6 80 460 215 'landscape.png'),
                     (Item 7 60 600 900 'portrait-b.png'), (Item 8 30 342 482 'portrait-c.png'))
        }
    }
}
$games = @{
    'inkwell' = @(@{ id = 100; name = 'Inkwell'; verified = $true; types = @('steam') }, @{ id = 103; name = "Inkwell: Don't Spill The Ink"; verified = $false })
    'brawlforce' = @(@{ id = 200; name = 'Brawlforce'; verified = $true })
    'schoolyard - scholarship edition' = @(@{ id = 300; name = 'Schoolyard: Scholarship Edition'; verified = $true })
    'schoolyard scholarship edition' = @(@{ id = 300; name = 'Schoolyard: Scholarship Edition'; verified = $true })
    'ember blade falls twice goty edition' = @(@{ id = 400; name = 'Ember Blade: Falls Twice'; verified = $true })
    'borderlands 2' = @(@{ id = 500; name = 'Borderlands 3' }, @{ id = 501; name = 'Borderlands' })
    'paw quest' = @(@{ id = 600; name = 'Paw Quest II' }, @{ id = 601; name = 'Paw Quest III' })
    'hollow test game' = @(@{ id = 700; name = 'Hollow Test Game' }, @{ id = 701; name = 'Hollow Test Game' })
    'junction found game' = @(@{ id = 710; name = 'Junction Found Game'; verified = $true }, @{ id = 711; name = 'Junction Found Game' })
    'harbor city iv' = @(@{ id = 800; name = 'Harbor City IV'; verified = $true })
    'noart game' = @(@{ id = 950; name = 'Noart Game'; verified = $true })
    'cave crawlers ii' = @(@{ id = 960; name = 'Cave Crawlers II'; verified = $true })
    'half-life' = @(@{ id = 970; name = 'Half-Life'; verified = $true }, @{ id = 971; name = 'Half-Life 2'; verified = $true }, @{ id = 972; name = 'Half-Life: Alyx'; verified = $true })
    'portal' = @(@{ id = 980; name = 'Portal'; verified = $true })
}
$l = New-Object System.Net.HttpListener; $l.Prefixes.Add("$base/"); $l.Start()
$rateOnce = $true
while ($l.IsListening) {
    $ctx = $l.GetContext(); $req = $ctx.Request; $res = $ctx.Response
    try {
        $path = $req.Url.AbsolutePath; $q = $req.Url.Query
        $json = $null; $status = 200; $bytes = $null; $ctype = 'application/json'; $big2 = $false
        if ($path -eq '/_ping') { $bytes = [Text.Encoding]::UTF8.GetBytes('ok'); $ctype = 'text/plain' }
        elseif ($path -eq '/_reset') { $script:stats = @{ api = 0; img = 0; paths = New-Object System.Collections.ArrayList; rate = 0; auth = New-Object System.Collections.ArrayList }; $rateOnce = $true; $bytes = [Text.Encoding]::UTF8.GetBytes('reset'); $ctype = 'text/plain' }
        elseif ($path -eq '/_stats') { $json = @{ api = $script:stats.api; img = $script:stats.img; paths = @($script:stats.paths); rate = $script:stats.rate; auth = @($script:stats.auth) } }
        elseif ($path -like '/img/*') {
            $script:stats.img++; $name = $path.Substring(5); $ctype = 'image/png'
            if ($name -eq 'big.png') { $big2 = $true } elseif ($imgs.ContainsKey($name)) { $bytes = $imgs[$name] } else { $status = 404; $bytes = [Text.Encoding]::UTF8.GetBytes('no') }
        }
        elseif ($path -like '/api/v2/*') {
            $script:stats.api++; [void]$script:stats.paths.Add($path + $q)
            $auth = $req.Headers['Authorization']; [void]$script:stats.auth.Add([string]($auth -eq "Bearer $GoodKey"))
            if ($auth -ne "Bearer $GoodKey") { $status = 401; $json = @{ success = $false; errors = @('Invalid API key') } }
            else {
                $p = $path.Substring(8)
                if ($p -like 'search/autocomplete/*') {
                    $term = [Uri]::UnescapeDataString($p.Substring(20)).ToLowerInvariant()
                    if ($term -eq 'ratelimit game') {
                        if ($rateOnce) { $rateOnce = $false; $script:stats.rate++; $status = 429; $res.Headers.Add('Retry-After', '1'); $json = @{ success = $false; errors = @('Too many requests') } }
                        else { $json = @{ success = $true; data = @(@{ id = 990; name = 'Ratelimit Game'; verified = $true }) } }
                    }
                    elseif ($term -eq 'slow game') { Start-Sleep -Seconds 7; $json = @{ success = $true; data = @() } }
                    elseif ($term -eq 'huge game') { $json = @{ success = $true; data = @(@{ id = 1; name = ('x' * 1300000) }) } }
                    elseif ($games.ContainsKey($term)) { $json = @{ success = $true; data = @($games[$term]) } }
                    else { $json = @{ success = $true; data = @() } }
                }
                elseif ($p -like 'games/steam/*') {
                    $id = $p.Substring(12)
                    if ($id -eq '4242') { $json = @{ success = $true; data = @{ id = 800; name = 'Harbor City IV'; verified = $true } } }
                    elseif ($id -eq '999') { $json = @{ success = $true; data = @{ id = 960; name = 'Cave Crawlers II' } } }
                    else { $status = 404; $json = @{ success = $false; errors = @('Game not found') } }
                }
                elseif ($p -match '^(grids|heroes|logos|icons)/game/(\d+)$') {
                    $kind = $Matches[1]; $gid = [int]$Matches[2]
                    $data = switch ($kind) {
                        'grids' { Grids $gid }
                        'heroes' { @((Item 51 70 1920 620 'hero.png'), (Item 52 99 1920 620 'hero.png' @{ nsfw = $true })) }
                        'logos' { @((Item 61 70 400 160 'logo.png')) }
                        default { @((Item 71 70 256 256 'icon.png')) }
                    }
                    if ($gid -eq 200 -and $kind -ne 'grids') { $data = @() }
                    $json = @{ success = $true; data = @($data | Where-Object { $_ }) }
                }
                else { $status = 404; $json = @{ success = $false; errors = @('Not found') } }
            }
        }
        else { $status = 404; $bytes = [Text.Encoding]::UTF8.GetBytes('nope'); $ctype = 'text/plain' }
        $res.StatusCode = $status; $res.ContentType = $ctype
        if ($big2) { $res.ContentLength64 = $big.Length; $res.OutputStream.Write($big, 0, $big.Length) }
        else {
            if ($json) { $bytes = [Text.Encoding]::UTF8.GetBytes(($json | ConvertTo-Json -Depth 6 -Compress)) }
            $res.ContentLength64 = $bytes.Length; $res.OutputStream.Write($bytes, 0, $bytes.Length)
        }
    } catch { try { $res.StatusCode = 500 } catch {} }
    finally { try { $res.Close() } catch {} }
}

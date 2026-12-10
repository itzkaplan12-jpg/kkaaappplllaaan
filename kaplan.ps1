<#
  kaplan - one command, start to finish

  run this on the home PC. it installs what it needs itself.

      .\kaplan.ps1 -Playlist "https://site/watch/one-piece" -Start 359 -End 408

  first run only: a browser tab opens asking to sign in to google.
  that is the drive link. approve it, close the tab, it carries on alone.

  what happens, in order:
    installs yt-dlp and rclone if they are missing
    links your google drive if it is not linked yet
    downloads the episodes at a small size
    uploads them to drive
    writes links.txt, in order, ready to paste into kaplan

  no playlist? put one link per line in episodes.txt and use:
      .\kaplan.ps1 -List .\episodes.txt -Start 359

  already uploaded, just need the list again:
      .\kaplan.ps1 -LinksOnly
#>

[CmdletBinding()]
param(
    [string] $Playlist,
    [string] $List,
    [int]    $Start = 359,
    [int]    $End   = 408,
    [int]    $Height = 480,
    [string] $Remote = 'gdrive',
    [string] $Folder = 'kaplan/one-piece',
    [string] $Out    = (Join-Path $PSScriptRoot 'episodes'),
    [switch] $LinksOnly,
    [switch] $Reencode
)

$ErrorActionPreference = 'Stop'

function Say($m) { Write-Host "  $m" -ForegroundColor Cyan }
function Die($m) { Write-Host "  $m" -ForegroundColor Red; exit 1 }

Say ''
Say 'kaplan'

# ------------------------------------------------------------- find / install
function Locate($name, $paths) {
    $c = Get-Command $name -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    foreach ($p in $paths) { if (Test-Path $p) { return $p } }
    $pkgs = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages'
    if (Test-Path $pkgs) {
        $hit = Get-ChildItem $pkgs -Recurse -Filter $name -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($hit) { return $hit.FullName }
    }
    return $null
}

function Install($id, $label) {
    $w = Get-Command winget -ErrorAction SilentlyContinue
    if (-not $w) { Die "$label is missing and winget is not available. update Windows, then rerun." }
    Say "installing $label (one time)"
    & $w.Source install --id $id -e --silent --accept-package-agreements --accept-source-agreements | Out-Null
}

$ytPaths = @(
    (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\yt-dlp.exe'),
    (Join-Path $env:LOCALAPPDATA 'Programs\yt-dlp\yt-dlp.exe'),
    'C:\ProgramData\chocolatey\bin\yt-dlp.exe'
)
$rcPaths = @(
    (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\rclone.exe'),
    'C:\Program Files\rclone\rclone.exe',
    (Join-Path $env:LOCALAPPDATA 'Programs\rclone\rclone.exe')
)

$yt = Locate 'yt-dlp.exe' $ytPaths
if (-not $LinksOnly -and -not $yt) {
    Install 'yt-dlp.yt-dlp' 'yt-dlp'
    $yt = Locate 'yt-dlp.exe' $ytPaths
    if (-not $yt) { Die 'yt-dlp install did not land. install it from yt-dlp.github.io, then rerun.' }
}

$rc = Locate 'rclone.exe' $rcPaths
if (-not $rc) {
    Install 'Rclone.Rclone' 'rclone'
    $rc = Locate 'rclone.exe' $rcPaths
    if (-not $rc) { Die 'rclone install did not land. install it from rclone.org, then rerun.' }
}

Say "yt-dlp  $yt"
Say "rclone  $rc"

# ------------------------------------------------------------------ drive link
$remotes = & $rc listremotes 2>$null
if ($remotes -notmatch "^$Remote`:$") {
    Say "linking google drive - a browser tab will open, sign in and approve"
    & $rc config create $Remote drive scope=drive
    if ($LASTEXITCODE -ne 0) { Die 'drive link failed. run: rclone config' }
    $remotes = & $rc listremotes 2>$null
    if ($remotes -notmatch "^$Remote`:$") { Die "drive still not linked as '$Remote'." }
}
Say "drive   linked as $Remote"

if (-not (Test-Path $Out)) { New-Item -ItemType Directory -Path $Out -Force | Out-Null }

# -------------------------------------------------------------------- download
if (-not $LinksOnly) {
    $dlArgs = @(
        '-f', "bv*[height<=$Height]+ba/b[height<=$Height]",
        '--merge-output-format', 'mp4',
        '--no-part',
        '--retries', '10',
        '--fragment-retries', '10',
        '--download-archive', (Join-Path $Out '.archive.txt'),
        '--no-playlist'
    )

    if ($Playlist) {
        $dlArgs = $dlArgs | Where-Object { $_ -ne '--no-playlist' }
        $dlArgs += @('--yes-playlist', '--playlist-start', $Start, '--playlist-end', $End)
        Say "downloading $Start to $End at ${Height}p"
        & $yt @dlArgs '-o' (Join-Path $Out '%(playlist_index)0000 - %(title)s.%(ext)s') $Playlist
    }
    elseif ($List) {
        if (-not (Test-Path $List)) { Die "list file not found: $List" }
        $urls = Get-Content $List | Where-Object { $_.Trim() -and -not $_.Trim().StartsWith('#') }
        $n = $Start
        foreach ($u in $urls) {
            Say "episode $n"
            & $yt @dlArgs '-o' (Join-Path $Out ('{0:0000} - episode {0}.%(ext)s' -f $n)) $u.Trim()
            $n++
        }
    }
    else {
        Die 'give me -Playlist or -List'
    }

    # ------------------------------------------------------------------ shrink
    if ($Reencode) {
        $ff = Get-Command 'ffmpeg' -ErrorAction SilentlyContinue
        if (-not $ff) { Say 'ffmpeg missing, skipping reencode.' }
        else {
            Get-ChildItem $Out -Filter *.mp4 | ForEach-Object {
                Say "shrinking $($_.Name)"
                $dst = Join-Path $_.DirectoryName ($_.BaseName + '-small.mp4')
                & $ff.Source -y -i $_.FullName -vf "scale=-2:$Height" -c:v libx264 -preset veryfast `
                    -crf 28 -c:a aac -b:a 96k -movflags +faststart $dst
                if ($LASTEXITCODE -eq 0) { Remove-Item $_.FullName -Force }
            }
        }
    }

    # ------------------------------------------------------------------ upload
    Say "uploading to ${Remote}:$Folder"
    & $rc copy $Out "${Remote}:$Folder" --include "*.mp4" --transfers 2 --retries 5
    if ($LASTEXITCODE -ne 0) { Die "upload failed with $LASTEXITCODE" }
}

# ----------------------------------------------------------------------- links
$files = & $rc lsf "${Remote}:$Folder" --include "*.mp4"
if (-not $files) { Die "no mp4s found in ${Remote}:$Folder" }

$rows = @()
foreach ($f in ($files | Sort-Object)) {
    $num = 0
    if ($f -match '^\s*(\d{3,4})') { $num = [int]$Matches[1] }
    elseif ($f -match '(\d{3,4})')   { $num = [int]$Matches[1] }

    $link = & $rc link "${Remote}:$Folder/$f" 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $link) { Say "no link for $f"; continue }
    $rows += [pscustomobject]@{ n = $num; name = $f; url = ($link | Select-Object -First 1).Trim() }
}

$rows = $rows | Sort-Object n
$dest = Join-Path $PSScriptRoot 'links.txt'
$rows | ForEach-Object { '{0} | {1}' -f $_.name, $_.url } | Set-Content -Path $dest -Encoding UTF8

Say ''
Say "$($rows.Count) links written to links.txt"
if ($rows.Count -gt 0) {
    Say "range: $($rows[0].n) to $($rows[-1].n)"
    Say ''
    Say 'now: kaplan -> star 3 -> bulk import -> paste links.txt'
    Say "     start number $($rows[0].n) -> import"
}
Say ''

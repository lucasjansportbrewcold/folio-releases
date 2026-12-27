# The released Ambo, installed on this clean machine; its own server is asked to get Claude Code and Codex ready.
# It stops where a person would sign in. No account is used.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
function Say($t) { Write-Host ("{0:HH:mm:ss} {1}" -f (Get-Date), $t) }
foreach ($p in 'claude', 'codex', 'winget') { $c = Get-Command $p -ErrorAction SilentlyContinue; Say "$p before: $(if ($c) { $c.Source } else { 'not here' })" }

$version = '0.1.1075'
gh release download "v$version" -R $env:GITHUB_REPOSITORY -p "Ambo_${version}_x64-setup.exe" -D $env:RUNNER_TEMP
Start-Process "$env:RUNNER_TEMP\Ambo_${version}_x64-setup.exe" -ArgumentList '/S' -Wait
$exe = Get-ChildItem "$env:LOCALAPPDATA", "$env:ProgramFiles" -Recurse -Filter ambo-server.exe -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $exe) { throw 'the server is not installed' }
Say "installed: $($exe.FullName)"

$data = "$env:RUNNER_TEMP\ambo-data"; New-Item -ItemType Directory -Force $data | Out-Null
$i = [System.Diagnostics.ProcessStartInfo]::new($exe.FullName)
'--desktop', '--level', 'collab' | ForEach-Object { $i.ArgumentList.Add($_) }
$i.WorkingDirectory = $exe.DirectoryName; $i.UseShellExecute = $false; $i.CreateNoWindow = $true
$i.RedirectStandardInput = $true
$i.Environment['AMBO_TRIAL'] = '1'; $i.Environment['FOLIO_DATA_DIR'] = $data; $i.Environment['PORT'] = '4391'; $i.Environment['HOST'] = '127.0.0.1'
$i.Environment['FOLIO_NO_UPDATE'] = '1'; $i.Environment.Remove('GH_TOKEN') | Out-Null; $i.Environment.Remove('GITHUB_TOKEN') | Out-Null
$server = [System.Diagnostics.Process]::Start($i)
for ($n = 0; $n -lt 120 -and -not (Test-Path "$data\access-token"); $n++) { Start-Sleep -Milliseconds 500 }
$h = @{ Authorization = "Bearer $((Get-Content "$data\access-token" -Raw).Trim())" }
$api = 'http://127.0.0.1:4391/api/providers'
for ($n = 0; $n -lt 60; $n++) { try { Invoke-RestMethod $api -Headers $h -TimeoutSec 30 | Out-Null; break } catch { Start-Sleep 1 } }

function Row($id) { (Invoke-RestMethod $api -Headers $h -TimeoutSec 60) | Where-Object id -eq $id | Select-Object id, installed, loggedIn, canConnect, version, executablePath | ConvertTo-Json -Compress }
$good = $true
foreach ($id in 'claude-code', 'codex') {
  Say "=== $id"; Say (Row $id)
  try { $s = Invoke-RestMethod "$api/$id/ready" -Method Post -Headers $h -ContentType 'application/json' -Body '{}' } catch { Say "POST refused: $_"; $good = $false; continue }
  $began = Get-Date; $last = ''; $signing = $null
  while (((Get-Date) - $began).TotalMinutes -lt 7) {
    # (of the page only where it is: its query is one-time, but these logs are public)
    $page = if ($s.url) { ([uri]$s.url).GetLeftPart([System.UriPartial]::Path) } else { '' }
    $now = "$($s.step) why=$($s.why) code=$($s.code) page=$page"
    if ($now -ne $last) { Say $now; $last = $now }
    if ($s.step -in 'done', 'failed') { break }
    if ($s.step -eq 'signing-in') { if (-not $signing) { $signing = Get-Date }; if ($page -or ((Get-Date) - $signing).TotalSeconds -gt 60) { break } }
    Start-Sleep 1
    $s = Invoke-RestMethod "$api/$id/ready" -Headers $h
  }
  Say ("after {0:n0} s" -f ((Get-Date) - $began).TotalSeconds)
  Say (Row $id)
  $ok = $s.step -eq 'signing-in' -and $page; $good = $good -and $ok
  Say $(if ($ok) { 'GOOD: installed, and its sign-in page is there' } else { 'NOT GOOD' })
  Get-CimInstance Win32_Process | Where-Object Name -match '^(claude|codex|winget|node)' | ForEach-Object { Say "runs: $($_.Name) $($_.ProcessId) $($_.ExecutablePath)" }
  Invoke-RestMethod "$api/$id/ready" -Method Delete -Headers $h | Out-Null
  Start-Sleep 4
  $left = @(Get-CimInstance Win32_Process | Where-Object Name -match '^(claude|codex|winget)')
  Say "left after Cancel: $($left.Count) $($left.Name -join ' ')"
  if ($left) { $good = $false }
  if (-not $ok) {
    $pkg = @{ 'claude-code' = 'Anthropic.ClaudeCode'; codex = 'OpenAI.Codex' }[$id]
    Say "by hand: winget install $pkg"
    if (Get-Command winget -ErrorAction SilentlyContinue) { winget install --id $pkg --exact --source winget --silent --accept-package-agreements --accept-source-agreements --disable-interactivity 2>&1 | Where-Object { $_ -match '\w' } | Select-Object -Last 15 }
    Get-ChildItem "$env:LOCALAPPDATA\Microsoft\WinGet\Links", "$env:LOCALAPPDATA\Microsoft\WinGet\Packages\*" -ErrorAction SilentlyContinue | ForEach-Object { Say $_.FullName }
  }
}
Get-ChildItem $data -Filter *.log -Recurse | ForEach-Object { Get-Content $_ | Select-String 'ready|winget|error|panic' | Select-Object -Last 15 }
$server.StandardInput.Close()
if (-not $server.WaitForExit(15000)) { $server.Kill($true) }
if (-not $good) { exit 1 }

# Installs, updates or removes the Pilotlight agent on Windows 10 or later.
# In PowerShell, as administrator:
#   powershell -ExecutionPolicy Bypass -File install.ps1              install or update
#   powershell -ExecutionPolicy Bypass -File install.ps1 -Uninstall
param([switch]$Uninstall)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'  # Downloads are many times slower with it.

$python = '3.14.11'
$sums = @{
    amd64 = '52b9775fe08eb7344068fb2ea161482cd78fdccbbe921603271cd60aaaec5964'
    arm64 = 'e3468b4af2bec7dd6390a271f347213b1a18658b0bf33a9d2b73554a2fba536e'
}
$name = 'Pilotlight'
$app = Join-Path $env:ProgramFiles $name
$data = Join-Path $env:ProgramData $name
$config = Join-Path $data 'config.json'
$port = 52741

function Stop-Agent {
    if (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue) { Stop-ScheduledTask -TaskName $name }
    for ($i = 0; $i -lt 20; $i++) {
        $running = Get-Process python -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$app\*" }
        if (-not $running) { return }
        $running | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 250
    }
}

# Only these accounts, by number because their names are translated.
function Set-Access($path, $service) {
    icacls $path /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' "*S-1-5-19:(OI)(CI)$service" /Q | Out-Null
    if ($LASTEXITCODE) { throw "Couldn't set who can read $path." }
}

$me = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host 'This needs an administrator: right-click Start, choose Terminal (Admin) or PowerShell (Admin), and run it there.'
    exit 1
}

if ($Uninstall) {
    Stop-Agent
    Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue
    Remove-NetFirewallRule -Name $name -ErrorAction SilentlyContinue
    foreach ($folder in $app, $data) { if (Test-Path $folder) { Remove-Item $folder -Recurse -Force } }
    Write-Host 'Removed.'
    exit
}

$machine = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
$kind = $machine.ToLower()
if (-not $sums.ContainsKey($kind)) { Write-Host 'This needs 64-bit Windows.'; exit 1 }
if ([Environment]::OSVersion.Version.Major -lt 10) { Write-Host 'This needs Windows 10 or later.'; exit 1 }

# Ask first, so nothing is half done if there's no key.
if (-not (Test-Path $config)) {
    $key = $env:PL_KEY
    if (-not $key) {
        $secret = Read-Host 'Network key (Pilotlight > Settings > General on your Mac)' -AsSecureString
        $key = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($secret))
    }
    if (-not $key.Trim()) { Write-Host 'No key given.'; exit 1 }
}

# Python itself, from python.org, checked against the sum above. Only Pilotlight uses it.
$runtime = Join-Path $app "python-$python"
if (-not (Test-Path (Join-Path $runtime 'python.exe'))) {
    Write-Host 'Downloading Python...'
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $zip = Join-Path $env:TEMP "pilotlight-python-$PID.zip"
    Invoke-WebRequest "https://www.python.org/ftp/python/$python/python-$python-embed-$kind.zip" -OutFile $zip -UseBasicParsing
    if ((Get-FileHash $zip -Algorithm SHA256).Hash -ne $sums[$kind]) { Remove-Item $zip; throw "The Python download isn't what it should be. Nothing was installed." }
}
Stop-Agent
if (Test-Path $app) { Get-ChildItem $app -Directory -Filter 'python-*' | Where-Object { $_.FullName -ne $runtime } | Remove-Item -Recurse -Force }
if ($zip) { Expand-Archive $zip $runtime -Force; Remove-Item $zip }
Copy-Item (Join-Path $PSScriptRoot 'pilotlight-windows.py'), (Join-Path $PSScriptRoot 'pilotlight-agent.py') $app -Force

New-Item (Join-Path $data 'state') -ItemType Directory -Force | Out-Null
Set-Access $data 'RX'
Set-Access (Join-Path $data 'state') 'M'
if ($key) {
    $settings = [ordered]@{ networkKey = $key.Trim(); name = [Net.Dns]::GetHostName(); port = $port; agentID = [guid]::NewGuid().ToString().ToUpper() }
    [IO.File]::WriteAllText($config, ($settings | ConvertTo-Json))
}

# Lets it list containers. (Docker's group is powerful; the agent only ever sends GET requests.)
if (Get-LocalGroup docker-users -ErrorAction SilentlyContinue) {
    Add-LocalGroupMember docker-users -Member 'S-1-5-19' -ErrorAction SilentlyContinue
}
# Windows fetches a site's root certificate the first time it needs it; Python doesn't. The speed test does need it.
try { Invoke-WebRequest 'https://speed.cloudflare.com/__down?bytes=1' -UseBasicParsing | Out-Null } catch { }

# Home and office networks and Tailscale can connect; the internet can't.
Remove-NetFirewallRule -Name $name -ErrorAction SilentlyContinue
New-NetFirewallRule -Name $name -DisplayName 'Pilotlight' -Direction Inbound -Protocol TCP -LocalPort $port -Action Allow `
    -Program (Join-Path $runtime 'python.exe') `
    -RemoteAddress 'LocalSubnet', '10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16', '100.64.0.0/10', 'fd7a:115c:a1e0::/48' | Out-Null

$action = New-ScheduledTaskAction -Execute (Join-Path $runtime 'python.exe') -Argument "-I `"$app\pilotlight-windows.py`"" -WorkingDirectory $app
$account = New-ScheduledTaskPrincipal -UserId 'S-1-5-19' -LogonType ServiceAccount
$options = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
    -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
# The second one brings it back within five minutes if it ever stops.
$triggers = (New-ScheduledTaskTrigger -AtStartup),
    (New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 5))
Register-ScheduledTask -TaskName $name -Action $action -Principal $account -Settings $options -Trigger $triggers `
    -Description 'Shares this PC''s stats with Pilotlight.' -Force | Out-Null
Start-ScheduledTask -TaskName $name

for ($i = 0; $i -lt 30; $i++) {
    Start-Sleep -Milliseconds 500
    if (Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue) {
        Write-Host "Running. In Pilotlight on your Mac, click + and enter: $([Net.Dns]::GetHostName())"
        exit
    }
}
Write-Host 'It didn''t start. Its log:'
Get-Content (Join-Path $data 'state\agent.log') -Tail 20 -ErrorAction SilentlyContinue
exit 1

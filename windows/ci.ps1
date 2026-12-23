# What the workflow runs. Results go into annotations, which anyone can read.
$ErrorActionPreference = 'Continue'
$state = "$env:ProgramData\Pilotlight\state"
$failures = 0
$env:PYTHONIOENCODING = 'utf-8'

function Say($level, $title, $text) {
    $safe = ($text -join "`n").Replace('%', '%25').Replace("`r", '').Replace("`n", '%0A')
    if ($safe.Length -gt 3800) { $safe = $safe.Substring(0, 3800) }
    Write-Host "::$level title=$title::$safe"
}

function Step($title, [scriptblock]$work) {
    $global:LASTEXITCODE = 0
    try { $out = & $work 2>&1 | Out-String } catch { $out = "$_"; $global:LASTEXITCODE = 1 }
    if ($LASTEXITCODE) { $script:failures++; Say error $title $out } else { Say notice $title $out }
}

# Together, as in the download.
New-Item package -ItemType Directory -Force | Out-Null
Copy-Item windows\install.ps1, windows\pilotlight-windows.py, linux\pilotlight-agent.py package
function Installer { powershell -NonInteractive -ExecutionPolicy Bypass -File package\install.ps1 @args }

Step 'Install' { Installer }
if ($failures) { exit 1 }
Step 'What it reports' { python windows\test.py }
Step 'Case type' {
    "Windows says $((Get-CimInstance Win32_SystemEnclosure).ChassisTypes)"
    $exe = (Get-ChildItem "$env:ProgramFiles\Pilotlight\python-*\python.exe").FullName
    & $exe -c "import runpy; m = runpy.run_path(r'$env:ProgramFiles\Pilotlight\pilotlight-windows.py', run_name='x'); print('Pilotlight says', m['case_number'](), m['form']())"
}
Step 'Accounts' {
    $p = Get-CimInstance Win32_Process -Filter "Name='python.exe'" | Where-Object CommandLine -like '*pilotlight-windows*'
    $owner = (Invoke-CimMethod -InputObject $p -MethodName GetOwner).User
    "Runs as $owner, $([int]($p.WorkingSetSize / 1MB)) MB, $(($p.KernelModeTime + $p.UserModeTime) / 1e7) s of processor time in $([int]((Get-Date) - $p.CreationDate).TotalSeconds) s"
    icacls "$env:ProgramData\Pilotlight\config.json"
    if ($owner -ne 'LOCAL SERVICE') { exit 1 }
}

# As after a restart: pretend it last ran before this boot.
Step 'Notices a restart' {
    Stop-ScheduledTask Pilotlight; Start-Sleep 2
    $file = "$state\state.json"; $was = Get-Content $file -Raw | ConvertFrom-Json
    "Boot ID $($was.bootID)"
    $was.bootID = '1'; [IO.File]::WriteAllText($file, ($was | ConvertTo-Json -Depth 5))
    Start-ScheduledTask Pilotlight; Start-Sleep 25
    python windows\test.py | Select-String '^events'
}
Step 'Notices a crash' {
    Stop-ScheduledTask Pilotlight; Start-Sleep 2
    $file = "$state\state.json"; $was = Get-Content $file -Raw | ConvertFrom-Json
    $was.bootID = '1'; [IO.File]::WriteAllText($file, ($was | ConvertTo-Json -Depth 5))
    Write-EventLog -LogName System -Source EventLog -EventId 6008 -EntryType Error -Message 'Test'
    Start-ScheduledTask Pilotlight; Start-Sleep 25
    python windows\test.py localhost --event unexpectedRestart | Select-String '^events'
}
Step 'Speed test' {
    Stop-ScheduledTask Pilotlight; Start-Sleep 2
    $env:PILOTLIGHT_CONFIG = "$env:ProgramData\Pilotlight\config.json"; $env:STATE_DIRECTORY = "$env:TEMP\pl-state"
    $exe = (Get-ChildItem "$env:ProgramFiles\Pilotlight\python-*\python.exe").FullName
    $p = Start-Process $exe -ArgumentList '-I', "`"$env:ProgramFiles\Pilotlight\pilotlight-windows.py`"", '--console', '--test-speed' -PassThru -RedirectStandardOutput out.txt -RedirectStandardError err.txt
    Start-Sleep 45
    python windows\test.py localhost --speed | Select-String '^internet|^A wrong|^docker'
    $code = $LASTEXITCODE
    Stop-Process $p -Force; Get-Content out.txt, err.txt
    if (Select-String 'Speed test failed' err.txt | Where-Object Line -notlike '*429*') { $code = 1 }
    $global:LASTEXITCODE = $code
}
Step 'Comes back by itself' {
    Start-ScheduledTask Pilotlight; Start-Sleep 5
    Get-Process python | Where-Object Path -like '*Pilotlight*' | Stop-Process -Force
    $start = Get-Date
    while (((Get-Date) - $start).TotalSeconds -lt 330) {
        Start-Sleep 5
        if (Get-NetTCPConnection -LocalPort 52741 -State Listen -ErrorAction SilentlyContinue) { break }
    }
    "Back after $([int]((Get-Date) - $start).TotalSeconds) s"
    if (((Get-Date) - $start).TotalSeconds -ge 330) { $global:LASTEXITCODE = 1 }
}
Step 'Bonjour' { python windows\test-bonjour.py }
Step 'Update keeps the key' {
    $before = Get-Content "$env:ProgramData\Pilotlight\config.json" -Raw
    $env:PL_KEY = ''; Installer
    if ($before -ne (Get-Content "$env:ProgramData\Pilotlight\config.json" -Raw)) { $global:LASTEXITCODE = 1 }
}
Step 'Log' { Get-Content "$state\agent.log" }
Step 'Uninstall' {
    Installer -Uninstall
    if ((Test-Path "$env:ProgramFiles\Pilotlight") -or (Test-Path "$env:ProgramData\Pilotlight") -or (Get-ScheduledTask Pilotlight -ErrorAction SilentlyContinue)) { $global:LASTEXITCODE = 1 }
}
exit $failures

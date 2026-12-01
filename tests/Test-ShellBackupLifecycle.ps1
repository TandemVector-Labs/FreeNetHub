[CmdletBinding()]
param()
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest

$repo=(Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
$package=Join-Path $repo 'windows\standalone'
$installer=Join-Path $package 'Install-FreeNetHubShell.ps1'
$rollback=Join-Path $package 'Rollback-FreeNetHubShell.ps1'
$manifest=Get-Content -LiteralPath (Join-Path $package 'MANIFEST.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$exeRow=@($manifest.files | Where-Object name -eq 'FreeNetHub.exe')
if($exeRow.Count -ne 1){throw 'Unexpected standalone manifest'}
$expected=[string]$exeRow[0].sha256
if(@(Get-Process -Name FreeNetHub -ErrorAction SilentlyContinue).Count -ne 0){
    throw 'Refusing isolated rollback regression: FreeNetHub process already running.'
}
$native=Join-Path $PSHOME 'pwsh.exe'
if(-not (Test-Path -LiteralPath $native)){throw 'Windows pwsh.exe missing.'}
$temp=Join-Path ([IO.Path]::GetTempPath()) ('fnh-shell-backup-regression-'+[Guid]::NewGuid().ToString('N'))
$root=Join-Path $temp 'QA Installation Root'
$appData=Join-Path $temp 'Isolated APPDATA'
$shortcut=Join-Path $appData 'Microsoft\Windows\Start Menu\Programs\FreeNet Hub.lnk'
$oldExeText='FNH_PREEXISTING_EXECUTABLE_FIXTURE'
$oldIconText='FNH_PREEXISTING_ICON_FIXTURE'
$oldStatusText='{"original":true}'
$sentinel='FNH_PREVIOUS_BACKUP_MUST_REMAIN_BYTE_IDENTICAL'
$preexisting=@()
$tests=0
$ownedProcess=$null
$foreignProcess=$null
function Assert-True([bool]$condition,[string]$label){
    if(-not $condition){throw ('BACKUP_REGRESSION_FAIL '+$label)}
    $script:tests++
}
function Invoke-Isolated([string]$file,[string]$argumentText){
    $psi=[Diagnostics.ProcessStartInfo]::new()
    $psi.FileName=$native
    $psi.UseShellExecute=$false
    $psi.WorkingDirectory=$root
    $psi.Arguments='-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "'+$file+'" '+$argumentText
    $psi.RedirectStandardOutput=$true
    $psi.RedirectStandardError=$true
    $psi.EnvironmentVariables['APPDATA']=$appData
    $process=[Diagnostics.Process]::Start($psi)
    try {
        $stdout=$process.StandardOutput.ReadToEnd()
        $stderr=$process.StandardError.ReadToEnd()
        if(-not $process.WaitForExit(20000)){throw ('Isolated script timed out: '+$file)}
        if($process.ExitCode -ne 0){throw ('Isolated script failed: '+$file+' '+$stdout+' '+$stderr)}
    } finally {
        if(-not $process.HasExited){$process.Kill();[void]$process.WaitForExit(2000)}
        $process.Dispose()
    }
}
try{
    New-Item -ItemType Directory -Force -Path (Join-Path $root 'app'),(Join-Path $root 'backup'),(Split-Path -Parent $shortcut) | Out-Null
    [IO.File]::WriteAllText((Join-Path $root 'app\FreeNetHub.ps1'),'exit 0',[Text.Encoding]::UTF8)
    [IO.File]::WriteAllText((Join-Path $root 'FreeNetHub.exe'),$oldExeText,[Text.Encoding]::UTF8)
    [IO.File]::WriteAllText((Join-Path $root 'FreeNetHub.ico'),$oldIconText,[Text.Encoding]::UTF8)
    [IO.File]::WriteAllText((Join-Path $root 'SHELL_HOST_STATUS.json'),$oldStatusText,[Text.Encoding]::UTF8)
    Assert-True (-not (Test-Path -LiteralPath $shortcut)) 'shortcut is initially absent'

    # Pre-existing backups emulate a previous install at every adjacent second:
    # the old filename-only-to-the-second implementation overwrites one of these.
    $start=Get-Date
    foreach($s in -5..60){
        $name='shell-v42-'+$start.AddSeconds($s).ToString('yyyyMMdd-HHmmss')
        $candidate=Join-Path (Join-Path $root 'backup') $name
        New-Item -ItemType Directory -Path $candidate | Out-Null
        [IO.File]::WriteAllText((Join-Path $candidate 'FreeNetHub.exe'),$sentinel,[Text.Encoding]::UTF8)
        $preexisting+= $candidate
    }

    $rootArg='-Root "'+$root+'"'
    Invoke-Isolated $installer $rootArg
    $first=Get-Content -LiteralPath (Join-Path $root 'SHELL_HOST_STATUS.json') -Raw -Encoding UTF8 |ConvertFrom-Json
    $firstBackup=[string]$first.backup
    Assert-True ($firstBackup.StartsWith((Join-Path $root 'backup'),[StringComparison]::OrdinalIgnoreCase)) 'first backup confined to fixture'
    Assert-True ((Test-Path -LiteralPath $firstBackup -PathType Container)) 'first backup exists'
    Assert-True ([IO.File]::ReadAllText((Join-Path $firstBackup 'FreeNetHub.exe')).Equals($oldExeText)) 'first backup retains original'
    Assert-True ((Get-FileHash -LiteralPath (Join-Path $root 'FreeNetHub.exe') -Algorithm SHA256).Hash -eq $expected) 'first installed exe hash'
    Assert-True ((Test-Path -LiteralPath $shortcut)) 'first isolated shortcut created'

    Invoke-Isolated $installer $rootArg
    $second=Get-Content -LiteralPath (Join-Path $root 'SHELL_HOST_STATUS.json') -Raw -Encoding UTF8 |ConvertFrom-Json
    $secondBackup=[string]$second.backup
    Assert-True (-not $firstBackup.Equals($secondBackup,[StringComparison]::OrdinalIgnoreCase)) 'distinct backup for each install'
    Assert-True ((Test-Path -LiteralPath $secondBackup -PathType Container)) 'second backup exists'
    Assert-True ((Get-FileHash -LiteralPath (Join-Path $secondBackup 'FreeNetHub.exe') -Algorithm SHA256).Hash -eq $expected) 'second backup retains previous installed EXE'
    Assert-True ([IO.File]::ReadAllText((Join-Path $firstBackup 'FreeNetHub.exe')).Equals($oldExeText)) 'first restore point preserved'
    $modified=@($preexisting | Where-Object {[IO.File]::ReadAllText((Join-Path $_ 'FreeNetHub.exe')) -cne $sentinel})
    Assert-True ($modified.Count -eq 0) 'all prior same-second backup paths unmodified'
    Assert-True ((Get-FileHash -LiteralPath (Join-Path $root 'FreeNetHub.exe') -Algorithm SHA256).Hash -eq $expected) 'second install same binary'

    if(@(Get-Process -Name FreeNetHub -ErrorAction SilentlyContinue).Count -ne 0){
        throw 'Refusing rollback while FreeNetHub process exists.'
    }
    Invoke-Isolated $rollback ('-Root "'+$root+'" -Backup "'+$firstBackup+'"')
    Assert-True ([IO.File]::ReadAllText((Join-Path $root 'FreeNetHub.exe')).Equals($oldExeText)) 'rollback returns initial executable'
    Assert-True ([IO.File]::ReadAllText((Join-Path $root 'FreeNetHub.ico')).Equals($oldIconText)) 'rollback returns initial icon'
    Assert-True ([IO.File]::ReadAllText((Join-Path $root 'SHELL_HOST_STATUS.json')).Equals($oldStatusText)) 'rollback returns initial status'
    Assert-True (-not (Test-Path -LiteralPath $shortcut)) 'rollback removes temporary shortcut that did not exist initially'
    Assert-True ((Get-FileHash -LiteralPath (Join-Path $secondBackup 'FreeNetHub.exe') -Algorithm SHA256).Hash -eq $expected) 'second backup remains available'
    # The original rollback killed *all* FreeNetHub-named processes. Check it
    # stops only the test installation's own executable, not another location.
    $csc=@(
        (Join-Path $env:WINDIR 'Microsoft.NET\Framework64/v4.0.30319/csc.exe'),
        (Join-Path $env:WINDIR 'Microsoft.NET/Framework/v4.0.30319/csc.exe')
    ) | Where-Object {Test-Path -LiteralPath $_} | Select-Object -First 1
    if(-not $csc){throw 'Expected Windows .NET Framework C# compiler.'}
    $dummySource=Join-Path $temp 'SleepingHost.cs'
    [IO.File]::WriteAllText($dummySource,'using System.Threading; class SleepHost { static void Main() { Thread.Sleep(30000); } }',[Text.Encoding]::UTF8)
    $ownedExe=Join-Path $root 'FreeNetHub.exe'
    $otherRoot=Join-Path $temp 'Unrelated App Install'
    New-Item -ItemType Directory -Path $otherRoot |Out-Null
    $otherExe=Join-Path $otherRoot 'FreeNetHub.exe'
    & $csc '/nologo' '/target:winexe' ('/out:'+$ownedExe) $dummySource
    if($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath $ownedExe)){throw 'Could not build benign sleeping host'}
    Copy-Item -LiteralPath $ownedExe -Destination $otherExe
    $ownedProcess=[Diagnostics.Process]::Start($ownedExe)
    $foreignProcess=[Diagnostics.Process]::Start($otherExe)
    Start-Sleep -Milliseconds 350
    $ownedProcess.Refresh();$foreignProcess.Refresh()
    Assert-True (-not $ownedProcess.HasExited) 'owned test process running'
    Assert-True (-not $foreignProcess.HasExited) 'unrelated test process running'
    $paths=@(Get-CimInstance -ClassName Win32_Process -Filter "Name='FreeNetHub.exe'" -ErrorAction Stop | Where-Object {$_.ProcessId -in @($ownedProcess.Id,$foreignProcess.Id)})
    Assert-True ($paths.Count -eq 2 -and @($paths|Where-Object {-not $_.ExecutablePath}).Count -eq 0) 'both test process executable paths discoverable'
    Invoke-Isolated $rollback ('-Root "'+$root+'" -Backup "'+$firstBackup+'"')
    $ownedProcess.Refresh();$foreignProcess.Refresh()
    Assert-True ($ownedProcess.HasExited) 'rollback stopped own EXE only'
    Assert-True (-not $foreignProcess.HasExited) 'unrelated EXE still running after rollback'
    Assert-True ([IO.File]::ReadAllText($ownedExe).Equals($oldExeText)) 'rollback restored own EXE with unrelated EXE running'
    Write-Output ('SHELL_BACKUP_LIFECYCLE_PASS '+$tests+' assertions; '+$preexisting.Count+' prior backups preserved; unrelated process unaffected')
} finally {
    foreach($process in @($ownedProcess,$foreignProcess)){
        if($null -ne $process){
            try {if(-not $process.HasExited){$process.Kill();[void]$process.WaitForExit(3000)}}catch{}
            try {$process.Dispose()}catch{}
        }
    }
    if(Test-Path -LiteralPath $temp){
        if(-not $temp.StartsWith([IO.Path]::GetTempPath(),[StringComparison]::OrdinalIgnoreCase)){
            throw 'Unsafe QA temporary cleanup boundary.'
        }
        Remove-Item -LiteralPath $temp -Recurse -Force
    }
}

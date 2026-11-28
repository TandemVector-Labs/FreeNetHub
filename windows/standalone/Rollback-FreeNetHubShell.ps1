[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$Root,[Parameter(Mandatory=$true)][string]$Backup)
$ErrorActionPreference='Stop'; Set-StrictMode -Version Latest
$Root=(Resolve-Path -LiteralPath $Root).Path; $Backup=(Resolve-Path -LiteralPath $Backup).Path
$exe=Join-Path $Root 'FreeNetHub.exe'; $lnk=Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\FreeNet Hub.lnk'
# Do not terminate another user's or another installation's FreeNetHub process.
# Fail closed on process-enumeration errors; only this exact executable may be stopped.
$expectedExe=[IO.Path]::GetFullPath($exe)
$processes=@(Get-CimInstance -ClassName Win32_Process -Filter "Name='FreeNetHub.exe'" -ErrorAction Stop)
foreach($candidate in $processes){
  if(-not $candidate.ExecutablePath){ continue }
  $candidatePath=[IO.Path]::GetFullPath([string]$candidate.ExecutablePath)
  if($candidatePath.Equals($expectedExe,[StringComparison]::OrdinalIgnoreCase)){
    $owned=Get-Process -Id ([int]$candidate.ProcessId) -ErrorAction SilentlyContinue
    if($null -ne $owned){
      try {
        # Recheck the live PID to avoid terminating a recycled unrelated process.
        $livePath=$owned.Path
        if(-not $livePath -or -not [IO.Path]::GetFullPath($livePath).Equals($expectedExe,[StringComparison]::OrdinalIgnoreCase)){
          throw 'Owned-process identity changed while preparing rollback.'
        }
        Stop-Process -InputObject $owned -Force -ErrorAction Stop
        if(-not $owned.WaitForExit(5000)){
          throw 'Owned FreeNetHub process did not exit before rollback copy.'
        }
      } finally { $owned.Dispose() }
    }
  }
}
foreach($name in @('FreeNetHub.exe','FreeNetHub.ico','SHELL_HOST_STATUS.json')){
  $src=Join-Path $Backup $name; $dst=Join-Path $Root $name
  if(Test-Path -LiteralPath $src){ Copy-Item -LiteralPath $src -Destination $dst -Force } elseif(Test-Path -LiteralPath $dst){ Remove-Item -LiteralPath $dst -Force }
}
$old=Join-Path $Backup 'FreeNet Hub.lnk'
if(Test-Path -LiteralPath $old){ Copy-Item -LiteralPath $old -Destination $lnk -Force } elseif(Test-Path -LiteralPath $lnk){ Remove-Item -LiteralPath $lnk -Force }
Write-Host 'Rollback complete.'

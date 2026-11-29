[CmdletBinding()]
param()
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$repoRoot=(Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
$source=Join-Path $repoRoot 'windows\standalone\FreeNetHubShell.cs'
$test=Join-Path $PSScriptRoot 'ShellLaunchContractTest.cs'
$csc=@("$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe","$env:WINDIR\Microsoft.NET\Framework\v4.0.30319\csc.exe") |
    Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if(-not $csc){ throw 'NET Framework C# compiler is required for this Windows-only test.' }
$work=Join-Path ([IO.Path]::GetTempPath()) ('fnh-shell-contract-test-'+[Guid]::NewGuid().ToString('N'))
New-Item -Path $work -ItemType Directory | Out-Null
try {
    $out=Join-Path $work 'ShellLaunchContractTest.exe'
    & $csc /nologo /optimize+ /platform:anycpu /target:exe /main:ShellLaunchContractTest /r:System.dll /r:System.Drawing.dll /r:System.Windows.Forms.dll ("/out:$out") $source $test
    if($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath $out)){throw 'Contract-test compilation failed.'}
    & $out
    if($LASTEXITCODE -ne 0){throw 'Shell launch-contract selftest failed.'}
    & $out --pinned-lease
    if($LASTEXITCODE -ne 0){throw 'Pinned file-share lifecycle selftest failed.'}
    # A same-volume NTFS hardlink is not a reparse point; reject a benign outside alias.
    $hardOutside=Join-Path $work 'benign-outside-source.ps1'
    Set-Content -LiteralPath $hardOutside -Value '# inert unexecuted hardlink fixture'
    $hardAlias=Join-Path $work 'app\FreeNetHub.ps1'
    Remove-Item -LiteralPath $hardAlias -Force
    New-Item -Path $hardAlias -ItemType HardLink -Target $hardOutside | Out-Null
    & $out --hardlink
    if($LASTEXITCODE -ne 0){throw 'Hardlink alias regression failed.'}
    # Adversarial native junction, contained entirely within disposable test root.
    # Only ResolveTrustedEntry is invoked; no PowerShell or GUI launched.
    $app=Join-Path $work 'app'
    $outside=Join-Path $work 'outside'
    New-Item -Path $outside -ItemType Directory | Out-Null
    Set-Content -LiteralPath (Join-Path $outside 'FreeNetHub.ps1') -Value '# outside test fixture only'
    Remove-Item -LiteralPath $app -Recurse -Force
    New-Item -Path $app -ItemType Junction -Target $outside | Out-Null
    if(-not (([IO.File]::GetAttributes($app) -band [IO.FileAttributes]::ReparsePoint) -ne 0)){throw 'Native junction fixture not created.'}
    & $out --reparse
    if($LASTEXITCODE -ne 0){throw 'Shell launch reparse-point rejection failed.'}
    Remove-Item -LiteralPath $app -Force
    Set-Content -LiteralPath (Join-Path $outside 'Uninstall-FreeNetHub.ps1') -Value '# only a non-executed fixture'
    New-Item -ItemType Junction -Path (Join-Path $work 'cleanup-link') -Target $outside | Out-Null
    & $out --cleanup-reparse
    if($LASTEXITCODE -ne 0){throw 'Cleanup reparse rejection failed.'}
    New-Item -ItemType Junction -Path (Join-Path $work 'jobs-link') -Target $outside | Out-Null
    & $out --jobs-reparse
    if($LASTEXITCODE -ne 0){throw 'Cleanup output reparse rejection failed.'}
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}

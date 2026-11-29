[CmdletBinding()]
param(
    [string]$Root,
    [switch]$SelfTest,
    [switch]$Enforce
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if (-not $IsWindows) { throw 'WINDOWS_ONLY_ACL_PREFLIGHT' }

# This tool is deliberately READ-ONLY for a real installation. It does not
# change security descriptors, start FreeNetHub or traverse user-data folders.
function ConvertTo-FnhSid([System.Security.Principal.IdentityReference]$Identity) {
    try { return $Identity.Translate([System.Security.Principal.SecurityIdentifier]).Value }
    catch [System.Security.Principal.IdentityNotMappedException] { return $Identity.Value }
}

function Test-FnhInstalledAcl([string]$InstallRoot) {
    $actual = [IO.Path]::GetFullPath($InstallRoot)
    $parent = [IO.Path]::GetDirectoryName($actual.TrimEnd('\'))
    $currentSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $trusted = @($currentSid, 'S-1-5-18', 'S-1-5-32-544')
    $writeMask = [int64](
        [System.Security.AccessControl.FileSystemRights]::Write -bor
        [System.Security.AccessControl.FileSystemRights]::Delete -bor
        [System.Security.AccessControl.FileSystemRights]::DeleteSubdirectoriesAndFiles -bor
        [System.Security.AccessControl.FileSystemRights]::ChangePermissions -bor
        [System.Security.AccessControl.FileSystemRights]::TakeOwnership
    )
    $items = [ordered]@{
        'parent' = $parent
        'installation' = $actual
        'app-directory' = (Join-Path $actual 'app')
        'shell' = (Join-Path $actual 'FreeNetHub.exe')
        'script' = (Join-Path $actual 'app\FreeNetHub.ps1')
        'cleanup' = (Join-Path $actual 'Uninstall-FreeNetHub.ps1')
    }
    # Inspect the complete user-profile ancestor chain. A writable grandparent
    # can authorize a rename even when the app and its immediate parent look safe.
    $profile = [IO.Path]::GetFullPath([Environment]::GetFolderPath('UserProfile')).TrimEnd('\')
    if (-not $actual.StartsWith($profile+'\',[StringComparison]::OrdinalIgnoreCase)) {
        throw 'USER_PROFILE_SCOPED_READ_ONLY_AUDIT_ONLY'
    }
    $above = [IO.Path]::GetDirectoryName($parent)
    $index = 0
    while ($above -and $above.StartsWith($profile,[StringComparison]::OrdinalIgnoreCase)) {
        $items[('ancestor_'+$index)] = $above
        if ($above.Equals($profile,[StringComparison]::OrdinalIgnoreCase)) { break }
        $above = [IO.Path]::GetDirectoryName($above)
        $index++
        if ($index -gt 30) { throw 'UNEXPECTED_ANCESTOR_DEPTH' }
    }
    $risks = [Collections.Generic.List[object]]::new()
    $inspected = [Collections.Generic.List[string]]::new()
    foreach ($entry in $items.GetEnumerator()) {
        $name = [string]$entry.Key
        $path = [string]$entry.Value
        $item = Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
        if ($null -eq $item) {
            $risks.Add([pscustomobject]@{ scope=$name; issue='MISSING_REQUIRED_PATH'; sid='' })
            continue
        }
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            $risks.Add([pscustomobject]@{ scope=$name; issue='REPARSE_COMPONENT'; sid='' })
            continue
        }
        $acl = Get-Acl -LiteralPath $path -ErrorAction Stop
        $ownerSid = ConvertTo-FnhSid $acl.GetOwner([System.Security.Principal.SecurityIdentifier])
        if ($ownerSid -notin $trusted) {
            $risks.Add([pscustomobject]@{ scope=$name; issue='UNEXPECTED_OWNER'; sid=$ownerSid })
        }
        foreach ($rule in $acl.Access) {
            if ($rule.AccessControlType -ne [Security.AccessControl.AccessControlType]::Allow) { continue }
            if (([int64]$rule.FileSystemRights -band $writeMask) -eq 0) { continue }
            $sid = ConvertTo-FnhSid $rule.IdentityReference
            if ($sid -notin $trusted) {
                $risks.Add([pscustomobject]@{
                    scope=$name; issue='UNTRUSTED_WRITABLE_ACE'; sid=$sid
                })
            }
        }
        $inspected.Add($name)
    }
    [pscustomobject]@{
        schema = 1
        root = $actual
        accepted = ($risks.Count -eq 0)
        auditedScopes = @($inspected)
        risks = @($risks)
        note = 'DACL/ownership preflight through user-profile ancestors only; not an effective-token, signature or atomic process-custody proof.'
    }
}

function Assert-Fnh([bool]$Condition, [string]$Label) {
    if (-not $Condition) { throw ('ACL_PREFLIGHT_FIXTURE_FAIL: ' + $Label) }
    $script:passed++
}

if ($SelfTest) {
    $passed=0
    $testBase=Join-Path $env:LOCALAPPDATA ('fnh-acl-preflight-'+[Guid]::NewGuid().ToString('N'))
    $fixtureParent=Join-Path $testBase 'test-parent'
    $fixture=Join-Path $fixtureParent 'FreeNetHub'
    $guardFile=Join-Path $fixture 'app\FreeNetHub.ps1'
    $placeholder=Join-Path $fixtureParent 'unrelated-sibling.txt'
    $syntheticSid=[Security.Principal.SecurityIdentifier]::new('S-1-5-21-2147483000-2147483001-2147483002-9999')
    $section=[Security.AccessControl.AccessControlSections]::Access
    try {
        New-Item -ItemType Directory -Force -Path (Join-Path $fixture 'app') | Out-Null
        [IO.File]::WriteAllText((Join-Path $fixture 'FreeNetHub.exe'), 'harmless unsigned fixture')
        [IO.File]::WriteAllText($guardFile, '# benign never executed')
        [IO.File]::WriteAllText((Join-Path $fixture 'Uninstall-FreeNetHub.ps1'), '# benign never executed')
        [IO.File]::WriteAllText($placeholder,'unrelated neighbor must not change')
        $fileHash = (Get-FileHash -LiteralPath $guardFile -Algorithm SHA256).Hash
        $neighborHash=(Get-FileHash -LiteralPath $placeholder -Algorithm SHA256).Hash
        $clean=Test-FnhInstalledAcl $fixture
        Assert-Fnh $clean.accepted 'ordinary owner/SYSTEM/Admins fixture passes'

        # Poison ONLY the disposable parent with a synthetic, unresolvable SID.
        $directory=[IO.DirectoryInfo]::new($fixtureParent)
        $parentAcl=[IO.FileSystemAclExtensions]::GetAccessControl($directory,$section)
        $oldDacl=$parentAcl.GetSecurityDescriptorSddlForm($section)
        $poison=[Security.AccessControl.FileSystemAccessRule]::new(
            $syntheticSid, [Security.AccessControl.FileSystemRights]::FullControl,
            ([Security.AccessControl.InheritanceFlags]::ContainerInherit -bor
             [Security.AccessControl.InheritanceFlags]::ObjectInherit),
            [Security.AccessControl.PropagationFlags]::None,
            [Security.AccessControl.AccessControlType]::Allow
        )
        $parentAcl.AddAccessRule($poison)
        [IO.FileSystemAclExtensions]::SetAccessControl($directory,$parentAcl)
        $unsafe=Test-FnhInstalledAcl $fixture
        Assert-Fnh (-not $unsafe.accepted -and
            @($unsafe.risks | Where-Object { $_.scope -eq 'parent' -and
                $_.issue -eq 'UNTRUSTED_WRITABLE_ACE' }).Count -ge 1) 'untrusted writable parent is rejected'

        # Child-only permissions cannot make an unsafe parent acceptable.
        $child=[IO.DirectoryInfo]::new($fixture)
        $childAcl=[IO.FileSystemAclExtensions]::GetAccessControl($child,$section)
        $childAcl.SetAccessRuleProtection($true,$true)
        [IO.FileSystemAclExtensions]::SetAccessControl($child,$childAcl)
        $stillUnsafe=Test-FnhInstalledAcl $fixture
        Assert-Fnh (-not $stillUnsafe.accepted -and
            @($stillUnsafe.risks | Where-Object scope -eq 'parent').Count -gt 0) 'child-only ACL protection cannot bypass parent risk'

        # Exact DACL restoration on the disposable parent, then verify data.
        $restore=[IO.FileSystemAclExtensions]::GetAccessControl($directory,$section)
        $restore.SetSecurityDescriptorSddlForm($oldDacl,$section)
        [IO.FileSystemAclExtensions]::SetAccessControl($directory,$restore)
        $restored=[IO.FileSystemAclExtensions]::GetAccessControl($directory,$section).GetSecurityDescriptorSddlForm($section)
        # Windows may add its auto-inherited (AI) metadata flag after ACL writes.
        # Never claim byte-identical SDDL restore: require the same effective ACE
        # list and the exact original file bytes instead.
        $same=($restored.Replace('D:AI','D:') -ceq $oldDacl.Replace('D:AI','D:'))
        $guardSame=((Get-FileHash -LiteralPath $guardFile -Algorithm SHA256).Hash -eq $fileHash)
        $neighborSame=((Get-FileHash -LiteralPath $placeholder -Algorithm SHA256).Hash -eq $neighborHash)
        Assert-Fnh ($same -and $guardSame -and $neighborSame) 'effective parent DACL restored and fixture/sibling bytes intact'
        Write-Output ('INSTALL_ACL_PREFLIGHT_FIXTURE_PASS '+$passed+'/4')
    } finally {
        if (Test-Path -LiteralPath $testBase) {
            $links=@(Get-ChildItem -LiteralPath $testBase -Force -Recurse -Attributes ReparsePoint -ErrorAction SilentlyContinue)
            if ($links.Count -gt 0) { throw 'ACL_TEST_FIXTURE_LINK_FOUND_CLEANUP_REFUSED' }
            Remove-Item -LiteralPath $testBase -Recurse -Force -ErrorAction Stop
        }
    }
    exit 0
}
if (-not $Root) { throw 'ROOT_REQUIRED_FOR_READ_ONLY_ACL_PREFLIGHT' }
$result=Test-FnhInstalledAcl $Root
$result | ConvertTo-Json -Depth 6
if ($Enforce -and -not $result.accepted) { exit 42 }

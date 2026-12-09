<#
.SYNOPSIS
    Adds a routable UPN suffix to the forest and moves users from an old suffix to it.

.DESCRIPTION
    Only users whose UPN ends with -OldSuffix under -SearchBase are changed. The prefix (before @)
    is kept. Writes a CSV with old and new UPNs for rollback. Supports -WhatIf.

.EXAMPLE
    .\Set-UpnSuffix.ps1 -NewSuffix example.com -OldSuffix corp.local -SearchBase 'OU=Users,OU=Company,DC=corp,DC=local' -WhatIf
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)] [string] $NewSuffix,
    [Parameter(Mandatory)] [string] $OldSuffix,
    [Parameter(Mandatory)] [string] $SearchBase,
    [string] $ReportPath = ".\upn-changes-$(Get-Date -Format yyyyMMdd-HHmm).csv"
)
Import-Module ActiveDirectory

$forest = Get-ADForest
if ($forest.UPNSuffixes -notcontains $NewSuffix -and $forest.RootDomain -ne $NewSuffix) {
    if ($PSCmdlet.ShouldProcess($forest.Name, "Add UPN suffix $NewSuffix")) {
        Set-ADForest -Identity $forest -UPNSuffixes @{ Add = $NewSuffix }
        "Added UPN suffix $NewSuffix"
    }
}

$users = Get-ADUser -SearchBase $SearchBase -Filter "UserPrincipalName -like '*@$OldSuffix'" -Properties UserPrincipalName, mail
$report = foreach ($u in $users) {
    $newUpn = ($u.UserPrincipalName -split '@')[0] + '@' + $NewSuffix
    $clash = Get-ADUser -Filter "UserPrincipalName -eq '$newUpn'" -ErrorAction SilentlyContinue
    $status = if ($clash) { 'SKIPPED: UPN already used' }
              elseif ($PSCmdlet.ShouldProcess($u.SamAccountName, "UPN $($u.UserPrincipalName) -> $newUpn")) {
                  Set-ADUser -Identity $u -UserPrincipalName $newUpn; 'CHANGED' }
              else { 'WHATIF' }
    [pscustomobject]@{ SamAccountName = $u.SamAccountName; OldUpn = $u.UserPrincipalName; NewUpn = $newUpn; Mail = $u.mail; Status = $status }
}
$report | Export-Csv $ReportPath -NoTypeInformation
$report | Group-Object Status | Select-Object Name, Count | Format-Table -AutoSize
"Report: $ReportPath"
'Check that NewUpn matches each user''s email/cloud sign-in name; mismatches need individual fixes.'

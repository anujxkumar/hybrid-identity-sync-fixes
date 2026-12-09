<#
.SYNOPSIS
    Hard matches an existing cloud-only user to an AD user by setting onPremisesImmutableId.

.DESCRIPTION
    Reads the AD user's source anchor (mS-DS-ConsistencyGuid if set, otherwise objectGUID),
    converts it to Base64 and writes it to the cloud user's onPremisesImmutableId with
    Microsoft Graph. The cloud user must not already be synced. Run a delta sync afterwards.
    Supports -WhatIf.

.EXAMPLE
    Connect-MgGraph -Scopes 'User.ReadWrite.All'
    .\Set-HardMatch.ps1 -SamAccountName jdoe -CloudUpn jdoe@example.com -WhatIf
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)] [string] $SamAccountName,
    [Parameter(Mandatory)] [string] $CloudUpn
)
Import-Module ActiveDirectory

$ad = Get-ADUser -Identity $SamAccountName -Properties 'mS-DS-ConsistencyGuid', objectGUID, UserPrincipalName
$anchorBytes = if ($ad.'mS-DS-ConsistencyGuid') { [byte[]]$ad.'mS-DS-ConsistencyGuid' } else { $ad.objectGUID.ToByteArray() }
$immutableId = [Convert]::ToBase64String($anchorBytes)
$anchorSource = if ($ad.'mS-DS-ConsistencyGuid') { 'mS-DS-ConsistencyGuid' } else { 'objectGUID' }

$cloud = Get-MgUser -UserId $CloudUpn -Property Id, UserPrincipalName, OnPremisesSyncEnabled, OnPremisesImmutableId
if ($cloud.OnPremisesSyncEnabled) { throw "$CloudUpn is already synced from AD; it can't be hard matched to another object." }

[pscustomobject]@{
    AdUser            = $ad.SamAccountName
    AdUpn             = $ad.UserPrincipalName
    AnchorFrom        = $anchorSource
    ImmutableIdToSet  = $immutableId
    CloudUser         = $cloud.UserPrincipalName
    CurrentImmutableId = $cloud.OnPremisesImmutableId
} | Format-List

if ($PSCmdlet.ShouldProcess($CloudUpn, "Set onPremisesImmutableId = $immutableId")) {
    Update-MgUser -UserId $cloud.Id -OnPremisesImmutableId $immutableId
    'Done. Run Start-ADSyncSyncCycle -PolicyType Delta on the Entra Connect server.'
}
if ($ad.UserPrincipalName -ne $CloudUpn) {
    Write-Warning "AD UPN ($($ad.UserPrincipalName)) differs from the cloud UPN. After sync the cloud UPN will follow AD; change the AD UPN first if that is not intended."
}

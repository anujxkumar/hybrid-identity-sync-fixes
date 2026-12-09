<#
.SYNOPSIS
    Finds every object that holds an address, to resolve Entra Connect AttributeValueMustBeUnique errors.

.DESCRIPTION
    Searches the whole forest (Global Catalog) for users, contacts, groups and other objects whose
    proxyAddresses, mail, userPrincipalName or msExchArchiveAddress match the address, plus deleted
    objects in each domain. With -IncludeCloud, also lists Entra ID users with that address
    (requires Connect-MgGraph -Scopes User.Read.All first).

.EXAMPLE
    .\Find-AddressConflict.ps1 -Address user@example.com -IncludeCloud
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Address,
    [switch] $IncludeCloud
)
Import-Module ActiveDirectory

$gc = (Get-ADDomainController -Discover -Service GlobalCatalog).HostName[0] + ':3268'
$ldap = "(|(proxyAddresses=smtp:$Address)(proxyAddresses=sip:$Address)(mail=$Address)(userPrincipalName=$Address))"

Write-Host "== Live objects (forest GC $gc)" -ForegroundColor Cyan
Get-ADObject -Server $gc -LDAPFilter $ldap -Properties objectClass, mail, userPrincipalName, proxyAddresses, objectGUID |
    Select-Object Name, ObjectClass, DistinguishedName, mail, userPrincipalName, objectGUID,
        @{n='MatchingProxy'; e={ ($_.proxyAddresses | Where-Object { $_ -match [regex]::Escape($Address) }) -join '; ' }} |
    Format-List

Write-Host '== Deleted objects (each domain)' -ForegroundColor Cyan
foreach ($d in (Get-ADForest).Domains) {
    try {
        Get-ADObject -Server $d -LDAPFilter $ldap -IncludeDeletedObjects -Properties isDeleted, lastKnownParent, mail |
            Where-Object isDeleted |
            Select-Object Name, ObjectClass, @{n='Domain';e={$d}}, lastKnownParent, mail | Format-List
    } catch { "  $d : $($_.Exception.Message)" }
}

if ($IncludeCloud) {
    Write-Host '== Entra ID users' -ForegroundColor Cyan
    $f = "mail eq '$Address' or userPrincipalName eq '$Address' or proxyAddresses/any(p:p eq 'SMTP:$Address') or proxyAddresses/any(p:p eq 'smtp:$Address')"
    Get-MgUser -Filter $f -ConsistencyLevel eventual -CountVariable n `
        -Property Id, DisplayName, UserPrincipalName, Mail, OnPremisesSyncEnabled, OnPremisesImmutableId |
        Select-Object DisplayName, UserPrincipalName, Mail, OnPremisesSyncEnabled, OnPremisesImmutableId, Id | Format-List
}

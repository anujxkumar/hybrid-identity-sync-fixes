<#
.SYNOPSIS
    AD replication summary and a list of DC objects that no longer answer (metadata clean-up candidates).

.DESCRIPTION
    Read-only. Runs repadmin /replsummary, lists every NTDS Settings object in the
    configuration partition with its server, and tests whether each server still answers on
    LDAP (389) and RPC (135). Servers that don't answer are candidates for metadata clean-up
    ONLY if they have really been decommissioned.

.EXAMPLE
    .\Get-ReplicationHealth.ps1
#>
[CmdletBinding()]
param()
Import-Module ActiveDirectory

Write-Host '== repadmin /replsummary' -ForegroundColor Cyan
repadmin /replsummary

Write-Host '== DC objects in the configuration partition' -ForegroundColor Cyan
$config = (Get-ADRootDSE).configurationNamingContext
$ntds = Get-ADObject -SearchBase "CN=Sites,$config" -LDAPFilter '(objectClass=nTDSDSA)' -Properties options, whenCreated
$rows = foreach ($n in $ntds) {
    $serverDn = ($n.DistinguishedName -split ',', 2)[1]
    $server = Get-ADObject -Identity $serverDn -Properties dNSHostName
    $site = ($serverDn -split ',')[2] -replace '^CN='
    $host_ = $server.dNSHostName
    $ldap = if ($host_) { (Test-NetConnection $host_ -Port 389 -WarningAction SilentlyContinue).TcpTestSucceeded } else { $false }
    $rpc  = if ($host_) { (Test-NetConnection $host_ -Port 135 -WarningAction SilentlyContinue).TcpTestSucceeded } else { $false }
    [pscustomobject]@{
        Server = $server.Name; Site = $site; DnsHostName = $host_
        IsGC = [bool]($n.options -band 1); LDAP389 = $ldap; RPC135 = $rpc
        Status = if ($ldap -and $rpc) { 'OK' } else { 'NOT ANSWERING' }
    }
}
$rows | Sort-Object Status, Site, Server | Format-Table -AutoSize

$dead = $rows | Where-Object Status -ne 'OK'
if ($dead) {
    Write-Warning ('Not answering: ' + ($dead.Server -join ', '))
    'If these DCs are permanently decommissioned: Sites and Services -> delete their NTDS Settings and server objects (metadata clean-up), remove their DNS records, then repadmin /kcc and repadmin /syncall /AdeP.'
    'If they are only offline, fix them instead. Never clean up a DC that may come back.'
}

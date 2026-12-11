# Hybrid identity fixes: Entra Connect matching, UPN suffixes, sync conflicts, AD replication clean-up

> **Use this when:** turning on (or rebuilding) Microsoft Entra Connect Sync in a tenant that already has cloud users, and users suddenly sign in as `@tenant.onmicrosoft.com`, objects fail with **AttributeValueMustBeUnique**, a synced user was deleted and restored as cloud-only, or domain controllers still list decommissioned partners.
> **Platforms:** Active Directory (Windows Server 2016+), Microsoft Entra Connect Sync, Microsoft Entra ID / Microsoft 365, Microsoft Graph PowerShell · **Effort:** hours to 2 days · **Risk:** Medium (identity changes affect sign-in and mailboxes)

> [!NOTE]
> **In plain words:** Entra Connect copies user accounts from the office directory to Microsoft 365. If people already have cloud accounts, it has to match each office account to the right cloud account. When the matching goes wrong, people suddenly sign in with odd addresses, or accounts fail with "value must be unique". This guide explains how the matching works and how to fix each error.
>
> **Who it helps:** Admins switching on or rebuilding directory sync.  
> **What you end up with:** One correctly linked account per person, with sync running clean.  
> **Real-world size:** A few hours to 2 days.

**At a glance**

```mermaid
flowchart LR
  AD["On-prem AD"] --> EC["Entra Connect Sync"]
  EC --> T["Entra ID tenant<br/>with cloud users"]
  EC -.-> M{"Match?"}
  M -- "soft match<br/>UPN or SMTP" --> OK["Merged account"]
  M -- "conflict" --> FIX["Hard match<br/>set ImmutableId"]
  FIX --> OK
```

## Contents
- [Repository contents](#repository-contents)
- [1. Overview & scope](#1-overview--scope)
- [2. Review / discovery](#2-review--discovery)
- [3. Planning](#3-planning)
- [4. Deployment / configuration](#4-deployment--configuration)
- [5. Validation & testing](#5-validation--testing)
- [6. Rollback](#6-rollback)
- [7. Findings & exceptions](#7-findings--exceptions)
- [8. Lessons learned](#8-lessons-learned)
- [9. Close-out](#9-close-out)
- [References](#references)

## Repository contents
| Path | What it is | Used in |
|---|---|---|
| [`scripts/Set-UpnSuffix.ps1`](scripts/Set-UpnSuffix.ps1) | Adds a routable UPN suffix to the forest and changes users' UPNs in an OU from the old suffix (e.g. `.local`), with `-WhatIf` and a CSV report | [Fix A](#fix-a--users-became-tenantonmicrosoftcom-after-sync) |
| [`scripts/Find-AddressConflict.ps1`](scripts/Find-AddressConflict.ps1) | Finds every AD object (users, contacts, groups, deleted objects) and cloud user holding a given address in `proxyAddresses`, `mail` or UPN | [Fix B](#fix-b--attributevaluemustbeunique) |
| [`scripts/Set-HardMatch.ps1`](scripts/Set-HardMatch.ps1) | Computes the ImmutableId from the AD user's source anchor and writes it to the cloud user with Graph (`-WhatIf` supported) | [Fix B](#fix-b--attributevaluemustbeunique), [Fix C](#fix-c--synced-user-deleted-and-restored-as-cloud-only) |
| [`scripts/Get-ReplicationHealth.ps1`](scripts/Get-ReplicationHealth.ps1) | `repadmin` summary plus NTDS Settings / server objects that point to DCs that no longer answer | [Fix D](#fix-d--dcs-still-replicate-with-removed-domain-controllers) |
| [`docs/adfs-single-server-new-forest.md`](docs/adfs-single-server-new-forest.md) | Notes for a single AD FS server in a new Azure-hosted forest whose federation name differs from the AD domain | Related build |
| [`docs/sharepoint-directory-photos.md`](docs/sharepoint-directory-photos.md) | Case note: user photos stopped showing in a classic SharePoint people directory | Related troubleshooting |

---

## 1. Overview & scope
How Entra Connect links an AD user to an existing cloud user:
| Match | How | When it's used |
|---|---|---|
| **Hard match** | Cloud user's `onPremisesImmutableId` = Base64 of the AD source anchor (`mS-DS-ConsistencyGuid` / `objectGUID`) | Always tried first |
| **Soft match** | Primary SMTP address (from `proxyAddresses`), then UPN | When no hard match exists and the cloud user isn't already linked |

If neither matches, sync **creates a new cloud user**. If its UPN suffix isn't a verified domain, the new user gets `@<tenant>.onmicrosoft.com`. If its addresses collide with an existing object, it fails with **AttributeValueMustBeUnique**.

---

## 2. Review / discovery
| Check | How |
|---|---|
| Verified domains in the tenant | Microsoft 365 admin center → Settings → Domains |
| UPN suffixes in AD and what users actually use | `Get-ADForest \| Select UPNSuffixes`; `Get-ADUser -Filter * \| Group-Object { $_.UserPrincipalName.Split('@')[1] }` |
| Entra Connect sync errors | Synchronization Service Manager → Connectors → Export errors; Entra admin center → Entra Connect → Connect Health / sync errors |
| Which OUs are in scope | Entra Connect wizard → Domain and OU filtering |
| Source anchor in use | Entra Connect wizard → View configuration (`mS-DS-ConsistencyGuid` on current installs) |
| AD replication | `.\scripts\Get-ReplicationHealth.ps1` |

---

## 3. Planning
| Decision | Recommendation |
|---|---|
| UPN | AD UPN = the user's email / sign-in name, using a verified routable suffix. Don't sync `.local` UPNs |
| Existing cloud users | Prepare soft match (primary SMTP in `proxyAddresses`) **before** the first sync; use hard match for exceptions |
| First sync | Staging mode on, review the pending exports, then turn staging off |
| OU scope | Start with a pilot OU |
| Tools | Microsoft Graph PowerShell (MSOnline/AzureAD modules are retired) |

---

## 4. Deployment / configuration

### Fix A — Users became `@tenant.onmicrosoft.com` after sync
Cause: AD UPNs used a non-routable suffix (`user@corp.local`) or a suffix that isn't verified in the tenant, and soft match didn't link them to the existing cloud users.
1. Verify the real domain (e.g. `example.com`) in Microsoft 365.
2. Add it as a UPN suffix and move users to it (test with `-WhatIf` first):
   ```powershell
   .\scripts\Set-UpnSuffix.ps1 -NewSuffix example.com -OldSuffix corp.local -SearchBase 'OU=Users,OU=Company,DC=corp,DC=local' -WhatIf
   .\scripts\Set-UpnSuffix.ps1 -NewSuffix example.com -OldSuffix corp.local -SearchBase 'OU=Users,OU=Company,DC=corp,DC=local' -ReportPath .\upn-changes.csv
   ```
3. Make sure each user's primary SMTP in `proxyAddresses` matches their cloud mailbox (`SMTP:user@example.com`).
4. Delta sync: `Start-ADSyncSyncCycle -PolicyType Delta`.
5. If a duplicate `onmicrosoft` user was already created, delete that duplicate (not the original mailbox user), purge it from deleted users, then hard match the original (Fix B step 3).

### Fix B — AttributeValueMustBeUnique
Cause: another object already holds the address (a second AD object, a contact, a group, a deleted object, or the existing cloud user that didn't match).
1. Find every holder of the address:
   ```powershell
   .\scripts\Find-AddressConflict.ps1 -Address user@example.com -IncludeCloud
   ```
2. Remove the duplicate address from the wrong AD object (or delete the stale object).
3. If the remaining conflict is the intended cloud user, hard match it:
   ```powershell
   Connect-MgGraph -Scopes 'User.ReadWrite.All'
   .\scripts\Set-HardMatch.ps1 -SamAccountName jdoe -CloudUpn jdoe@example.com -WhatIf
   .\scripts\Set-HardMatch.ps1 -SamAccountName jdoe -CloudUpn jdoe@example.com
   ```
4. Delta sync and confirm the error clears.

### Fix C — Synced user deleted and restored as cloud-only
Moving a user out of the synced OUs deletes them in Entra ID; restoring from deleted users brings them back as a **cloud-only** user. Moving the AD user back into scope then collides with that cloud user.
1. Keep the restored cloud user (it holds the mailbox and licences).
2. Hard match it to the AD user with `Set-HardMatch.ps1`, then move the AD user back into the synced OU and run a delta sync.

### Fix D — DCs still replicate with removed domain controllers
Symptoms: a new PDC doesn't show the RODC as a partner; `repadmin /syncall` errors such as *8452 naming context is being removed* or *1722 RPC server unavailable* for DCs that no longer exist.
```powershell
.\scripts\Get-ReplicationHealth.ps1
```
1. For each DC listed as *not answering* that has really been decommissioned: Active Directory Sites and Services → site → Servers → that server → delete **NTDS Settings**, then delete the server object (this runs metadata clean-up). Or `ntdsutil` → `metadata cleanup`.
2. Remove leftover DNS records (`_msdcs` SRV/CNAME, A records) and the computer object in *Domain Controllers*.
3. On the RODC and the writable DCs: `repadmin /kcc`, then `repadmin /syncall /AdeP`.
4. Confirm with `repadmin /replsummary` and `repadmin /showrepl <rodc>`.

---

## 5. Validation & testing
| Test | Expected |
|---|---|
| Entra admin center → user | *On-premises sync enabled: Yes*, UPN `@example.com`, one object per person |
| User signs in to Microsoft 365 | Same mailbox and OneDrive as before |
| Synchronization Service Manager | No export errors |
| `repadmin /replsummary` | 0 failures; no removed DCs listed |

---

## 6. Rollback
- UPN changes: the report CSV from `Set-UpnSuffix.ps1` holds the old UPNs; revert with `Set-ADUser -UserPrincipalName`.
- Hard match: clear the cloud user's `onPremisesImmutableId` only while the user is cloud-only (before sync links it).
- Metadata clean-up is not reversible; only remove DCs that are permanently gone.

---

## 7. Findings & exceptions
| # | Finding | Action |
|---|---|---|
| F1 | After installing the latest Entra Connect, users showed `@tenant.onmicrosoft.com` while their email stayed on the real domain | AD UPNs were on the internal `.local` suffix; added the routable suffix, changed UPNs, synced |
| F2 | Two users stayed in AttributeValueMustBeUnique from the first sync | Searched every object holding the address (including contacts and deleted objects), fixed the duplicate, hard matched the cloud user |
| F3 | One user's on-prem UPN (`first@`) differed from the cloud UPN (`flast@`) | Changed the on-prem UPN to the cloud value, then hard matched |
| F4 | `Connect-MsolService` failed with *HTTP request was forbidden with client authentication scheme 'Negotiate'* | MSOnline is retired; used Microsoft Graph PowerShell (`Update-MgUser -OnPremisesImmutableId`) |
| F5 | Moving a user to a non-synced OU deleted the cloud account; after restore and moving back, sync conflicted | Hard matched the restored cloud user before moving the AD user back |
| F6 | New PDC didn't list the RODC as a replication partner; errors referenced decommissioned DCs | Cleaned metadata for the removed DCs, rebuilt connections with KCC |

---

## 8. Lessons learned
1. Fix UPN suffixes and `proxyAddresses` **before** the first sync, not after.
2. Use staging mode for the first sync into a tenant that already has users.
3. Keep a hard-match script ready; it resolves most edge cases without touching mailboxes.
4. Decommissioned DCs must be cleaned out of AD, not just switched off.

## 9. Close-out
- [ ] UPN change report saved
- [ ] Sync errors at zero; Connect Health alerts routed to the support mailbox
- [ ] Entra Connect notification email updated (Entra admin center → Entra Connect)
- [ ] Replication summary clean and saved

## Symptoms and error messages this guide helps with

If you searched for one of these, you're in the right place:

- **Entra Connect sync error `AttributeValueMustBeUnique`**: Duplicate proxyAddresses or UPN between objects.
- **Entra Connect `InvalidSoftMatch`**: An existing cloud object matches but can't be soft-matched.
- **Duplicate proxy address prevents user sync to Microsoft 365**: Finding and fixing the conflicting object.
- **How to hard match an on-prem user to an existing cloud user**: ImmutableId / sourceAnchor steps.

## References
**Microsoft Learn**
- [Entra Connect: existing tenant, hard and soft match](https://learn.microsoft.com/entra/identity/hybrid/connect/how-to-connect-install-existing-tenant)
- [Duplicate attribute resiliency](https://learn.microsoft.com/entra/identity/hybrid/connect/how-to-connect-syncservice-duplicate-attribute-resiliency)
- [Prepare a non-routable domain for directory synchronization](https://learn.microsoft.com/microsoft-365/enterprise/prepare-a-non-routable-domain-for-directory-synchronization)
- [Entra Connect Sync: staging server](https://learn.microsoft.com/entra/identity/hybrid/connect/how-to-connect-sync-staging-server) · [Filtering by OU](https://learn.microsoft.com/entra/identity/hybrid/connect/how-to-connect-sync-configure-filtering)
- [Update-MgUser](https://learn.microsoft.com/powershell/module/microsoft.graph.users/update-mguser)
- [Clean up AD DS server metadata](https://learn.microsoft.com/windows-server/identity/ad-ds/deploy/ad-ds-metadata-cleanup)
- [Diagnose AD replication failures](https://learn.microsoft.com/troubleshoot/windows-server/active-directory/diagnose-replication-failures) · [Replication error 8452](https://learn.microsoft.com/troubleshoot/windows-server/active-directory/replication-error-8452)

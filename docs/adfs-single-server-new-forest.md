# Single AD FS server in a new forest (federation name ≠ AD domain)

Scenario: a partner application needs SAML/WS-Fed sign-in from a small set of users. A new forest (`corp.local`) is built on an Azure VM, AD FS is installed on the same server, and the federation service name is a public DNS name such as `sts.partner-example.com`. No Web Application Proxy (WAP); the VM sits behind a firewall NVA.

## Key points
- The **federation service name** doesn't have to match the AD domain. It must match the certificate subject/SAN and resolve to the AD FS endpoint for users and the relying party.
- **Certificate:** public CA certificate for `sts.partner-example.com` (plus `certauth.sts.partner-example.com` if certificate auth is used), private key exportable, installed in *Local Computer\Personal*.
- **DNS:** internal A record for the federation name → AD FS server IP (split-brain); public A record → the firewall's public IP if users or the partner sign in from the internet.
- **Without WAP:** publishing AD FS directly through a firewall NAT works technically but exposes the AD FS server (and AD on the same box) to the internet. Microsoft's design uses WAP in a perimeter network; if WAP is ruled out, restrict the NAT to the partner's source IPs and keep extranet lockout on.
- **Service account:** use a gMSA (`Add-KdsRootKey` first in a new forest; wait for replication or use the lab-only `-EffectiveTime` shortcut).

## Build order
1. Promote the DC (`corp.local`), DNS, time source.
2. Import the certificate.
3. `Install-WindowsFeature ADFS-Federation -IncludeManagementTools`
4. ```powershell
   Install-AdfsFarm -CertificateThumbprint <thumbprint> -FederationServiceName sts.partner-example.com `
       -FederationServiceDisplayName 'Partner Sign-in' -GroupServiceAccountIdentifier 'CORP\gmsa-adfs$'
   ```
5. Test `https://sts.partner-example.com/adfs/ls/idpinitiatedsignon.aspx` (enable it temporarily with `Set-AdfsProperties -EnableIdPInitiatedSignonPage $true`).
6. Add the relying party trust from the partner's metadata; configure claim rules they require.
7. Firewall: NAT TCP 443 only, from the partner/user ranges agreed.

## References
- [AD FS deployment guide](https://learn.microsoft.com/windows-server/identity/ad-fs/deployment/windows-server-2012-r2-ad-fs-deployment-guide)
- [AD FS requirements (certificates, network)](https://learn.microsoft.com/windows-server/identity/ad-fs/overview/ad-fs-requirements)
- [Best practices for securing AD FS and WAP](https://learn.microsoft.com/windows-server/identity/ad-fs/deployment/best-practices-securing-ad-fs)

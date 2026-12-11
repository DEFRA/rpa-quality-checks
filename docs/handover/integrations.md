# Integrations and dependencies

Every external system or service the application touches, what was checked here, and what Atos needs to test in a
downstream environment. Configuration details are in the [README](../../README.md) and the
[infrastructure guide](../../infra/README.md).

| Dependency | Direction and protocol | Configured by | Checked here | For Atos to test |
|---|---|---|---|---|
| Microsoft Entra ID (staff sign-in) | Outbound, HTTPS. OpenID Connect authorization-code flow with secure cookies | `AzureAd:Instance`, `AzureAd:TenantId`, `AzureAd:ClientId`, `AzureAd:ClientSecret`, `AzureAd:CallbackPath`; `Identity:AuditNameClaimType`; the seven `Authorization:*Role` values | Missing configuration stops start-up. With a placeholder tenant the OpenID configuration could not be read, so sign-in was not exercised | Sign-in with a real registration and redirect URI. Each of the seven app roles reaches only its pages (permission matrix in the README). The staff-number claim is present. The app registration is created by `infra/entra` |
| Azure SQL: quality database | Read/write, SQL over TLS, SQL authentication | `ConnectionStrings:QualityContext` (secret, from Key Vault as `ConnectionStrings--QualityContext`) | Migration applied to a real SQL Server; readiness check passed against it | Azure SQL with the real credentials, `Database/002_EfCoreBaseline.sql` on existing databases, and `infra/Grant-DatabaseAccess.sql` |
| Azure SQL: people lookup database | Read, SQL over TLS, SQL authentication | `ConnectionStrings:PeopleContext` | The readiness check passed against an empty database of that name. Real lookup data was not used | Staff-number to display-name lookups against the shared people database |
| Azure Key Vault | Read, HTTPS. Secrets and an optional Data Protection key-wrapping key | `KeyVault:Uri`; `DataProtection:KeyVaultKeyUri` | Not checked | Start-up with a real vault. The managed identity needs Key Vault Secrets User and, for key wrapping, Key Vault Crypto User |
| Azure Blob Storage | Read/write, HTTPS. Shared Data Protection key ring | `DataProtection:BlobUri` and the related `DataProtection:*` settings | Not checked. The default local key ring was used | Sign-in and antiforgery across more than one replica. The identity needs Storage Blob Data Contributor |
| Microsoft Graph mail | Outbound, HTTPS. `sendMail` as a user-assigned managed identity, no retry, 30 second limit | `Mail:Enabled`, `Mail:ManagedIdentityClientId`, `Mail:SenderMailbox` | Not checked. Mail was disabled (the default) | A real send with `Mail:Enabled=true`. Exchange Online RBAC for Applications with `Mail.Send` scoped to the sender mailbox |
| Azure Application Insights and monitor private link | Outbound, HTTPS | Set in `infra` | Not checked | Telemetry arrives in the real workspace over the private link |
| In-memory wizard session | In process | None | Not checked | A wizard in progress is lost when a replica restarts or a request lands on another replica (see L6) |

No file share, FTP server or message queue is used. The legacy IDT Security database is no longer a dependency.

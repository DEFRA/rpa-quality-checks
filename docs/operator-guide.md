# Operator guide: Azure Container Apps

For the team that deploys and supports the RPA Quality Check Portal on Azure Container Apps (ACA). This guide
describes the checked-in infrastructure and application; nothing here has been deployed or validated in a live
subscription (see [Not verified](#not-verified)). Detail and commands are in the [infrastructure guide](../infra/README.md);
application settings are in the [README](../README.md#required-deployment-configuration). Developers: see the
[developer guide](./developer-guide.md).

## Azure topology

`infra\main.bicep` (foundation) creates the following in an existing resource group. `infra\app.bicep` then activates
the application. No application starts after the foundation.

| Component | Purpose and key settings (from the Bicep) |
|---|---|
| Virtual network with an `aca` subnet and a private-endpoint subnet | The ACA subnet must be /27 or larger. NSGs keep default VNet rules and are not an egress allow-list. |
| ACA environment (`<prefix>-<env>-env`), Consumption profile | Public network access disabled; private DNS zone for the environment. |
| Container app (`<prefix>-<env>-app`) | One container `web`, ingress target port 8080, HTTP, insecure traffic not allowed, single active revision. |
| User-assigned managed identity (`<prefix>-<env>-id`) | The one runtime identity for ACR pull, Key Vault, Blob, Application Insights and Graph mail. |
| Azure Container Registry | Public access disabled; admin and anonymous pull disabled; runtime has `AcrPull`. |
| Key Vault | RBAC authorization, public access disabled, purge protection on. Holds the configuration secrets and the `data-protection` wrapping key. Runtime has `Key Vault Secrets User`. |
| Storage account (private) | Container `data-protection` holds the shared key ring (`keys.xml`). Runtime has `Storage Blob Data Contributor`. |
| Azure SQL server and `QualityContext` database | General Purpose serverless Gen5, public access disabled, mixed-mode authentication (`azureADOnlyAuthentication: false`). The Entra administrator is for DBAs, not the runtime. |
| Azure Managed Redis (`redis<globalStem>`) | TD04 (Workflow Session State). Public access disabled; Microsoft Entra authentication only (`accessKeysAuthentication: Disabled`); runtime identity holds the `default` access policy via an access-policy assignment, not an Azure RBAC role. SKU and high-availability are explicit deployment parameters (`redisSkuName`, `redisHighAvailability`; see [infrastructure guide](../infra/README.md)) - no default is baked in. |
| Log Analytics, Application Insights, private link scope and endpoint | Public ingestion and query disabled. Runtime has `Monitoring Metrics Publisher` on the component. |
| Private endpoints and private DNS | SQL, Key Vault, Blob and Redis are reached privately. |

`PeopleContext` (the staff-number to name lookup) is a separate, externally owned database. The templates do not create
it or grant access to it; only the name of a Key Vault secret holding its connection string is supplied.

## What the operator controls

| Item | Owner and notes |
|---|---|
| Resource group, subscription, region, parameters | Receiving team. Use the same group, location, prefix, environment and tags for both stages. Parameter examples (`main.parameters.example.json`, `app.parameters.example.json`) contain `null` for unknown values and are not deployable; copy them outside Git. |
| Entra registration, app roles, role assignments, client secret | Identity team. |
| SQL access grants and migrations | DBA. No start-up migration or Bicep creates the schema. |
| Image build and push | A separate authorised build principal. The runtime identity can only pull. |
| Exchange Online mailbox and its Application `Mail.Send` scope | Messaging owner. |
| Alerts, action groups, recovery procedures | Receiving team. None are generated. |

## Required configuration names

Names only; values come from your secret store. Environment variables use `__` for `:`. `app.bicep` sets all of these
except the secret values, which are Key Vault secret references resolved by ACA through the identity.

| Setting | Source in `app.bicep` |
|---|---|
| `AzureAd__Instance`, `AzureAd__TenantId`, `AzureAd__ClientId` | Cloud login endpoint; `entraTenantId`; `entraClientId` |
| `AzureAd__ClientSecret` | Key Vault secret named by `entraClientSecretName` |
| `Authorization__BasicAccessRole`, `__BankTeamMemberRole`, `__BankAdminRole`, `__BankTeamLeaderRole`, `__OutboundTeamMemberRole`, `__OutboundTeamManagerRole`, `__OutboundAdminRole` | The seven `*Role` parameters (all must be distinct app-role values) |
| `Identity__AuditNameClaimType` | `auditNameClaimType` |
| `ConnectionStrings__QualityContext` | Key Vault secret named by `qualityConnectionStringSecretName` |
| `ConnectionStrings__PeopleContext` | Key Vault secret named by `peopleConnectionStringSecretName` |
| `Mail__Enabled`, `Mail__ManagedIdentityClientId`, `Mail__SenderMailbox` | `mailEnabled` (default `false`); the identity's client ID; `mailSenderMailbox` |
| `DataProtection__Enabled`, `__BlobUri`, `__KeyIdentifier`, `__ApplicationName`, `__ManagedIdentityClientId` | `true`; the key-ring blob; the versionless `data-protection` key; `<prefix>-<env>`; the identity's client ID |
| `Redis__HostName`, `__Port`, `__ManagedIdentityClientId` | TD04 (Workflow Session State): `redis.outputs.hostName`/`redis.outputs.port` from `main.bicep` via the `redis` existing-resource lookup in `app.bicep`; the identity's client ID. Authenticated with Microsoft Entra ID only - no access key leaves `main.bicep`. |
| `APPLICATIONINSIGHTS_CONNECTION_STRING`, `Telemetry__ManagedIdentityClientId` | The Application Insights component; the identity's client ID |
| `ReverseProxy__KnownIPNetworks__0`, `HttpsRedirection__HttpsPort`, `AllowedHosts` | The ACA subnet CIDR; `443`; the application host name |
| `ASPNETCORE_ENVIRONMENT`, `ASPNETCORE_HTTP_PORTS`, `OTEL_SERVICE_NAME` | `Production`; `8080`; `rpa-quality-checks` |

An empty or invalid required value stops start-up with a message naming the setting. The Quality connection string must
use SQL authentication with `Encrypt=True`; Windows Integrated Security does not work in the Linux container.

## First deployment

Follow the numbered checkpoints in the [infrastructure guide](../infra/README.md#manual-deployment-checkpoints). In order:

1. **Check the templates locally**: `.\infra\Test-Templates.ps1 -BicepPath '<path to bicep>'`, with your private parameter
   files for the parameter check. Run an Azure what-if before every deployment.
2. **Foundation**: deploy `main.bicep` with `az deployment group create`, then read the outputs
   (`applicationOrigin`, `signInCallback`, `signOutCallback`, `registryLoginServer`, `managedIdentityClientId`,
   `keyVaultName`, `sqlServerHost`, `dataProtectionKeyBootstrap`, and others). Outputs contain no secrets.
3. **Entra registration** (identity team, see below), using the `applicationOrigin` output.
4. **Image**: build and push (see [Image build](#image-build)); record the immutable `sha256:` digest from the registry.
5. **Secrets**: populate the three Key Vault secrets through approved private access.
6. **Database**: DBA runs [Grant-DatabaseAccess.sql](../infra/Grant-DatabaseAccess.sql) and either lets the migration
   create a new schema or runs [Database\002_EfCoreBaseline.sql](../Database/002_EfCoreBaseline.sql) on an existing
   database (see [Database](#database-and-managed-identity-grants)).
7. **Data Protection key**: run the bootstrap script (see below) before activating the application.
8. **Mail** (optional, last): provision the mailbox and its scoped permission, then set `mailEnabled` to `true`.
9. **Application**: deploy `app.bicep` with `imageRepository` and `imageDigest`, then run the
   [acceptance checklist](#acceptance-checklist).

The foundation deliberately does not create the wrapping key, because creating it over ARM fails with
`ForbiddenByConnection` when the vault is private. Keep the vault private and use a host with private DNS access.

## Entra registration and app roles

The identity team runs [infra\entra\New-QualityChecksEntraRegistration.ps1](../infra/entra/New-QualityChecksEntraRegistration.ps1)
after `az login` with permission to create app registrations. Without `-Apply` it only prints the plan.

```powershell
./infra/entra/New-QualityChecksEntraRegistration.ps1 -DisplayName 'RPA Quality Checks (<env>)' -ApplicationOrigin '<applicationOrigin output>'
./infra/entra/New-QualityChecksEntraRegistration.ps1 -DisplayName 'RPA Quality Checks (<env>)' -ApplicationOrigin '<applicationOrigin output>' -Apply
```

With `-Apply` it creates a single-tenant (`AzureADMyOrg`) web registration with the redirect URI
`<origin>/signin-oidc`, front-channel logout `<origin>/signout-callback-oidc`, implicit grant off, a service principal,
and seven user app roles. Default role values are `QualityChecks.BasicAccess`, `QualityChecks.BankTeamMember`,
`QualityChecks.BankAdmin`, `QualityChecks.BankTeamLeader`, `QualityChecks.OutboundTeamMember`,
`QualityChecks.OutboundTeamManager` and `QualityChecks.OutboundAdmin`; override them with the `-*Role` parameters. The
values must equal the application's `Authorization__*Role` settings. It prints `AzureAd__TenantId` and
`AzureAd__ClientId`.

It does **not** create a client secret (store the value in the Key Vault secret named by `entraClientSecretName`) and does
not assign users or groups. The portal cannot assign roles; the old Access page POST returns HTTP 410. `-AddUpnClaim`
adds the `upn` claim, but the application accepts only a staff-number audit claim, so the identity team must certify the
claim named by `Identity__AuditNameClaimType` and the `People` database mapping before cutover.

Role changes apply on a fresh sign-in; existing cookies (30-minute sliding expiry) can stay valid until they expire.

## Database and managed-identity grants

- [infra\Grant-DatabaseAccess.sql](../infra/Grant-DatabaseAccess.sql): run once per environment by the DBA, connected to
  `QualityContext` as the Entra SQL administrator. Replace the two placeholders; it creates a SQL-authentication
  contained user, adds it to `db_datareader` and `db_datawriter` only (do not add `db_owner` or `db_ddladmin`), and
  re-running it rotates the password. Store the matching full connection string in the Key Vault secret.
- The runtime identity is not a SQL user. SQL is reached with the SQL-authentication connection string, not the managed
  identity. The runtime identity's Azure roles are `AcrPull`, `Key Vault Secrets User`, `Storage Blob Data Contributor`,
  `Monitoring Metrics Publisher` on the component, and a key-scoped crypto role on the wrapping key (assigned by
  `app.bicep`).
- The schema is not created by the application unless `ApplyMigrationsOnStartup` is `true`, which `app.bicep` does not
  set. Apply schema changes with a migration identity that has DDL rights, using a script from
  `dotnet ef migrations script --idempotent`. For an existing database run
  [Database\002_EfCoreBaseline.sql](../Database/002_EfCoreBaseline.sql) once first.
- The Grant script's comments still describe the data layer as EF6; the application now uses EF Core 10 (see the
  [developer guide](./developer-guide.md#compatibility-cautions)). The grants themselves are unchanged.
- `PeopleContext` access is granted by the owner of that database.

## Data Protection key bootstrap

[infra\Initialize-DataProtectionKey.ps1](../infra/Initialize-DataProtectionKey.ps1) creates or verifies the RSA key
`data-protection` and its rotation policy. Run it after the foundation, on a host with private DNS and network access to
the vault, signed in with `az login`, by an operator with Key Vault Crypto Officer (or equivalent) on the vault.

```powershell
.\infra\Initialize-DataProtectionKey.ps1 -SubscriptionId '<id>' -ResourceGroupName '<rg>' -VaultName '<vault>' `
  -WrappingKeySize <2048|3072|4096> -WrappingKeyRotationDays <days> -WrappingKeyExpiryDays <days>
```

Use the values from the foundation output `dataProtectionKeyBootstrap`. The script refuses to run unless the vault has
public access disabled, RBAC enabled and bypass `None`; it never changes networking or role assignments. It reuses an
existing key only if it is enabled, unexpired, RSA of the requested size and limited to `wrapKey`/`unwrapKey`; otherwise it
stops without changing it. Rotation must be strictly before expiry (minimum 28 days each). It prints the versioned key
ID and never exports key material. Keep older key versions: the stored key ring references specific versions and rotation
does not re-wrap it. [Test-KeyBootstrap.ps1](../infra/Test-KeyBootstrap.ps1) tests the script offline.

## Image build

The multi-stage [Dockerfile](../Dockerfile) builds the `production` target (default parent `2.1.9-dotnet10.0`, port 8080).
Build arguments `BUILD_VERSION`, `VCS_REF` and `BUILD_DATE` are written to the labels
`org.opencontainers.image.version`, `.revision` and `.created` (defaults `unversioned`, `unknown`, `unknown`).

```powershell
docker build --target production -t rpa-quality-checks:<version> `
  --build-arg BUILD_VERSION=<version> --build-arg VCS_REF=$(git rev-parse HEAD) `
  --build-arg BUILD_DATE=$(Get-Date -AsUTC -Format s)Z -f Dockerfile .
```

If the default NuGet source is unreachable, add `--build-arg NUGET_SOURCE=<feed URL>` (a non-secret package source). After
the build, confirm the three labels with `docker inspect`. Push to the new ACR using a separate authorised principal, then
use the registry digest (not the local image ID) as `imageDigest`.

## Health

| Endpoint | Meaning |
|---|---|
| `/health/live` | Process is up; runs no dependency checks. Always anonymous, no HTTPS redirect. |
| `/health/ready` | 200 only if both `QualityContext` and `PeopleContext` answer `SELECT 1` within 3 seconds; otherwise 503. |

ACA liveness and readiness probes use HTTP port 8080 with the application host name in the `Host` header, a 10-second
period and three-failure threshold. Failures log events `1002` (SQL readiness) and `1001` (authentication rejected) with a
code only, no connection details.

## Acceptance checklist

Run after `app.bicep`. Items marked (A) come from the infrastructure guide's list; the rest are from the
[integrations table](./handover/integrations.md).

- [ ] The application is reachable over HTTPS at `applicationOrigin` and the container starts without a configuration error.
- [ ] `/health/live` returns 200 and `/health/ready` returns 200; stopping either SQL path gives 503 for readiness only. (A)
- [ ] `/Account/AccessDenied` returns 403 and `/Account/AuthenticationFailed` returns 401 anonymously.
- [ ] Entra sign-in works with the real registration and redirect URI, and sign-out returns to the registered callback. (A)
- [ ] Each of the seven app roles reaches only its pages (README permission matrix); a user with no role is denied.
- [ ] The audit claim is present and the staff number resolves to a name in `People`.
- [ ] Complete a Bank Account check end to end and verify it saves, exports CSV and rechecks.
- [ ] Complete an Outbound Correspondence check. **Expected to fail today**: step 1 is fixed, but the create wizard still
      returns HTTP 500 at step 2 (`CreateQuestions`, known limitation L4); do not accept a release as functionally complete until it is fixed.
- [ ] Cookies and anti-forgery survive a replica or revision change, showing the shared key ring works. (A)
- [ ] The Blob key ring exists and the key wrapping works (no `ForbiddenByConnection` or authorization errors in logs).
- [ ] Mail, if enabled: a send as the approved mailbox works and a send as another mailbox is refused.
- [ ] Telemetry arrives in the workspace over the private link.
- [ ] Image labels show the intended `version`, `revision` and `created`.
- [ ] Real ACA forwarding and trust works with the configured proxy range. (A)

## Troubleshooting

| Symptom | Likely cause and action |
|---|---|
| Container exits at start with `Required external configuration '<key>' is missing` or `... must ...` | A required setting is empty or invalid. Check the environment variable and the secret reference. |
| `DataProtection:... ` error at start | `DataProtection__Enabled=true` needs a container/blob `BlobUri`, a versionless `KeyIdentifier`, an `ApplicationName` and a GUID `ManagedIdentityClientId`; unknown `DataProtection__*` names are rejected. |
| Readiness 503, liveness fine | One of the SQL connections fails. Check private DNS, the SQL user created by `Grant-DatabaseAccess.sql`, the connection string secret, and the `PeopleContext` owner's grants. |
| Sign-in loop or failure at `/Account/AuthenticationFailed` | Redirect URI mismatch, wrong tenant, missing or non-staff-number audit claim, or wrong client secret. Look for `AuthenticationRejected` events with `IDENTITY_CONTRACT_REJECTED` or `OIDC_REMOTE_FAILURE`. |
| 403 on a page after sign-in | Role missing or role value differs in case or spelling from `Authorization__*Role`. Remember a new assignment needs a new sign-in. |
| Users signed out or antiforgery errors after scaling or a restart | Key ring not shared, or a different `ApplicationName`. Confirm Data Protection settings; keep one replica until the wizard session issue is resolved. |
| A check in progress disappears | If start-up logs show `Redis:HostName must identify the Azure Managed Redis endpoint.`, both `redisSkuName` and `redisHighAvailability` were not supplied (no default - see [infrastructure guide](../infra/README.md)), or the cache resource failed to deploy. Otherwise confirm the identity's access-policy assignment on the `default` database and that the cache is reachable from the ACA subnet (private endpoint, DNS zone `privatelink.redis.azure.net`). |
| Key bootstrap fails with `ForbiddenByConnection` or a CLI error | The host is not on the private network, or the operator lacks Key Vault Crypto Officer. Do not open the vault. |
| Image pull or secret resolution fails | Role propagation not complete, or the secret name is wrong. Verify `AcrPull` and `Key Vault Secrets User`, then retry. |
| Mail not arriving | `Mail__Enabled` is not `true` (a warning is logged and nothing is sent), or Exchange authorisation is missing. HTTP 202 only means accepted. A failed send is not retried. |
| Outbound Correspondence create returns 500 | Known limitation L4 (step 2, `CreateQuestions`); not caused by deployment. |
| Wrong or empty page after redirect | Check `AllowedHosts`, `ReverseProxy__KnownIPNetworks__0` and `HttpsRedirection__HttpsPort`. |

Roll back an application failure by redeploying the last known-good image digest and configuration; keep the foundation,
identity and key ring. Schema and data rollback belong to the DBA. No rollback time has been rehearsed.

## Not verified

From the [validation record](./handover/validation.md), [integrations](./handover/integrations.md) and the
[infrastructure guide](../infra/README.md):

- The container image build (it failed on NuGet restore in the development environment) and the image labels.
- The Bicep templates and Entra script: not deployed; no what-if, quota, policy, cost, recovery or compliance checks. `az bicep build`
  could not be exercised in the authoring environment.
- Real Entra sign-in, role-based access with real tokens, and the emitted staff-number claim.
- Azure SQL with real credentials, the `PeopleContext` lookup, and real existing databases.
- Key Vault, Blob key ring, Graph mail (disabled by default), Application Insights and private link.
- Azure Managed Redis (TD04 session store): the Bicep compiles and the data-access policy assignment is in place, but no live cache has been deployed, so Microsoft Entra authentication against a real Redis instance has not been exercised here (L6).
- The Bank Account wizard end to end, and any completed Outbound Correspondence check (L4).
- Running more than one replica. Keep `minReplicas` and `maxReplicas` at 1.
- The accessibility result: WCAG 2.2 AA not met (36 of 55 criteria); see [docs\accessibility](./accessibility/README.md).
- Decisions D-12 (cost ceiling), D-13 (RPO/RTO) and D-15 (acceptable downtime) remain pending (infrastructure guide).

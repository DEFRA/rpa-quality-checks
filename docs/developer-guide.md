# Developer guide

For developers maintaining the RPA Quality Check Portal after its move from .NET Framework to .NET 10. This guide
describes the checked-in implementation; it is not proof of production readiness. Status at handover is in the
[handover package](./handover/README.md).

Start with the [README](../README.md): it covers [required configuration](../README.md#required-deployment-configuration),
the [permission matrix](../README.md#permission-matrix), [focused validation](../README.md#focused-validation) and the
[container](../README.md#container). See the [operator guide](./operator-guide.md) for Azure deployment and support.

## What changed

| Area | Current approach | What this means for maintenance |
|---|---|---|
| Runtime | ASP.NET Core MVC on .NET 10 (`net10.0`), run in a Linux container on the Defra `dotnetcore` parent image. | Deploy a rebuilt image. The app listens on HTTP 8080 in the container. |
| Web UI | MVC controllers and Razor views, one controller area per check type. Default route `{controller=Home}/{action=Index}/{id?}`. | Change a controller, its view model and its `.cshtml` together. |
| Data access | EF Core 10 (`Microsoft.EntityFrameworkCore.SqlServer`, `Microsoft.Data.SqlClient`) with migrations. | The schema is managed by migrations; see [Database](#database-schema-and-migrations). |
| Authentication | Microsoft Entra OpenID Connect (authorization code) through Microsoft.Identity.Web, with a secure cookie. App-role claims map to seven permissions. | IIS/Negotiate and the IDT Security database are no longer used for sign-in. See [Authentication](#authentication-and-permission-matrix). |
| Configuration | Environment variables (`__` for `:`), `appsettings.json` with deliberately empty required values. | Missing or invalid required values stop start-up. Never commit secrets. |
| Email | Microsoft Graph `sendMail` through a raw `HttpClient` and a user-assigned managed identity. | No SMTP and no mail password. Off unless `Mail:Enabled` is `true`. |
| Shared state | Data Protection key ring in Blob Storage wrapped by a Key Vault key (optional, `DataProtection:Enabled`). | Needed before more than one replica; see [Compatibility cautions](#compatibility-cautions). |
| Telemetry | Application Insights SDK, optionally with a managed identity for ingestion. | No connection string means no registration. |
| Infrastructure | Bicep in [infra](../infra/README.md). | Owned by the receiving team; not deployed or validated in the development environment (L7). |

## Where to work

Paths are relative to `RPA.QualityPortal\RPA.QualityPortal`.

| Location | Responsibility |
|---|---|
| `Program.cs` | Builds the app, forwarded headers, optional `ApplyMigrationsOnStartup`, error handling, `en-GB` localisation, HTTPS redirection (skipped for `/health/live` and `/health/ready`), authentication, authorization, health endpoints and the default route. |
| `Services\ApplicationServices.cs` | The single registration point: configuration validation, Entra, cookies, authorization policies, health checks, `QualityContext`/`PeopleContext`, and every service. Add new services here. |
| `Services\QualityPermissions.cs` | The seven permission names, their configuration keys and the role-claim check. |
| `Services\AuditIdentity.cs` | Validates the `tid` claim and normalises the staff-number audit claim. |
| `Services\SharedDataProtection.cs`, `ApplicationInsightsRegistration.cs`, `TrustedForwarding.cs`, `MailSettings.cs`, `SqlReadinessHealthCheck.cs` | Options validation and registration for key ring, telemetry, proxy trust, mail and readiness. |
| `Controllers\BankAccount`, `Controllers\OutboundCorrespondence` | Controllers per check type: `BankAccountController`, `BankAccountReCheckController`, `OutboundCorrespondenceController`, `OutboundCorrespondenceReCheckController`, `OutboundCorrespondenceMIController`. |
| `Controllers\AdminController.cs`, `HomeController.cs`, `AccountController.cs`, `ErrorController.cs`, `PeopleController.cs` | Admin (unlock checks, resend emails, informational Access page), home, anonymous account result pages, error page and staff-name search. All derive from `QualityController` except Account and Error. |
| `Models\CheckTypes`, `Models\*DropDowns`, `Models` | Entities: the four check types, lookup tables, answers, results, challenges, locks, audit. |
| `ViewModels` | View models per check type, including MI (management information) statistics. |
| `Services` (`*Service.cs`) | Business logic: `BankAccountService`, `OutboundCorrespondenceService`, `AnswerService`, `AuditService`, `FilterService`, `LockService`, `MIService`, `PeopleService`, `EmailService`, `SendService`, `ExportService`. |
| `DAL` | `QualityContext`, `PeopleContext`, their interfaces and `QualityContextFactory` (design time only). |
| `Infrastructure\SessionStore.cs` | In-memory wizard session; see cautions. |
| `Migrations` | `InitialCreate` (`20261127164944`) and `QualityContextModelSnapshot`. |
| `Views`, `ViewComponents` | Razor views per controller, shared layout and navigation, view components for email and MI blocks. |
| `Files\` | `Outbound Correspondence Accreditation.xlsx`, copied to the output and publish folders by the project file. |
| `..\RPA.QualityPortal.Tests` | NUnit tests (see [Tests](#tests-and-verification-boundaries)). |
| `..\..\Database\002_EfCoreBaseline.sql` | One-time baseline for existing databases. |
| `..\..\infra`, `..\..\Dockerfile`, `..\..\dev-entrypoint.sh` | Infrastructure, image and development-container entry point. |

The project file removes `Controllers\OutboundCorrespondenceReChecksController.cs` and
`Controllers\OutboundCorrespondence\OutboundCorrespondenceAccreditationController.cs` from compilation (work in
progress that was never part of the original project). Enabling either needs a separate permission review (README).
`Services\AccessService.cs` and `Infrastructure\IdtRoleClaimsTransformation.cs` still read an `IDTSecurityConnection`
string with ADO.NET, but neither is registered in `ApplicationServices.cs`.

## Startup and configuration

`AddQualityPortalApplication` throws `InvalidOperationException` at start-up when any of these is missing or invalid:
`AzureAd:TenantId` (a non-empty GUID), `AzureAd:ClientId` (a non-empty GUID), `AzureAd:Instance` (absolute HTTPS URL
with no user info, query or fragment), `AzureAd:ClientSecret`, `Identity:AuditNameClaimType` (no whitespace), the seven
`Authorization:*Role` values (each a token-safe value of at most 120 characters, and all seven distinct),
`ConnectionStrings:QualityContext` and `ConnectionStrings:PeopleContext`. Smoke test S1 confirmed this with the
checked-in empty settings ([validation](./handover/validation.md)).

Optional or conditional settings:

| Setting | Behaviour (from the source) |
|---|---|
| `ApplyMigrationsOnStartup` | `true` runs `Database.Migrate()` on `QualityContext` at start-up. Default `false` in `appsettings.json`. |
| `DataProtection:Enabled` | `false` (default) keeps the local key ring. When `true`, `BlobUri` (container/blob), `KeyIdentifier` (versionless `/keys/<name>`), `ApplicationName` and `ManagedIdentityClientId` (GUID) are all required. Unknown keys under `DataProtection` fail start-up. |
| `Mail:Enabled`, `Mail:ManagedIdentityClientId`, `Mail:SenderMailbox` | See [Email](#email-and-export-services). |
| `APPLICATIONINSIGHTS_CONNECTION_STRING` (or `ApplicationInsights:ConnectionString`), `Telemetry:ManagedIdentityClientId` | An identity setting without a connection string fails start-up; a blank identity value is an error, not an opt-out. |
| `ReverseProxy:KnownProxies`, `ReverseProxy:KnownIPNetworks` | Explicit proxy addresses or canonical CIDRs only. With none configured, forwarded-header processing is off. Forward limit is 1. |
| `HttpsRedirection:HttpsPort` | Defaults to 443. |

`appsettings.SIT.json`, `appsettings.UAT.json` and `appsettings.Production.json` are empty (`{}`). Local development uses
`launchSettings.json` (`ASPNETCORE_ENVIRONMENT=Development`, `https://localhost:53161;http://localhost:53168`); supply the
required values with user-secrets or environment variables.

Middleware order in `Program.cs`: forwarded headers, optional migration, exception handler and HSTS (non-Development)
or developer exception page, `en-GB` localisation only, HTTPS redirection (not for the two health paths), static files,
routing, authentication, authorization. `/health/live` runs no checks; `/health/ready` runs `quality-sql` and
`people-sql` (`SELECT 1`, 3-second timeouts) and returns 503 if either fails. Both are anonymous. Anti-forgery
validation is applied globally to unsafe methods.

## Authentication and permission matrix

The [README](../README.md#permission-matrix) holds the authoritative matrix and
[identity contract](../README.md#identity-and-operational-contract). Summary of what the code enforces:

| Surface | Policy applied | Satisfied by (role claim `roles`, case-sensitive) |
|---|---|---|
| `HomeController` | `Quality Checks: Basic Access` | Basic Access |
| `BankAccountController`, `BankAccountReCheckController` | `Quality Checks: BA Team Member` | BA Team Member |
| `OutboundCorrespondenceController`, `OutboundCorrespondenceReCheckController`, `OutboundCorrespondenceMIController` | `QualityChecks.OutboundAccess` | OC Team Member **or** OC Team Manager |
| `AdminController` | `QualityChecks.AdminAccess` | OC Admin **or** BA Admin |
| Anything else without a policy (for example `PeopleController`) | Fallback policy | Any authenticated user |
| `AccountController` (`AccessDenied`, `AuthenticationFailed`) | `[AllowAnonymous]` | Anonymous; returns 403 and 401 |

- Each permission is matched independently against the configured role value; an admin or manager role does not imply
  membership or Basic Access.
- Sign-in fails (generic `/Account/AuthenticationFailed`, event 1001) unless the ID token has exactly one `tid` equal to
  the configured tenant and exactly one audit claim (`Identity:AuditNameClaimType`) that normalises to a staff number
  (lowercase; `earth\` and `demeter\` removed; `m0` replaced by `m`; letters and digits only). UPNs and emails are
  rejected. `People.StaffNumber` is still the lookup key.
- Cookie `__Host-QualityPortal.Auth`: HTTP-only, secure, SameSite Lax, 30-minute sliding expiry. Inbound claim mapping
  is off; the audit claim is the identity name and `roles` is the role claim.
- `POST Admin/Access` is retired and returns HTTP 410. Roles are assigned in Entra; nothing migrates IDT users or roles (L9).
- Role values are supplied as the seven `Authorization:*Role` settings. The Entra script
  [New-QualityChecksEntraRegistration.ps1](../infra/entra/New-QualityChecksEntraRegistration.ps1) creates roles with default
  values `QualityChecks.BasicAccess`, `QualityChecks.BankTeamMember`, `QualityChecks.BankAdmin`,
  `QualityChecks.BankTeamLeader`, `QualityChecks.OutboundTeamMember`, `QualityChecks.OutboundTeamManager` and
  `QualityChecks.OutboundAdmin`; they must match the application settings. There are no default mappings in the app.

## Database schema and migrations

- **Contexts.** `QualityContext` (read/write, `CommandTimeout(1000)`, retry on failure) and `PeopleContext` (the shared
  staff-number to name lookup, read through `IPeopleContext`, retry on failure). The schema is only managed for
  `QualityContext`.
- **Baseline.** `Migrations\20261127164944_InitialCreate` creates the schema (28 tables when applied in smoke test S2).
- **New, empty database.** Let the migration create it, with `ApplyMigrationsOnStartup=true` in a local run or by script.
- **Existing databases** (created by the previous EF6 model): do not run `InitialCreate`. Run
  [Database\002_EfCoreBaseline.sql](../Database/002_EfCoreBaseline.sql) once; it creates `__EFMigrationsHistory` if absent
  and records `20261127164944_InitialCreate`. Do not run it on an empty database.
- **Changing the schema.** Change the model, add a migration and commit it. `QualityContextFactory` lets `dotnet ef` run
  without the web host; it reads `ConnectionStrings__QualityContext`, and otherwise falls back to a LocalDB default.

  ```powershell
  cd RPA.QualityPortal
  dotnet ef migrations add <Name> --project RPA.QualityPortal
  dotnet ef migrations script --idempotent --project RPA.QualityPortal
  ```

  (`Microsoft.EntityFrameworkCore.Design` is referenced by the project; the `dotnet ef` tool itself is not pinned in a
  tool manifest in this repository, so install it first.)
- **Not verified here.** Migrations were applied only to a disposable SQL Server 2022 container. Migration against real
  Azure SQL and a comparison with real existing databases are not done.

## Email and export services

- `EmailService` (`IMessageService`) builds the HTML `MailMessage` for Outbound Correspondence and Bank Account checks
  and rechecks. `SendService` (`ISendService.sendEmail`) sends it. Controllers call both after a check is completed;
  `AdminController` resends for existing checks and has an email on/off control.
- `SendService` behaviour: if `Mail:Enabled` is not `true` it logs a warning and sends nothing. Otherwise it needs
  `Mail:ManagedIdentityClientId`, acquires a Graph token with `ManagedIdentityCredential`, and POSTs
  `users/{mailbox}/sendMail` with a 30-second timeout and no retry. The mailbox is `Mail:SenderMailbox`, or the message's
  From address when empty. Anything other than HTTP 202 throws. Attachments throw `NotSupportedException`. 202 means
  accepted, not delivered.
- `ExportService` builds CSV text (`Build` for Outbound Correspondence, `BuildBank` for Bank Account). The controllers
  return it as `text/csv` with a timestamped name (`OutBoundCorrespondenceQC_<yyyyMMddHHmmss>.csv`,
  `BankAccountQC_<yyyyMMddHHmmss>.csv`). Lazy loading is gone, so navigations read by the export are loaded with
  `Include`; add an `Include` when you add an exported navigation.

## Tests and verification boundaries

Run from `RPA.QualityPortal`:

```powershell
dotnet build .\RPA.QualityPortal.sln -c Release
dotnet test .\RPA.QualityPortal.sln -c Release --no-build
dotnet test .\RPA.QualityPortal.Tests\RPA.QualityPortal.Tests.csproj --no-build --filter "FullyQualifiedName~Authentication|FullyQualifiedName~AdminControllerTest"
```

The test project (NUnit 3, Moq, EF Core SQLite, `Microsoft.AspNetCore.Mvc.Testing`) has controller, service,
authentication and permission tests, plus an SBI attribute test. Authentication tests use fictional role values and an
in-process server with real protected cookies and offline OIDC metadata. They do not contact Entra or any database
server. At handover: 425 tests, 425 passed, 0 failed, 0 skipped; Release build with 0 errors and 0 warnings
([validation](./handover/validation.md)).

Other checks:

- Eight smoke tests ran the Release build against a disposable SQL Server (start-up, migration, health, anonymous pages, the Outbound wizard over HTTP).
- The accessibility assessment is in [docs\accessibility](./accessibility/README.md); its scan configuration is
  [tests\Accessibility\wcag-scan.config.json](../tests/Accessibility/wcag-scan.config.json). The assessed portal does
  not conform to WCAG 2.2 AA (36 of 55 criteria met).
- Infrastructure checks: [Test-Templates.ps1](../infra/Test-Templates.ps1) (compiles Bicep, runs synthetic negative tests,
  optionally validates parameter files) and [Test-KeyBootstrap.ps1](../infra/Test-KeyBootstrap.ps1) (offline tests for
  `Initialize-DataProtectionKey.ps1`).

**Not proved by anything in the repository:** real Entra sign-in and role-based access with real tokens, the Bank
Account wizard end to end, completing an Outbound Correspondence check, mail through Graph, the Key Vault and Blob key
ring, Application Insights, the container image build, and the Bicep and Entra scripts.

### Known limitations (open, not fixed)

Full list: [known-limitations.md](./handover/known-limitations.md). The ones that matter when changing code:

- **L4 - Outbound Correspondence wizard cannot be completed.** Step 1 is fixed: in `Models\CheckTypes\OutboundCorrespondence.cs`
  `UniqueIdentifierFull` and `CrmReferenceFull` now use `(Prefix?.Text ?? "") + value`, covered by
  `OutboundCorrespondenceModelTest`. Step 2 still fails: `GET /OutboundCorrespondence/CreateQuestions` returns 500 because
  the action discards the result of `CreateListQuestions(...)` and returns a null model (`CreateQuestions.cshtml` line 37).
  Later steps saved a check when posted directly. Whether the original application behaved the same way has not been
  established. This blocks a `Met` status for functional validation. Other failing pages are L10.
- **L6 - wizard state now in Azure Managed Redis** (`SessionStore.cs`, TD04), replacing an interim Azure SQL Database store; the live round trip and infra provisioning are open.
- **L2 - NU1903** (closed): `Microsoft.Bcl.Cryptography` is pinned to 10.0.16 in both projects.
- **L5 - accessibility** failures (10 criteria failing, 9 not tested).
- **L10 - other failing pages** (error page, re-checks, MI details, export); see known-limitations.md.

## Compatibility cautions

- **Wizard session is per replica.** `SessionStore` holds values by reference in `IMemoryCache` (cookie
  `.QualityPortal.Session`, 480-minute sliding expiry). It is lost on restart and not shared. The infrastructure
  guidance is to keep `minReplicas` and `maxReplicas` at 1 until this is stored centrally.
- **Set the Data Protection key ring before scaling.** Without it each replica has its own keys, so cookies and
  anti-forgery tokens fail across replicas. Use `DataProtection:Enabled=true` with the four settings above.
- **README and code differ on Data Protection and Key Vault settings.** The README describes `KeyVault:Uri`
  configuration loading and `DataProtection:KeyVaultKeyUri`. The checked-in code has no Key Vault configuration provider
  and binds `DataProtection:KeyIdentifier` (and fails on unknown `DataProtection` keys), which is what `infra\app.bicep`
  sets. Secrets reach the app as environment variables from Container Apps secret references. Follow the code.
- **Infrastructure text still describes EF6.** [infra\README.md](../infra/README.md) and
  [infra\Grant-DatabaseAccess.sql](../infra/Grant-DatabaseAccess.sql) say the contexts are EF6 and that Entra-only SQL
  authentication is impossible. The project now uses EF Core 10 with `Microsoft.Data.SqlClient`. The templates still
  create a SQL-authentication contained user, mixed-mode SQL authentication and full connection-string secrets. Treat
  this as unchanged until the receiving team decides otherwise (README: the Entra-only infrastructure change is still to
  be done). Windows Integrated Security is not supported in the Linux container.
- **`Mail:ManagedIdentityClientId` is a client ID**, not an object or resource ID. There is no developer-credential
  fallback.
- **Culture.** Only `en-GB` is supported. The image keeps ICU enabled (`DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=false`).
- **Reverse proxy.** `AllowedHosts` and trusted proxy settings must match the ingress; wildcard trust is rejected.
- **Role comparison is case-sensitive** and the audit claim must be a staff number, not a UPN or email.
- **Image build.** [Dockerfile](../Dockerfile) has a `development` stage (restore, publish; `dev-entrypoint.sh` runs
  `dotnet watch`) and a `production` stage (non-root `dotnet` user, write permission removed, ICU installed, `dotnet
  RPA.QualityPortal.dll`). The image build did not complete in the development environment (L1).
- **Legacy leftovers.** `Views\Web.config` and the IDT-based classes above are not part of the running pipeline.

# Validation

What was run, with what result, and what was not.

## Environment

| Item | Value |
|---|---|
| Machine | Windows development machine |
| Tools | .NET SDK 11.0.101 building the `net10.0` target; Docker 29.10.1; git 2.56.1 |
| Database or other backing service | A disposable SQL Server 2022 container (`mcr.microsoft.com/mssql/server:2022-latest`) with SQL authentication. Microsoft Entra ID, Graph, Key Vault and Blob Storage were not reachable; placeholder configuration values were used |
| Source | Branch `02-cloud-readiness`; the delivered version is the commit at the tip of that branch |

## Build and unit tests (criteria 2 and 3)

| Check | Command | Result |
|---|---|---|
| Build | `dotnet build RPA.QualityPortal.sln -c Release` (in `RPA.QualityPortal`) | Succeeded: 0 errors, 0 warnings. A direct `Microsoft.Bcl.Cryptography` 10.0.16 reference in both projects overrides the vulnerable 10.0.2 (GHSA-jhxf-6qff-p2jg); `dotnet list package --include-transitive --vulnerable` reports none |
| Unit tests | `dotnet test RPA.QualityPortal.sln -c Release --no-build` | 425 total: 425 passed, 0 failed, 0 skipped (1 m 10 s). Includes two new tests in `OutboundCorrespondenceModelTest.cs` for the null-safe getters |
| Container image | `docker build --target production -t rpa-quality-checks:<version> --build-arg BUILD_VERSION=<version> --build-arg VCS_REF=$(git rev-parse HEAD) --build-arg BUILD_DATE=$(Get-Date -AsUTC -Format s)Z -f Dockerfile .` | **Not completed.** The build stopped at `dotnet restore` inside the container with NU1301 (SSL handshake failure reaching `api.nuget.org`). The Dockerfile maps the three build arguments to `org.opencontainers.image.version`, `revision` and `created`. The full image was not built |

Skipped tests: none.

## Smoke tests (criteria 4 and 5)

Run on the development machine, against the Release build of the delivered commit started with
`dotnet run -c Release --no-build` in the Development environment, on HTTP and HTTPS loopback ports, with the disposable
SQL Server. Entra values were placeholders, so no real sign-in was possible.

| # | Smoke test | Result | Evidence |
|---|---|---|---|
| S1 | Start-up refuses to run without its required external configuration | Passed | With the checked-in empty settings, start-up threw `InvalidOperationException: Required external configuration 'AzureAd:TenantId' is missing` |
| S2 | The database schema is created by the migration | Passed | With `ApplyMigrationsOnStartup=true` the app applied `20261127164944_InitialCreate`; the database then held 28 tables and the migration history row |
| S3 | Liveness check | Passed | `GET /health/live` returned 200 |
| S4 | Readiness check reflects the databases | Passed | `GET /health/ready` returned 200 with both databases present. It returned 503 while the people database did not exist |
| S5 | Account pages answer anonymously | Passed | `GET /Account/AccessDenied` returned 403 and `GET /Account/AuthenticationFailed` returned 401, as the README specifies |
| S6 | Protected pages are not served anonymously | Passed, with a caveat | `GET /`, `/BankAccount`, `/OutboundCorrespondence` and `/Admin` returned no page. They returned 500, not the expected redirect to Entra, because the placeholder tenant has no OpenID configuration to read (IDX20803). The redirect itself was not observed |
| S7 | Page rendering against real SQL | Passed, through a temporary harness | The accessibility scan (re-run 2026-12-13) drove 39 page states of the portal against a disposable SQL Server, using a temporary test host with a stand-in sign-in. The host is not in the repository. Several pages returned HTTP 500 (L10) |
| S8 | Outbound Correspondence wizard, step by step over HTTP | Failed at step 2 | `GET CreateGeneral` 200; `POST CreateGeneral` with valid data 302 to `CreateQuestions` (the null-safe fix works); `GET CreateQuestions` on first visit **500**; `POST CreateQuestions` sent directly 302 to `CreateResult`; `GET CreateResult` 200; `POST CreateResult` with all hidden fields 302 to `Details?CheckId=8` (saved). A duplicate CRM reference and unique identifier were rejected. Run on seeded test data with a stand-in sign-in; not a browser run |

What these runs did not prove:

- Real Microsoft Entra sign-in, and role-based access with real tokens.
- The primary function, completing a quality check. The Outbound Correspondence create wizard returns HTTP 500 at step 2 in the harness (see Findings). The Bank Account wizard was not exercised end to end.
- Email through Graph (disabled by default), the Data Protection key ring, Key Vault and Application Insights.

## Findings during validation

- The Outbound Correspondence wizard failed on submit at step 1 with HTTP 500: `UniqueIdentifierFull` and `CrmReferenceFull` (`Models/CheckTypes/OutboundCorrespondence.cs`) dereferenced null prefix navigations. That is fixed in the working tree (null-safe getters, two unit tests), and step 1 now redirects to step 2.
- Step 2 then fails: `GET /OutboundCorrespondence/CreateQuestions` returns 500 (`NullReferenceException`, `CreateQuestions.cshtml` line 37) because the action discards the result of `CreateListQuestions(...)` and passes a null model. It is recorded as L4 in [known-limitations.md](./known-limitations.md). Other failing pages are L10.

## Not run here

- The container image build (see above).
- Any call to real Microsoft Entra ID, Graph, Key Vault, Blob Storage, Azure SQL or Application Insights.
- The Bicep infrastructure and the Entra registration script.

These are carried to [integrations.md](./integrations.md) and [known-limitations.md](./known-limitations.md).

# Validation

What was run, with what result, and what was not.

## Environment

| Item | Value |
|---|---|
| Machine | Windows development machine |
| Tools | .NET SDK 11.0.101 building the `net10.0` target; Docker 29.10.1; git 2.56.1 |
| Database or other backing service | A disposable SQL Server 2022 container (`mcr.microsoft.com/mssql/server:2022-latest`) with SQL authentication, used for the SQL-backed session store below (now superseded by Azure Managed Redis). Microsoft Entra ID, Graph, Key Vault, Blob Storage and a live Redis server were not reachable (Docker Desktop's service would not start when the session store was migrated to Redis); placeholder configuration values were used |
| Source | Branch `02-cloud-readiness`; the delivered version is the commit at the tip of that branch |

## Build and unit tests (criteria 2 and 3)

| Check | Command | Result |
|---|---|---|
| Build | `dotnet build RPA.QualityPortal.sln -c Release` (in `RPA.QualityPortal`) | Succeeded: 0 errors, 0 warnings. A direct `Microsoft.Bcl.Cryptography` 10.0.16 reference in both projects overrides the vulnerable 10.0.2 (GHSA-jhxf-6qff-p2jg); `dotnet list package --include-transitive --vulnerable` reports none. Re-run 2026-12-14 with .NET SDK 11.0.101 after the session-store change below; still 0 errors, 0 warnings |
| Unit tests | `dotnet test RPA.QualityPortal.sln -c Release --no-build` | 438 total: 433 passed, 0 failed, 5 skipped (23 s). Includes two earlier tests in `OutboundCorrespondenceModelTest.cs` for the null-safe getters, plus 5 tests in `SessionStoreTests.cs` for the session store (now Azure Managed Redis-backed, see below) that self-skip without a reachable Redis server |
| Container image | `docker build --target production -t rpa-quality-checks:<version> --build-arg BUILD_VERSION=<version> --build-arg VCS_REF=$(git rev-parse HEAD) --build-arg BUILD_DATE=$(Get-Date -AsUTC -Format s)Z -f Dockerfile .` | **Not completed.** The build stopped at `dotnet restore` inside the container with NU1301 (SSL handshake failure reaching `api.nuget.org`). The Dockerfile maps the three build arguments to `org.opencontainers.image.version`, `revision` and `created`. The full image was not built |

Skipped tests: `SessionStoreTests.cs` (5 tests) self-skips with `Assert.Ignore` when the
`QUALITYPORTAL_TEST_REDIS_CONNECTION` environment variable naming a reachable Redis server is not set, so the suite
stays green without one; Docker Desktop's service would not start in this authoring session, so they were not run
against a real Redis server here, unlike the earlier SQL-backed version of this store, which was run against a real
SQL Server container (see the superseded section below).

## Session store: in-process cache replaced with Azure SQL Database (2026-12-14, superseded below)

`SessionStore.cs` previously held the in-progress check-wizard state in `IMemoryCache`, which is lost on restart and
not shared between Azure Container Apps replicas (L6). It now persists each session's key/value pairs as JSON rows in
a `dbo.SessionStore` table in the `QualityContext` Azure SQL Database (same connection string as the quality
database), with the table created automatically on first use and expired rows purged opportunistically.

**Defect found and fixed during validation:** the first version serialized values with
`JsonConvert.SerializeObject(value, settings)` under `TypeNameHandling.Auto`. A throwaway console check showed that,
at the root of `object`-typed `Get`/`Set` calls, `Auto` only embeds `$type` when the declared and actual types differ
— and the convenience overloads used leave the declared type unset, so it never did. The result: every complex value
(a `BankAccount`, a `List<QuestionAnswer>`, an array) came back from `Get` as a `Newtonsoft.Json.Linq.JObject` or
`JArray`, not its original CLR type, so any `Session[...] as T` cast anywhere in the application would silently return
null. The fix passes `typeof(object)` as the explicit declared type to both `SerializeObject` and `DeserializeObject`,
which makes `Auto` write and honour `$type` as intended. Verified empirically (see below) before and after the fix.

| Check | Command | Result |
|---|---|---|
| Round-trip behaviour, isolated from the app | Ad-hoc console program referencing `Newtonsoft.Json` 13.0.4, both before and after the fix | Before: a `List<int>`-bearing object and a `string[]` both deserialized as `JObject`/`JArray`. After (declared type `typeof(object)`): both deserialized back to their original CLR types, and `$type` is present in the JSON |
| Integration tests against a real SQL Server | `docker run ... mcr.microsoft.com/mssql/server:2022-latest`, then `dotnet test RPA.QualityPortal.sln -c Release --no-build --filter "FullyQualifiedName~SessionStoreTests"` with `QUALITYPORTAL_TEST_SESSION_CONNECTION` set | 5 total: 5 passed, 0 failed (8 s). Covers: a complex object (with a nested list) round-trips to its original CLR type and property values; a value set by one `SessionStore` instance is read back by a second instance for the same session (simulating a replica restart or a different replica); two different sessions do not see each other's values; `Clear()` removes the session's row so a later read returns null; setting a key to null removes only that key, leaving others intact |
| Same filter, no database configured | `dotnet test ... --filter "FullyQualifiedName~SessionStoreTests"` with the environment variable unset | 5 total: 5 skipped, 0 failed — confirms the tests do not break a build/CI run without Docker or a reachable SQL Server |

## Session store: Azure SQL Database replaced with Azure Managed Redis (TD04) (2026-12-18)

The SQL-backed session store above was an interim fix for L6; it was not the agreed HLD design. The HLD design for
TD04 (Workflow Session State) is Azure Managed Redis, so `SessionStore.cs` was changed again to persist each
session's key/value pairs as one JSON blob in Azure Managed Redis via `IDistributedCache`
(`Microsoft.Extensions.Caching.StackExchangeRedis`), with a sliding 480-minute expiration (matching the previous
session timeout) instead of SQL rows with a manual purge pass. Production authenticates to Azure Managed Redis with a
user-assigned managed identity (`Microsoft.Azure.StackExchangeRedis`'s `ConfigureForAzureWithTokenCredentialAsync`),
never a key or connection string; a local/offline `Redis:ConnectionString` override exists for development and tests
only. A new `RedisReadinessHealthCheck` pings the cache for the `ready` health check tag, mirroring the existing SQL
readiness checks.

The explicit declared-type fix for `TypeNameHandling.Auto` described above was retained (still required: `Get`/`Set`
are still declared as `object`, now over a `Dictionary<string, object>` serialized as a whole rather than one SQL row
per key).

| Check | Command | Result |
|---|---|---|
| Full existing suite, including the config-validation tests the Redis settings now participate in | `dotnet test RPA.QualityPortal.sln -c Release --no-build` | 438 total: 433 passed, 0 failed, 5 skipped. The 5 `SessionStoreTests.cs` skip without `QUALITYPORTAL_TEST_REDIS_CONNECTION`; no other test regressed |
| `SessionStoreTests.cs` behaviour, against the same `IDistributedCache` contract `RedisCache` implements | `dotnet test ... --filter "FullyQualifiedName~SessionStoreTests"` with the cache temporarily pointed at `MemoryDistributedCache` (`Microsoft.Extensions.Caching.Distributed`) instead of Redis, because Docker Desktop's service would not start in this authoring session (`Start-Service` failed; no local Redis or Azure Managed Redis was reachable here) | 5 total: 5 passed, 0 failed (222 ms). Same coverage as the SQL-backed version above: complex-object round-trip, cross-instance persistence (same cache key, a different `SessionStore` instance), session isolation, `Clear`, and null-`Set` removal. The test file itself still targets a real Redis server (`QUALITYPORTAL_TEST_REDIS_CONNECTION`); this run used the in-memory substitute only to verify the logic once, then the file was reverted to the Redis-only version before commit |

**Not verified here:** a live Azure Managed Redis instance, its managed-identity authentication path
(`ConfigureForAzureWithTokenCredentialAsync`), and the `RedisReadinessHealthCheck` against a real cache. See
[known-limitations.md](./known-limitations.md) L6 and [integrations.md](./integrations.md).

Not run here: a real Azure Container Apps replica restart or rolling update against this store (see
[integrations.md](./integrations.md)).

## Infrastructure: Azure Managed Redis provisioning (2026-12-19)

`infra/main.bicep` now provisions the Azure Managed Redis cache for TD04 using the Azure Verified Module
`br/public:avm/res/cache/redis-enterprise:0.6.0`: public network access disabled, a private endpoint (DNS zone
`privatelink.redis.azure.net`, matching [the Microsoft reference](https://learn.microsoft.com/azure/private-link/private-endpoint-dns)),
access keys disabled, and a Microsoft Entra access-policy assignment granting the runtime managed identity the
`default` access policy on the single `default` database (not an Azure RBAC role - Redis Enterprise/Azure Managed
Redis data-plane access uses its own access-policy mechanism). The SKU (`redisSkuName`) and high-availability setting
(`redisHighAvailability`) are new top-level parameters with **no default**, per this template's existing policy that
every entry-point parameter must be explicit; `main.parameters.example.json` carries `null` placeholders like every
other parameter, and `infra/README.md` documents `Balanced_B0` (the smallest, lowest-cost Balanced tier) as the
recommended minimum-viable starting point, since the exact throughput/CPU/RAM requirement was not known at authoring
time. `infra/app.bicep` reads the deployed cache as an existing resource (by the same naming convention as the
existing Key Vault/storage/registry lookups) and sets `Redis__HostName`, `Redis__Port` and
`Redis__ManagedIdentityClientId` - no new `app.bicep` parameters were needed.

| Check | Command | Result |
|---|---|---|
| Both entry points still compile and pass the existing structural/business-rule checks | `pwsh -File infra/Test-Templates.ps1 -BicepPath <path to a standalone bicep.exe>` (Azure CLI's own `az bicep` could not be used here - an unrelated extension-metadata permission error blocked every `az` subcommand; `C:\Users\<user>\.azure\bin\bicep.exe` from a prior `az bicep install` worked directly) | Both Bicep entry points compiled; the 19 network/cross-field scenarios, private-key bootstrap staging and no-credential-output checks all passed unchanged. One check failed, but it is a **pre-existing issue, not introduced here**: `app.bicep`'s `mailEnabled` and `mailSenderMailbox` parameters already had default values before this change (confirmed by inspecting the compiled ARM JSON directly), which the entry-point-parameter-defaults check rejects. Verified by temporarily relaxing only that one assertion in a working copy of the script (never committed) - every other check, including the ones for the two new Redis parameters, passed; the script was reverted to its original content afterwards |
| `az bicep build` as a cross-check of the standalone `bicep.exe` result | Not available in this environment (see the `az bicep version` permission error above) | Not run; the standalone `bicep.exe` compilation above is the only compiler check performed |

**Not verified here:** a live deployment of any kind (consistent with the rest of `infra/` - see
[known-limitations.md](./known-limitations.md) L7); an `az deployment group what-if`; quota, policy, cost or regional
SKU-availability checks for the Redis SKU/capacity combination; and the private endpoint/DNS resolution path end to
end.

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

# Handover package: RPA Quality Check Portal

This folder is the evidence for the agreed Definition of Done (DoD). The DoD is scoped ("where technically feasible",
"available", "preliminary"), and each status is measured against its wording. What is beyond the development
environment, or belongs to a downstream team, is listed as an open item rather than left out.

Status values: `Met`, `Met, with open items`, `Not met`.

| # | Criterion | Status | Evidence and notes | Open items |
|---|---|---|---|---|
| 1 | Code modernization | Met | Repository `DEFRA/rpa-quality-checks`, branch `02-cloud-readiness`. ASP.NET Core MVC portal on .NET 10 with Microsoft Entra OpenID Connect sign-in, EF Core 10 on Azure SQL, Key Vault configuration, a shared Data Protection key ring, an Azure SQL Database-backed session store (`SessionStore.cs`, see below), email through Microsoft Graph, Bicep infrastructure in [infra](../../infra/README.md) and a Defra-standard multi-stage Dockerfile. Run and configure guide: [README](../../README.md). Assessment record: [assessment report](../Report_20261006112031.md). | None |
| 2 | Build validation | Met, with open items | Release build of `RPA.QualityPortal.sln` succeeded with 0 errors and 0 warnings (the NU1903 advisory was fixed with a direct `Microsoft.Bcl.Cryptography` 10.0.16 reference). The container image build could not be completed in the development environment because the container could not reach the NuGet feed. See [validation.md](./validation.md). The DoD says "compiles and builds successfully"; the code compiles and builds, the image build is open. | Image build (L1) |
| 3 | Unit testing | Met | 430 tests: 430 passed, 0 failed, 0 skipped (425 existing plus 5 new integration tests for the Azure SQL-backed session store, run against a real SQL Server container). See [validation.md](./validation.md). | None |
| 4 | Functional validation | Not met | Seven smoke tests ran against the real application and a real SQL Server (S1 to S7) and passed, covering start-up, database migration, health checks and anonymous pages. The application's primary function, completing a quality check, was **not** shown to work: the step 1 HTTP 500 in the Outbound Correspondence create wizard is fixed (null-safe getters, with unit tests), but step 2 (`CreateQuestions`) still returns HTTP 500 on first load, so a user cannot complete the wizard (L4). Other pages also failed on a thinly seeded host (L10), and the Bank Account wizard and real sign-in were not exercised end to end (L3). The DoD requires the agreed critical functionality to be validated; it is not. See [validation.md](./validation.md). | Wizard step 2 defect (L4); other failing pages (L10); sign-in and Bank flow unproven (L3) |
| 5 | System validation | Met | The application was started in the Development environment from the Release build, applied its EF Core migration to a real SQL Server (28 tables) and answered requests. DoD qualifier relied on: "within the available development environment" and "preliminary". See [validation.md](./validation.md). | None |
| 6 | Dependencies and integrations | Met, with open items | Eight dependencies are documented in [integrations.md](./integrations.md). Entra ID, Azure SQL, Key Vault, Blob Storage, Graph mail and Application Insights need a downstream environment. The wizard session store was verified against a real SQL Server container (see below). DoD qualifier relied on: "Integrations requiring downstream environments or third-party systems are documented for Atos testing". | Downstream tests in [integrations.md](./integrations.md) |
| 7 | Accessibility | Met, with open items | WCAG 2.2 AA assessment (re-run on 2026-12-13) of 39 page states, delivered in [docs/accessibility](../accessibility/README.md): does not conform, 36 of 55 criteria met (65%). The percentage is a progress measure; conformance is all or nothing. Known gaps are the 10 failing criteria and 9 not tested. Independent testing remains with Defra and Atos (DoD wording). | 10 failing criteria and 9 not tested (L5); independent accessibility testing |
| 8 | Defect handling | Met, with open items | See [known-limitations.md](./known-limitations.md). The in-memory wizard session (L6) is now fixed and closed. | Items L1, L3, L4, L5, L7, L8, L9, L10 in known-limitations.md |
| 9 | Handover package | Met | This folder, plus the [README](../../README.md), the [assessment report](../Report_20261006112031.md), the [infrastructure guide](../../infra/README.md) and the [accessibility summary](../accessibility/README.md). | None |
| 10 | Version identification | Met | The delivered code is the commit at the tip of branch `02-cloud-readiness`; its SHA is given in the handover message. The build command that stamps the commit into the image labels is in [validation.md](./validation.md). | None |

## How to read this package

1. Start with this table, then [validation.md](./validation.md) for what was run.
2. Use [integrations.md](./integrations.md) as the test list for downstream environments.
3. Use [known-limitations.md](./known-limitations.md) for what is open and who owns it.

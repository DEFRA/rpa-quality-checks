# Accessibility assessment summary

**Application:** RPA Quality Check Portal (`rpa-quality-checks`)
**Standard and level:** WCAG 2.2 Level AA
**Assessed:** 2026-12-13

## Result

**Does not conform to WCAG 2.2 Level AA.** 10 success criteria fail in the areas the team controls.

| Measure | Value |
|---|---|
| Criteria at Level A and AA | 55 |
| Pass | 24 |
| Fail | 10 |
| Not applicable | 12 |
| Not tested | 9 |
| Criteria met (pass plus not applicable) | 36 of 55 (65%) |

The percentage is a progress measure. WCAG conformance is all or nothing: one failing criterion means the application
does not conform.

## Failing criteria

1.1.1 Non-text Content, 1.3.1 Info and Relationships, 1.4.3 Contrast (Minimum), 1.4.10 Reflow, 1.4.11 Non-text
Contrast, 2.4.1 Bypass Blocks, 2.4.2 Page Titled, 3.3.2 Labels or Instructions, 4.1.2 Name, Role, Value and 4.1.3
Status Messages. Each has an issue with the affected pages and a concrete fix in the report.

## Scope and limits

- 39 page states were scanned in a browser (Microsoft Edge 159, axe-core 4.14.1), plus keyboard, focus, reflow, zoom and text-spacing checks.
- The scan ran against a temporary test host and a disposable SQL Server, because real Microsoft Entra sign-in cannot
  be used in the development environment. The host is not part of the repository.
- Outbound Correspondence create wizard, re-checked on 2026-12-13 after the null-safe getter fix: step 1 submit
  (`POST CreateGeneral`) no longer returns HTTP 500 and redirects to `CreateQuestions`. Step 2 is still broken:
  `GET CreateQuestions` returns HTTP 500 on first visit (the controller discards the result of `CreateListQuestions`
  and returns a null model; `CreateQuestions.cshtml` line 37). Steps 2 and 3 therefore cannot be scanned as a user
  sees them. Posting step 2 directly reached `CreateResult` (200) and the final save redirected to `Details`.
- `/Error` still returns HTTP 500 (`_Layout.cshtml` line 29, `ViewBag.CheckType`), and several re-check, MI and export
  pages failed on the seed data; see `scope.excluded` in wcag-assessment.json.
- Microsoft Entra sign-in is hosted by Microsoft and is outside the team's control. It was marked not tested.
- No screen-reader or voice-control testing was performed. Independent accessibility testing remains with Defra and
  Atos.
- 9 criteria are marked not tested because they need judgement on live content or assistive technology: 1.3.3, 1.4.1,
  1.4.5, 2.2.1, 2.4.4, 2.4.5, 2.4.6, 3.3.3 and 3.3.7.

## Files

- [wcag-2.2-report.html](./wcag-2.2-report.html): the report with issues and fixes
- [wcag-2.2-summary.json](./wcag-2.2-summary.json): the counts above in machine-readable form
- [wcag-assessment.json](./wcag-assessment.json): the verdict and evidence for every criterion
- [wcag-scan-results.json](./wcag-scan-results.json): raw scan results
- [wcag-scan.config.json](../../tests/Accessibility/wcag-scan.config.json): the scan configuration (the sample of pages and states)

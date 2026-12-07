# Executable acceptance · CHRS 0.6

## Decisions and evidence

Agree observable outcomes before implementation. Prefer preventing a recurring error through an appropriate API/boundary, then deterministic lint/type/test checks, then runtime verification; keep judgment in root review. Add regression checks for demonstrated recurring defects when useful. A check should discriminate a broken result from a correct one; avoid assertions that merely mirror the implementation. Do not weaken tests or change criteria to obtain PASS. A legitimate scope/criteria change needs a new reviewed proposal and, in CONFIRM, renewed approval; never silently edit a bound contract or reset a continuing task's budget.

Use the smallest useful checks. Ordinary answers need no contract or project initialization. A small reversible edit may use an existing command or direct inspection and concise final evidence without creating CHRS records. When recording an engineering PASS or delegating writes, use a contract. Preserve the zero-helper option: the runner is ordinary local tooling, with no model calls, new dependencies or API connection.

## Contract

Keep the contract in the authorized project, for example `.chrs/acceptance/fix.json`. Use Python 3.11+ and actual executable paths available in that environment. This example assumes an existing `npm` project; on Windows use the actual executable wrapper, such as `node.exe` plus a verified npm CLI path, or an explicitly authorized PowerShell command. There is no implicit shell.

```json
{
  "schema_version": "0.6",
  "tracked_paths": ["src", "tests", "package.json", "package-lock.json"],
  "criteria": [
    {"id": "behavior", "description": "The reported failure is reproduced by a regression check and the corrected behavior passes.", "check_ids": ["regression"]}
  ],
  "checks": [
    {"id": "regression", "purpose": "Exercise the reported failure and relevant boundary behavior", "argv": ["/actual/path/to/npm", "test", "--", "--runInBand"], "cwd": ".", "timeout_seconds": 120}
  ]
}
```

All listed checks are required and must exit 0. Negative tests should assert the expected failure internally and exit 0 when that assertion succeeds. Every criterion maps to checks; every check maps to a criterion. This mapping cannot prove semantic coverage: root must inspect it. Up to 20 checks, timeout 1–300 seconds each. Select only relevant checks; this ceiling is not a target.

`tracked_paths` are explicit relative files/directories, including relevant source, tests, configuration and dependency lockfiles. They must cover the declared write scope. Use forward slashes, no wildcards, parent traversal, symlinks or junctions. Missing paths are tracked too, detecting later creation. Directories include their descendants except `.chrs`/`.git`; avoid selecting a huge dependency tree. Relevant test files should live outside `.chrs`, so changing them invalidates evidence. Generated output belongs outside tracked inputs; checks that modify tracked files fail the stability gate and require rerunning after changes settle. Track newly generated deliverables once stable. External state/toolchain changes are not automatically fingerprinted; root decides when evidence must be refreshed.

## Delegated engineering

1. Pass `-AcceptanceContractPath <project contract>` with the existing `propose` arguments. The validated contract is embedded in the proposal and approval digest. New file-writing proposals cannot omit it. Read-only analyses can retain narrative verification, explicitly labeled unstructured.
2. Follow existing preview, AUTO/CONFIRM, begin and native dispatch. The contract grants no execution permissions and does not approve new commands or charges. Executors must respect it and may return focused check evidence; root owns acceptance.
3. Run `chrs.ps1 verify -Root <project> -BatchId <id>` after implementation. It runs the bound commands with the current permissions and returns an immutable-by-convention report path. Failure throws with the saved report path. It never starts a model. Use only scoped commands already authorized by the task; this runner does not classify hazardous commands or isolate their side effects.
4. Inspect the actual logs, diff, original criteria and user-visible behavior. Then use existing review arguments plus `-CheckReportPath <report>` for PASS. REWORK, ESCALATE and BLOCKED remain available without a passing report. Retries need a report for the new attempt. Root takeover uses the same gate.

Reports live in `.chrs/checks/<task>/<attempt>/<unique run>/`. They contain command arguments, exit statuses, timeout/errors, duration, stdout/stderr file hashes, contract digest, project/task/attempt and tracked input fingerprints. Commands run with `shell=False`, closed stdin and per-check timeouts; timeout stops the launched process tree. Keep commands local, scoped and free of secrets. Raw logs can contain project data; do not publish them without authorization.

PASS requires every expected result, zero exits, no timeout/error, intact raw logs and unchanged tracked inputs before/after execution and at review time. Recording a string such as “all tests passed” is insufficient for a contracted PASS. These checks detect accidental missing/stale/failed evidence, not malicious rewriting of local reports. They are controller checks, not platform-level interception.

## Direct engineering

Use the runner directly with no helpers:

```powershell
& <python> -B <skill>/runtime/acceptance.py run --root <project> --contract <contract> --task-id fix --attempt 1
```

When a persistent record is useful, initialize the authorized project as usual and call `record-direct` with its existing arguments plus `-AcceptanceContractPath <contract> -CheckReportPath <report>`. A writing PASS requires these fields; `independent_review=false` remains explicit. Executable tool evidence does not imply a second model reviewed the result. A direct contract should be settled before implementation; this direct runner does not authenticate that timing.

## Runtime acceptance and proportionality

Choose runtime checks based on the actual change: installation and persistence need discovery plus relaunch/restart verification; UI needs the relevant interaction and failure/recovery state, with screenshots/video when useful. A screenshot of one success state or an installation-only doctor result does not cover all behavior. Mark checks unavailable in the host as untested; do not claim full completion. Use property/state-machine checks for important invariants when complexity justifies them; formal proofs are optional, not required for routine work.

Keep approval, quota and ownership invariants under regression tests. Preserve historical evidence. Old proposals remain readable and their reviews are labeled `legacy_or_readonly_unstructured`; their narrative fields are not retroactively upgraded to executable evidence. This release adds no auto-merge, publishing, account billing changes or model budget increases.

## Source and adaptation

Adapted from Lauren Tan, [All Code Is Slop (Except Mine), AI Engineer CODE 2026, November 11](https://ai.engineer/code/2026/talks/lauren-tan): invest in code design and executable constraints, verify runtime behavior, and improve verification before expanding automation. This is a CHRS adaptation, not an implementation supplied or endorsed by the speaker. Her team's reported PR/revert figures are not a CHRS benchmark or proof of savings. Project-specific choices about React hooks or comments are not universal CHRS rules.

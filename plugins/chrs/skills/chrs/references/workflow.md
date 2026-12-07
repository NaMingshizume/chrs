# Project workflow and controls

State root precedence: `-Root`, `CHRS_ROOT`, current authorized project. No hardcoded username or desktop directory. Plugin files are read-only runtime material. `show` without state returns defaults and initialized=false without writes; direct tasks need no initialization. `init` creates `chrs.json` and a marked `AGENTS.md` section, preserving existing state and Codex TOML.

```powershell
.\runtime\chrs.ps1 show
.\runtime\chrs.ps1 init -Root C:\authorized-project
.\runtime\chrs.ps1 set-strategy -Strategy adaptive -Root C:\authorized-project
.\runtime\chrs.ps1 set-strategy -Strategy direct -Root C:\authorized-project
.\runtime\chrs.ps1 set-luna-count -Count 0 -Root C:\authorized-project
.\runtime\chrs.ps1 set-mode -Mode CONFIRM -Root C:\authorized-project
.\runtime\chrs.ps1 set-limits -MaxHelperCalls 6 -MaxReworks 2 -WarnAfterMinutes 30 -Root C:\authorized-project
.\runtime\chrs.ps1 set-reasoning -RootEffort medium -LunaEffort high -Root C:\authorized-project
```

Defaults for new projects: adaptive, zero initial candidate, concurrency ceiling 3, Sol/high, Luna/high, Terra/high, AUTO, 6 helper dispatch slots per batch including retries, at most 2 reworks, 30-minute warning. These are tunable workflow defaults, not measured performance optima. Schema 0.1 state migrates missing limits in memory; setters persist them. Invalid values fail before writes. Sol remains the root role; its model is configurable. Helper model and effort are configurable; see [settings](settings.md). Existing projects retain their current values.

Settings changes do not silently rewrite project model/sandbox configuration. `export-config` is an explicit export of CHRS defaults; it may change the named model, approval and sandbox keys in project `.codex/config.toml`. Existing unrelated keys are retained. Current sessions do not automatically adopt those values. This command never edits global Codex configuration.

For one or more helpers: `propose` with unique BatchId, Task, UserScope, Scope, FilesToWrite (relative paths or none), AgentCount, AgentTasks (one per helper), ExpectedOutputs, Verification, Budget, Tools, ExtraCost and PermissionRequirements. Budget text explains the task-specific limit; structured limits in chrs.json also apply. Give per-helper file ownership in the proposal tasks. `preview` exposes the proposal; `approve` requires real human input; `begin` records readiness only and never spawns an agent. A changed proposal digest invalidates approval. CONFIRM proposals cannot bypass approval by switching the current mode to AUTO. Fresh approval is required for rework.

Before dispatch, read current state and proposal. `begin` rejects direct mode, zero ceiling, exhausted retry or slot limits. Models and efforts come from the validated batch snapshot, including explicit per-batch overrides; editing defaults does not rewrite an existing proposal. The bound is agent_count multiplied by attempt; it conservatively reserves a full batch for each retry. It is not a count of observed calls. For focused retry of one helper, record the connection to the original task and remaining overall budget; do not reset budgets by creating fresh IDs. After begin, `dispatch-plan` returns explicit native spawn arguments with model, reasoning_effort and fork_turns=none, without starting any model. Actual dispatch uses native tools only.

`review` accepts PASS/REWORK/ESCALATE/BLOCKED with Reviewer and ReviewNotes; it checks rework ceilings and warns on elapsed time. The script does not identify a human, stop running models or enforce account quotas. For bound acceptance contracts, it executes configured checks and validates local reports, logs and tracked artifact hashes; root still judges coverage and intent. The root must check actual evidence before recording outcomes. Early escalation is allowed.

For zero helpers, use a short final delivery or `record-direct` with BatchId, Task, Scope, FilesToWrite, Verification, Disposition, ReviewNotes, Reviewer. Records state independent_review=false and configured model separately from unverified actual model. Add metadata evidence using `inspect.py evidence` when required. Generated records must stay in the authorized project; never in plugin cache.

## 0.2.1 maintenance corrections

`set-limits` changes only explicitly supplied limits; omitted settings retain their values. Calling it with no limits fails without writes.

A REWORK that cannot be dispatched (for example, budget exhausted) can be reviewed as ESCALATE or BLOCKED without another helper call. ESCALATE is an active root takeover, not completed delivery: it remains pending. After actual root correction and verification, use `review -Disposition PASS -Verification "actual checks and results" -ReviewNotes "review conclusion" -Reviewer "Sol root"` with the same BatchId. BLOCKED remains available when takeover cannot complete. Root takeover cannot re-enter helper retries. Review history preserves both the earlier defect/escalation and final outcome, with phase and supplied verification evidence. These local evidence fields do not authenticate reviewer identity or execute tests automatically.

0.4.0 新委派批次须明确 WorkMode 及五项拆分依据，PASS 须有 Verification 和 IndependentEvidence；旧批次摘要格式兼容。模式 C 的工人快照支持不同角色模型，完整规则见 three-modes.md。

## 0.6.0 executable acceptance

New write proposals require `-AcceptanceContractPath`, validated for scope coverage and included in the approval digest. Use `verify -BatchId <id>` after implementation, then `review -Disposition PASS -CheckReportPath <report>` alongside Verification, IndependentEvidence and root ReviewNotes. Check reports bind contract, project, batch and retry attempt. Root takeover uses the same checks. Read-only and pre-0.6 proposals retain their narrative path, labeled unstructured. `record-direct` writing PASS also requires the contract and report, with no model invocation. See [acceptance](acceptance.md) for the runner, schema, direct flow, limits and source attribution.

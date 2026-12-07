[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('show', 'set-mode', 'set-luna-count', 'set-reasoning', 'propose', 'preview', 'approve', 'begin', 'review', 'record-direct', 'init', 'set-limits', 'set-strategy', 'export-config', 'set-settings', 'dispatch-plan', 'route', 'revise-route', 'record-run', 'verify')]
    [string] $Action = 'show',

    # State is project-local. Precedence: -Root, CHRS_ROOT, current directory.
    [string] $Root = $(if ($env:CHRS_ROOT) { $env:CHRS_ROOT } else { (Get-Location).Path }),
    [ValidateSet('AUTO', 'CONFIRM')]
    [string] $Mode,
    [int] $Count,
    [ValidateSet('low', 'medium', 'high', 'xhigh', 'max', 'ultra')]
    [string] $RootEffort,
    [ValidateSet('low', 'medium', 'high', 'xhigh', 'max', 'ultra')]
    [string] $LunaEffort,
    [Alias('HelperModel')][string] $Model,
    [Alias('HelperEffort')][ValidateSet('low','medium','high','xhigh','max','ultra')][string] $Effort,
    [ValidateSet('AUTO','A','B','C')][string] $WorkMode,
    [string] $RoutePlanPath,
    [string] $PythonExecutable,
    [string] $AcceptanceContractPath,
    [string] $CheckReportPath,
    [Nullable[bool]] $SmartRouting,
    [string[]] $ModelAllowlist,
    [string[]] $ModelDenylist,
    [ValidateSet('redo','reuse')][string] $TakeoverMode = 'reuse',
    [string] $WorkerId,
    [string] $SessionFile,
    [string] $TurnId,
    [string] $ParentSessionId = $env:CODEX_THREAD_ID,
    [string] $RootModel,
    [string] $TerraModel,
    [ValidateSet('low','medium','high','xhigh','max','ultra')][string] $TerraEffort,
    [string] $IndependentTask,
    [string] $TaskInputs,
    [string] $Deliverables,
    [string] $AcceptanceCriteria,
    [string] $Benefit,
    [switch] $NeedIndependentReview,
    [string] $IndependentEvidence,
    [string] $BatchId,
    [string] $Task,
    [string] $Scope,
    [string] $ExpectedOutputs,
    [string] $Verification,
    [string] $Budget,
    [string] $Tools,
    [int] $AgentCount,
    [string] $UserScope,
    [string[]] $FilesToWrite,
    [string[]] $AgentTasks,
    [string] $ExtraCost,
    [string] $PermissionRequirements,
    [string] $ApprovedBy,
    [ValidateSet('PASS', 'REWORK', 'ESCALATE', 'BLOCKED')]
    [string] $Disposition,
    [string] $ReviewNotes,
    [string] $Reviewer,
    [ValidateSet('adaptive','direct')][string] $Strategy,
    [int] $MaxHelperCalls = 6,
    [int] $MaxReworks = 2,
    [int] $WarnAfterMinutes = 30
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Test-ModelId([string] $Id) {
    if ([string]::IsNullOrWhiteSpace($Id) -or $Id -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$') { throw 'Model must be a nonempty model identifier without spaces, quotes or control characters.' }
}

function Write-AtomicText([string] $Path, [string] $Text) {
    $parent = Split-Path -Parent $Path
    [void](New-Item -ItemType Directory -Force -Path $parent)
    $tempPath = Join-Path $parent ('.' + [IO.Path]::GetFileName($Path) + '.' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        [IO.File]::WriteAllText($tempPath, $Text, [Text.UTF8Encoding]::new($false))
        Move-Item -LiteralPath $tempPath -Destination $Path -Force
    }
    finally {
        if (Test-Path -LiteralPath $tempPath) { Remove-Item -LiteralPath $tempPath -Force }
    }
}

function Write-AtomicJson([string] $Path, $Value) {
    Write-AtomicText $Path (($Value | ConvertTo-Json -Depth 12) + [Environment]::NewLine)
}

function Set-TomlValue([string] $Text, [string] $Section, [string] $Key, [string] $TomlValue) {
    $lines = [Collections.Generic.List[string]]::new()
    foreach ($line in ($Text -split "`r?`n")) { $lines.Add($line) }
    if ($lines.Count -gt 0 -and $lines[$lines.Count - 1] -eq '') { $lines.RemoveAt($lines.Count - 1) }

    $sectionName = $Section
    $sectionStart = -1
    $sectionEnd = $lines.Count
    if ($sectionName -eq '') {
        $sectionStart = -1
        for ($i = 0; $i -lt $lines.Count; $i++) {
            if ($lines[$i] -match '^\s*\[') { $sectionEnd = $i; break }
        }
    }
    else {
        for ($i = 0; $i -lt $lines.Count; $i++) {
            if ($lines[$i] -match ('^\s*\[' + [regex]::Escape($sectionName) + '\]\s*(?:#.*)?$')) {
                $sectionStart = $i
                $sectionEnd = $lines.Count
                for ($j = $i + 1; $j -lt $lines.Count; $j++) {
                    if ($lines[$j] -match '^\s*\[') { $sectionEnd = $j; break }
                }
                break
            }
        }
    }

    $found = $false
    $from = if ($sectionName -eq '') { 0 } else { $sectionStart + 1 }
    if ($sectionName -ne '' -and $sectionStart -lt 0) {
        $lines.Add('')
        $lines.Add('[' + $sectionName + ']')
        $sectionStart = $lines.Count - 1
        $sectionEnd = $lines.Count
        $from = $sectionStart + 1
    }
    $to = if ($sectionName -eq '') { $sectionEnd } else { $sectionEnd }
    for ($i = $from; $i -lt $to; $i++) {
        if ($lines[$i] -match ('^\s*' + [regex]::Escape($Key) + '\s*=')) {
            $lines[$i] = "$Key = $TomlValue"
            $found = $true
            break
        }
    }
    if (-not $found) {
        if ($sectionName -eq '') { $lines.Insert($sectionEnd, "$Key = $TomlValue") }
        else { $lines.Insert($sectionEnd, "$Key = $TomlValue") }
    }
    return ($lines -join [Environment]::NewLine) + [Environment]::NewLine
}

function Sync-Policy($State) {
    $agentsPath = Join-Path $script:RootPath 'AGENTS.md'
    $start = '<!-- CHRS_POLICY_START -->'
    $end = '<!-- CHRS_POLICY_END -->'
    $count = [int]$State.max_luna_agents
    $policy = @"
$start
<!-- Generated by scripts/chrs.ps1; edit settings with that script. -->
Mode: $($State.mode); collaboration mode: $($State.work_mode); Terra reviewer: $($State.terra_model)/$($State.terra_reasoning_effort)

Choose 0 helpers by default. Delegate only when a scoped task benefits after handoff and review costs; parallelize only independent file ownership. Ceiling: $count; strategy: $($State.delegation_strategy). Helper model/effort: ``$($State.luna_model)/$($State.luna_reasoning_effort)``. Root owns acceptance; 0 helpers means direct implementation plus self-review, not independent review. Maximum reworks: $($State.max_reworks); helper dispatch slots per batch including retries: $($State.max_helper_calls). CONFIRM requires direct human approval before each real helper batch. These are workflow checks, not platform permissions or account quota enforcement. Follow the installed CHRS skill for evidence and handoff rules.

$end
"@
    $existing = if (Test-Path -LiteralPath $agentsPath) { [IO.File]::ReadAllText($agentsPath) } else { "# CHRS v0.1 workspace policy`r`n`r`nRead the generated policy below before each delegated batch. The control script keeps it synchronized with ``chrs.json`` and Codex configuration.`r`n" }
    $pattern = '(?s)<!-- CHRS_POLICY_START -->.*?<!-- CHRS_POLICY_END -->'
    if ($existing -match $pattern) { $updated = [regex]::Replace($existing, $pattern, [System.Text.RegularExpressions.MatchEvaluator]{ param($m) $policy.TrimEnd() }) }
    else { $updated = $existing.TrimEnd() + "`r`n`r`n" + $policy.TrimEnd() + "`r`n" }
    Write-AtomicText $agentsPath $updated
}

function Sync-Config($State) {
    $configPath = Join-Path $script:RootPath '.codex/config.toml'
    $agentPath = Join-Path $script:RootPath '.codex/agents/luna.toml'
    if (-not (Test-Path -LiteralPath $configPath)) { throw "Missing project config: $configPath" }
    if (-not (Test-Path -LiteralPath $agentPath)) { throw "Missing Luna profile: $agentPath" }
    $config = [IO.File]::ReadAllText($configPath)
    $config = Set-TomlValue $config '' 'model' ('"' + $State.root_model + '"')
    $config = Set-TomlValue $config '' 'model_reasoning_effort' ('"' + $State.root_reasoning_effort + '"')
    $config = Set-TomlValue $config '' 'approval_policy' '"on-request"'
    $config = Set-TomlValue $config '' 'sandbox_mode' '"workspace-write"'
    $config = Set-TomlValue $config 'agents' 'enabled' $(if ($State.delegation_strategy -eq 'direct' -or $State.work_mode -eq 'A' -or $State.max_luna_agents -eq 0) { 'false' } else { 'true' })
    $config = Set-TomlValue $config 'agents' 'max_concurrent_threads_per_session' ([string][Math]::Max(1, [int]$State.max_luna_agents))
    $config = Set-TomlValue $config 'agents' 'default_subagent_model' ('"' + $State.luna_model + '"')
    $config = Set-TomlValue $config 'agents' 'default_subagent_reasoning_effort' ('"' + $State.luna_reasoning_effort + '"')
    Write-AtomicText $configPath $config

    $agent = [IO.File]::ReadAllText($agentPath)
    $agent = Set-TomlValue $agent '' 'model' ('"' + $State.luna_model + '"')
    $agent = Set-TomlValue $agent '' 'model_reasoning_effort' ('"' + $State.luna_reasoning_effort + '"')
    Write-AtomicText $agentPath $agent
    $terraPath=Join-Path $script:RootPath '.codex/agents/terra.toml'
    $terra=if(Test-Path -LiteralPath $terraPath){[IO.File]::ReadAllText($terraPath)}else{[IO.File]::ReadAllText((Join-Path $PSScriptRoot 'templates/terra.toml'))}
    $terra=Set-TomlValue $terra '' 'model' ('"'+$State.terra_model+'"')
    $terra=Set-TomlValue $terra '' 'model_reasoning_effort' ('"'+$State.terra_reasoning_effort+'"')
    Write-AtomicText $terraPath $terra
}

function Save-State($State, [switch] $SyncSettings) {
    $statePath = Join-Path $script:RootPath 'chrs.json'
    if ($SyncSettings) { Sync-Config $State }
    Write-AtomicJson $statePath $State
    Sync-Policy $State
}

function Read-State {
    $statePath = Join-Path $script:RootPath 'chrs.json'
    if (-not (Test-Path -LiteralPath $statePath)) { throw "Missing control state: $statePath" }
    $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
    if ($state.schema_version -ne '0.1') { throw 'Unsupported chrs.json schema_version.' }
    if ($state.mode -notin @('AUTO', 'CONFIRM')) { throw 'Invalid mode stored in chrs.json.' }
    Test-ModelId $state.root_model
    foreach ($entry in @(@('smart_routing',$true),@('model_allowlist',@()),@('model_denylist',@()),@('work_mode','AUTO'),@('terra_model','gpt-6.1-terra'),@('terra_reasoning_effort','high'))) {
        if (-not $state.PSObject.Properties[$entry[0]]) { $state | Add-Member -NotePropertyName $entry[0] -NotePropertyValue $entry[1] }
    }
    if ($state.smart_routing -isnot [bool]){throw 'smart_routing must be boolean.'}
    foreach($key in @('model_allowlist','model_denylist')){if($null -eq $state.$key){$state.$key=@()};foreach($id in @($state.$key)){Test-ModelId $id}}
    if ($state.work_mode -cnotin @('AUTO','A','B','C')) { throw 'Invalid work_mode.' }
    Test-ModelId $state.terra_model
    if ($state.terra_reasoning_effort -cnotin @('low','medium','high','xhigh','max','ultra')) { throw 'Invalid Terra effort.' }
    Test-ModelId $state.luna_model
    if ($state.root_reasoning_effort -cnotin @('low', 'medium', 'high', 'xhigh', 'max', 'ultra')) { throw 'Invalid root_reasoning_effort in chrs.json.' }
    if ($state.luna_reasoning_effort -cnotin @('low', 'medium', 'high', 'xhigh', 'max', 'ultra')) { throw 'Invalid luna_reasoning_effort in chrs.json.' }
    if ($state.approval_policy -cne 'on-request') { throw 'Invalid approval_policy in chrs.json; v0.1 requires on-request.' }
    if ($state.sandbox_mode -cne 'workspace-write') { throw 'Invalid sandbox_mode in chrs.json; v0.1 requires workspace-write.' }
    if ($state.max_luna_agents -isnot [int] -and $state.max_luna_agents -isnot [long]) { throw 'max_luna_agents must be an integer.' }
    if ([int]$state.max_luna_agents -lt 0 -or [int]$state.max_luna_agents -gt 3) { throw 'Invalid max_luna_agents stored in chrs.json.' }
    foreach ($entry in @(@('delegation_strategy','adaptive'), @('default_luna_agents',0), @('max_helper_calls',6), @('max_reworks',2), @('warn_after_minutes',30))) {
        if (-not $state.PSObject.Properties[$entry[0]]) { $state | Add-Member -NotePropertyName $entry[0] -NotePropertyValue $entry[1] }
    }
    if ($state.delegation_strategy -cnotin @('adaptive','direct')) { throw 'Invalid delegation_strategy.' }
    if ($state.default_luna_agents -ne 0) { throw 'default_luna_agents must be zero; the ceiling is not a default dispatch count.' }
    foreach ($key in @('max_helper_calls','max_reworks','warn_after_minutes')) {
        if ($state.$key -isnot [int] -and $state.$key -isnot [long]) { throw "Invalid integer setting: $key" }
    }
    if ($state.max_helper_calls -lt 0 -or $state.max_helper_calls -gt 30 -or $state.max_reworks -lt 0 -or $state.max_reworks -gt 2 -or $state.warn_after_minutes -lt 1) { throw 'Invalid workflow limits.' }
    return $state
}

function Get-ChrsPython {
    $exe=$PythonExecutable
    if(-not $exe){$exe=$env:CHRS_PYTHON}
    if(-not $exe){
        $runtimes=Join-Path $env:USERPROFILE '.cache/codex-runtimes'
        $candidate=Get-ChildItem -Path (Join-Path $runtimes '*/dependencies/python/python.exe') -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if($candidate){$exe=$candidate.FullName}
    }
    if(-not $exe){$candidate=Get-Command python.exe -ErrorAction SilentlyContinue;if($candidate -and $candidate.Source -notmatch 'WindowsApps'){$exe=$candidate.Source}}
    if(-not $exe -or -not (Test-Path -LiteralPath $exe)){throw 'Python 3.11+ required; set -PythonExecutable or CHRS_PYTHON. No dependency installation is performed.'}
    return $exe
}

function Invoke-RouterValidation([string] $PlanFile) {
    $exe=Get-ChrsPython
    $result=& $exe -B (Join-Path $PSScriptRoot 'router.py') validate --root $script:RootPath --plan $PlanFile
    if($LASTEXITCODE -ne 0){throw ('Route validation failed: '+($result -join ' '))}
    return ($result -join "`n") | ConvertFrom-Json
}

function Invoke-Acceptance([string] $Command, [string] $ContractFile, [string] $Id, [int] $AttemptNumber, [string] $ReportFile, [string[]] $RequiredPaths) {
    $exe=Get-ChrsPython
    $arguments=@('-B', (Join-Path $PSScriptRoot 'acceptance.py'), $Command, '--root', $script:RootPath, '--contract', $ContractFile)
    if($Id){$arguments+=@('--task-id',$Id,'--attempt',[string]$AttemptNumber)}
    if($ReportFile){$arguments+=@('--report',$ReportFile)}
    foreach($entry in $RequiredPaths){$arguments+=@('--required-path',$entry)}
    $result=& $exe @arguments
    if($LASTEXITCODE -ne 0){throw ('Acceptance check failed: '+($result -join ' '))}
    return ($result -join "`n") | ConvertFrom-Json
}

function Invoke-BoundAcceptance([string] $Command, $Contract, [string] $Id, [int] $AttemptNumber, [string] $ReportFile) {
    $dir=Join-Path $script:RootPath '.chrs/validation'
    [void](New-Item -ItemType Directory -Force -Path $dir)
    $file=Join-Path $dir ([guid]::NewGuid().ToString('N')+'.json')
    try {
        Write-AtomicJson $file $Contract
        return Invoke-Acceptance $Command $file $Id $AttemptNumber $ReportFile @()
    } finally {if(Test-Path -LiteralPath $file){Remove-Item -LiteralPath $file -Force}}
}

function Test-RoutedProposal($Proposal) {
    $current=Read-State
    $models=if($Proposal.PSObject.Properties['workers']){@($Proposal.workers|ForEach-Object{$_.model})}else{@($Proposal.model)}
    foreach($mid in $models){if($mid -cin @($current.model_denylist) -or (@($current.model_allowlist).Count -gt 0 -and $mid -cnotin @($current.model_allowlist))){throw 'Current model allow/deny policy blocks this worker.'}}
    if(-not $Proposal.PSObject.Properties['routing_plan']){return}
    # Python validates current availability/policy against the immutable plan. Temporary
    # validation material stays in this authorized project and is removed afterwards.
    $dir=Join-Path $script:RootPath '.chrs/validation';[void](New-Item -ItemType Directory -Force -Path $dir)
    $file=Join-Path $dir ([guid]::NewGuid().ToString('N')+'.json')
    try {Write-AtomicJson $file $Proposal.routing_plan; $null=Invoke-RouterValidation $file}
    finally {if(Test-Path -LiteralPath $file){Remove-Item -LiteralPath $file -Force}}
}

function Get-ProposalDigest($Proposal) {
    $Proposal=[pscustomobject]$Proposal
    $immutableFields = @(
        'schema_version', 'batch_id', 'mode_at_proposal', 'task', 'scope', 'agent_count',
        'model', 'reasoning_effort', 'budget', 'tools', 'expected_outputs',
        'user_approved_scope', 'files_to_write', 'agent_tasks', 'extra_cost',
        'permission_requirements', 'verification_plan'
    )
    if ($Proposal.PSObject.Properties['acceptance_contract'] -and $null -ne $Proposal.acceptance_contract) { $immutableFields += 'acceptance_contract' }
    if ($Proposal.PSObject.Properties['work_mode']) { $immutableFields += @('work_mode','workers','decomposition') }
    if ($Proposal.PSObject.Properties['routing_plan']) { $immutableFields += @('routing_plan','orchestrator_session_id') }; if($Proposal.PSObject.Properties['routing_revision_evidence']){$immutableFields+='routing_revision_evidence' }
    $canonical = [ordered]@{}
    foreach ($field in $immutableFields) { $canonical[$field] = $Proposal.$field }
    $json = $canonical | ConvertTo-Json -Depth 12 -Compress
    $bytes = [Text.Encoding]::UTF8.GetBytes($json)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
}

function Test-WriteScope($Paths) {
    if ($null -eq $Paths -or @($Paths).Count -lt 1) { throw 'At least one files_to_write entry is required.' }
    $items = @($Paths)
    if ($items.Count -eq 1 -and [string]$items[0] -ceq 'none') { return }
    foreach ($item in $items) {
        $path = [string]$item
        if ([string]::IsNullOrWhiteSpace($path) -or $path -ceq 'none') { throw 'files_to_write must contain nonempty relative paths; use only "none" for read-only work.' }
        if ([IO.Path]::IsPathRooted($path) -or $path -match '^(?:[A-Za-z]:|[\\/])' -or $path -match '(?:^|[\\/])\.\.(?:[\\/]|$)') {
            throw "Unsafe files_to_write path '$path'; entries must be relative to the project and cannot traverse upward."
        }
    }
}

function Read-Proposal([string] $Id) {
    $proposalPath = Get-ProposalPath $Id
    if (-not (Test-Path -LiteralPath $proposalPath)) { throw "No proposal found for batch '$Id'." }
    $proposal = Get-Content -LiteralPath $proposalPath -Raw | ConvertFrom-Json
    if ($proposal.schema_version -cne '0.1') { throw 'Unsupported proposal schema_version.' }
    if ($proposal.batch_id -cne $Id) { throw "Stored batch_id does not match requested batch '$Id'." }
    if ($proposal.mode_at_proposal -cnotin @('AUTO', 'CONFIRM')) { throw 'Proposal has invalid mode_at_proposal.' }
    if ($proposal.status -cnotin @('pending', 'approved', 'ready_to_dispatch', 'PASS', 'REWORK', 'ESCALATE', 'BLOCKED')) { throw 'Proposal has invalid status.' }
    foreach ($field in @('task', 'user_approved_scope', 'scope', 'budget', 'extra_cost', 'tools', 'permission_requirements', 'expected_outputs', 'verification_plan')) {
        if ([string]::IsNullOrWhiteSpace([string]$proposal.$field)) { throw "Proposal is missing required field '$field'." }
    }
    Test-ModelId $proposal.model
    if ($proposal.reasoning_effort -cnotin @('low', 'medium', 'high', 'xhigh', 'max', 'ultra')) { throw 'Proposal reasoning_effort is invalid.' }
    if ($proposal.agent_count -isnot [int] -and $proposal.agent_count -isnot [long]) { throw 'Proposal agent_count must be an integer.' }
    if ([int]$proposal.agent_count -lt 1 -or [int]$proposal.agent_count -gt 3) { throw 'Proposal agent_count must be between 1 and 3.' }
    if ($proposal.agent_tasks -isnot [array] -or @($proposal.agent_tasks).Count -ne [int]$proposal.agent_count) { throw 'Proposal must provide exactly one agent task per agent.' }
    foreach ($agentTask in $proposal.agent_tasks) { if ([string]::IsNullOrWhiteSpace([string]$agentTask)) { throw 'Proposal has an empty per-agent task.' } }
    if ($proposal.files_to_write -isnot [array]) { throw 'Proposal files_to_write must be an array.' }
    Test-WriteScope $proposal.files_to_write
    if ($proposal.rework_count -isnot [int] -and $proposal.rework_count -isnot [long]) { throw 'Proposal rework_count must be an integer.' }
    if ([int]$proposal.rework_count -lt 0 -or [int]$proposal.rework_count -gt 2) { throw 'Proposal rework_count must be between 0 and 2.' }
    if ($proposal.attempt -isnot [int] -and $proposal.attempt -isnot [long]) { throw 'Proposal attempt must be an integer.' }
    if ([int]$proposal.attempt -lt 1 -or [int]$proposal.attempt -gt 3) { throw 'Proposal attempt must be between 1 and 3.' }
    if ($proposal.review_history -isnot [array]) { throw 'Proposal review_history must be an array.' }
    if ($proposal.PSObject.Properties['work_mode']) {
        if ($proposal.work_mode -cnotin @('B','C')) { throw 'Invalid delegated work mode.' }
        if (@($proposal.workers).Count -ne $proposal.agent_count) { throw 'Missing worker registry snapshot.' }
        if (($proposal.work_mode -eq 'B' -and $proposal.agent_count -ne 1) -or ($proposal.work_mode -eq 'C' -and $proposal.agent_count -lt 2)) { throw 'Invalid count for mode.' }
        for($i=0;$i -lt $proposal.agent_count;$i++) {
            $worker=$proposal.workers[$i]; Test-ModelId $worker.model
            $expectedRole=if($proposal.work_mode -eq 'C' -and $i -eq $proposal.agent_count-1){'Terra'}else{'Luna'}
            if ($worker.role -cne $expectedRole -or $worker.reasoning_effort -cnotin @('low','medium','high','xhigh','max','ultra')) { throw 'Invalid worker identity or effort.' }
        }
        foreach($key in @('independence','inputs','outputs','acceptance','benefit')) {
            if([string]::IsNullOrWhiteSpace([string]$proposal.decomposition.$key)){throw "Missing decomposition gate: $key"}
        }
    }
    $computedDigest = Get-ProposalDigest $proposal
    if ($proposal.content_digest -cnotmatch '^[0-9a-f]{64}$' -or $proposal.content_digest -cne $computedDigest) { throw 'Proposal content changed or has an invalid content_digest.' }
    if ($proposal.status -eq 'approved' -and ($proposal.approval_digest -cne $computedDigest -or [string]::IsNullOrWhiteSpace([string]$proposal.approved_by) -or [string]::IsNullOrWhiteSpace([string]$proposal.approved_utc))) {
        throw 'Approved proposal is missing a matching approval_digest or approval record.'
    }
    return $proposal
}

function Get-ProposalPath([string] $Id) {
    if ([string]::IsNullOrWhiteSpace($Id) -or $Id -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$') { throw 'BatchId must be 1-64 letters, digits, dots, underscores, or hyphens and start with a letter or digit.' }
    $dir = Join-Path $script:RootPath '.chrs/pending'
    return Join-Path $dir ($Id + '.json')
}

$script:RootPath = [IO.Path]::GetFullPath($Root)
if (-not (Test-Path -LiteralPath $script:RootPath -PathType Container)) { throw "Root directory does not exist: $script:RootPath" }
$pluginPath = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..')).TrimEnd([IO.Path]::DirectorySeparatorChar)
$pluginPrefix = $pluginPath + [IO.Path]::DirectorySeparatorChar
if ($script:RootPath.Equals($pluginPath, [StringComparison]::OrdinalIgnoreCase) -or $script:RootPath.StartsWith($pluginPrefix, [StringComparison]::OrdinalIgnoreCase)) {
    throw 'The plugin package/cache is read-only workflow material. Select an authorized project outside the plugin installation.'
}

$allPlugins = [IO.Path]::GetFullPath((Join-Path $env:USERPROFILE '.codex/plugins')).TrimEnd([IO.Path]::DirectorySeparatorChar)
if ($script:RootPath.Equals($allPlugins, [StringComparison]::OrdinalIgnoreCase) -or $script:RootPath.StartsWith($allPlugins + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) { throw 'Project state cannot live in plugin storage.' }
if ($Action -eq 'show' -and -not (Test-Path -LiteralPath (Join-Path $script:RootPath 'chrs.json'))) {
    $defaults = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'templates/chrs.json') -Raw | ConvertFrom-Json
    [ordered]@{ initialized = $false; root = $script:RootPath; defaults = $defaults; next_step = 'For persistent settings, run init -Root <authorized project>. Direct work can use defaults without files.' } | ConvertTo-Json -Depth 8
    return
}
switch ($Action) {
    'init' {
        $path = Join-Path $script:RootPath 'chrs.json'
        if (Test-Path -LiteralPath $path) { $null = Read-State; Write-Output 'Existing CHRS state preserved.'; return }
        $state = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'templates/chrs.json') -Raw | ConvertFrom-Json
        Save-State $state
        Write-Output 'Initialized project state and CHRS policy. Existing Codex configuration unchanged.'
    }
    'export-config' {
        $state = Read-State
        foreach ($item in @(@('config.toml','.codex/config.toml'), @('luna.toml','.codex/agents/luna.toml'))) {
            $destination = Join-Path $script:RootPath $item[1]
            if (-not (Test-Path -LiteralPath $destination)) { Write-AtomicText $destination ([IO.File]::ReadAllText((Join-Path $PSScriptRoot ('templates/' + $item[0])))) }
        }
        Sync-Config $state
        Write-Output 'Exported explicit CHRS model/permission defaults to project Codex config. Start a new session and verify actual runtime settings.'
    }
    'route' {
        $state=Read-State
        $selected=if($WorkMode){$WorkMode}else{$state.work_mode}
        $gates= -not [string]::IsNullOrWhiteSpace($IndependentTask) -and -not [string]::IsNullOrWhiteSpace($TaskInputs) -and -not [string]::IsNullOrWhiteSpace($Deliverables) -and -not [string]::IsNullOrWhiteSpace($AcceptanceCriteria) -and -not [string]::IsNullOrWhiteSpace($Benefit)
        if($selected -in @('B','C') -and (-not $gates -or $state.delegation_strategy -eq 'direct' -or $state.max_luna_agents -eq 0)){throw 'Requested mode is blocked by missing gates or delegation limits; choose A explicitly.'}
        if($selected -eq 'AUTO' -and $NeedIndependentReview -and $gates -and $state.max_luna_agents -eq 1 -and $state.delegation_strategy -ne 'direct'){throw 'Independent model review needs two helper slots; choose a tool-based B plan explicitly.'}
        if($state.delegation_strategy -eq 'direct' -or $state.max_luna_agents -eq 0 -or $selected -eq 'A' -or -not $gates){$selected='A'}
        elseif($selected -eq 'AUTO'){$selected=if($NeedIndependentReview -and $state.max_luna_agents -ge 2){'C'}else{'B'}}
        if($selected -eq 'C' -and $state.max_luna_agents -lt 2){throw 'Mode C needs two helper slots; choose B explicitly.'}
        [ordered]@{work_mode=$selected;helper_count=$(if($selected -eq 'A'){0}elseif($selected -eq 'B'){1}else{2});actual_agents_launched=0;reason=$(if(-not $gates){'Missing decomposition or benefit evidence; direct execution.'}else{'Smallest workflow meeting the supplied requirements; root must verify the estimates.'})} | ConvertTo-Json
    }
    'set-settings' {
        $names=@('SmartRouting','ModelAllowlist','ModelDenylist','WorkMode','RootModel','TerraModel','TerraEffort','Model','Effort','LunaEffort','RootEffort','Mode','Count','Strategy','MaxHelperCalls','MaxReworks','WarnAfterMinutes')
        if (-not @($names | Where-Object { $PSBoundParameters.ContainsKey($_) }).Count) { throw 'Specify at least one setting.' }
        if ($PSBoundParameters.ContainsKey('Effort') -and $PSBoundParameters.ContainsKey('LunaEffort')) { throw 'Use Effort or LunaEffort, not both.' }
        $state=Read-State
        if ($PSBoundParameters.ContainsKey('SmartRouting')) { $state.smart_routing=[bool]$SmartRouting }
        foreach($key in @(@('ModelAllowlist','model_allowlist'),@('ModelDenylist','model_denylist'))){if($PSBoundParameters.ContainsKey($key[0])){$value=@($PSBoundParameters[$key[0]]);foreach($id in $value){Test-ModelId $id};$state.($key[1])=$value}}
        if ($PSBoundParameters.ContainsKey('WorkMode')) { $state.work_mode=$WorkMode }
        if ($PSBoundParameters.ContainsKey('RootModel')) { Test-ModelId $RootModel; $state.root_model=$RootModel }
        if ($PSBoundParameters.ContainsKey('TerraModel')) { Test-ModelId $TerraModel; $state.terra_model=$TerraModel }
        if ($PSBoundParameters.ContainsKey('TerraEffort')) { $state.terra_reasoning_effort=$TerraEffort }
        if ($PSBoundParameters.ContainsKey('Model')) { Test-ModelId $Model; $state.luna_model=$Model }
        if ($PSBoundParameters.ContainsKey('Effort')) { $state.luna_reasoning_effort=$Effort }
        if ($PSBoundParameters.ContainsKey('LunaEffort')) { $state.luna_reasoning_effort=$LunaEffort }
        if ($PSBoundParameters.ContainsKey('RootEffort')) { $state.root_reasoning_effort=$RootEffort }
        if ($PSBoundParameters.ContainsKey('Mode')) { $state.mode=$Mode }
        if ($PSBoundParameters.ContainsKey('Count')) { if ($Count -lt 0 -or $Count -gt 3) { throw 'Count must be 0..3.' }; $state.max_luna_agents=$Count }
        if ($PSBoundParameters.ContainsKey('Strategy')) { $state.delegation_strategy=$Strategy }
        if ($PSBoundParameters.ContainsKey('MaxHelperCalls')) { if ($MaxHelperCalls -lt 0 -or $MaxHelperCalls -gt 30) { throw 'MaxHelperCalls must be 0..30.' }; $state.max_helper_calls=$MaxHelperCalls }
        if ($PSBoundParameters.ContainsKey('MaxReworks')) { if ($MaxReworks -lt 0 -or $MaxReworks -gt 2) { throw 'MaxReworks must be 0..2.' }; $state.max_reworks=$MaxReworks }
        if ($PSBoundParameters.ContainsKey('WarnAfterMinutes')) { if ($WarnAfterMinutes -lt 1) { throw 'WarnAfterMinutes must be positive.' }; $state.warn_after_minutes=$WarnAfterMinutes }
        Save-State $state
        $state | ConvertTo-Json -Depth 8
    }
    'dispatch-plan' {
        $state=Read-State; $proposal=Read-Proposal $BatchId
        Test-RoutedProposal $proposal
        if ($proposal.status -ne 'ready_to_dispatch') { throw 'Run begin after required approval before obtaining a dispatch plan.' }
        if ($state.delegation_strategy -eq 'direct' -or $state.work_mode -eq 'A' -or $proposal.agent_count -gt $state.max_luna_agents) { throw 'Current settings prohibit this dispatch.' }
        if ([int]$proposal.agent_count * [int]$proposal.attempt -gt $state.max_helper_calls -or $proposal.rework_count -gt $state.max_reworks) { throw 'Current limits prohibit this dispatch.' }
        if (($state.mode -eq 'CONFIRM' -or $proposal.mode_at_proposal -eq 'CONFIRM') -and $proposal.approval_digest -ne (Get-ProposalDigest $proposal)) { throw 'Human approval is required.' }
        $plans=@(for ($i=0; $i -lt $proposal.agent_count; $i++) {
            $worker=if($proposal.PSObject.Properties['workers']){$proposal.workers[$i]}else{[pscustomobject]@{role='Luna';model=$proposal.model;reasoning_effort=$proposal.reasoning_effort}}
            $instruction=if($worker.role -eq 'Terra'){'Independent reviewer: read-only. Do not assume executor claims are true. Inspect original inputs and actual artifacts. Report defects, evidence and disagreements; never grant final acceptance. If reviewing changed artifacts, wait for a stable revision and rerun focused checks.'}else{'Executor: respect file ownership and acceptance criteria. Run meaningful checks; report evidence, blockers and actual changes. Do not grant final acceptance or spawn helpers.'}
            [ordered]@{ task_name=$(if($proposal.PSObject.Properties['routing_plan']){$BatchId+'_a'+$proposal.attempt+'_'+($i+1)}else{$BatchId+'_'+($i+1)}); model=$worker.model; reasoning_effort=$worker.reasoning_effort; fork_turns='none'; message=($instruction+"`nTask: "+$proposal.agent_tasks[$i]+"`nScope: "+$proposal.scope+"`nInputs: "+$(if($proposal.PSObject.Properties['decomposition']){$proposal.decomposition.inputs}else{$proposal.task})+"`nExpected outputs: "+$proposal.expected_outputs+"`nVerification: "+$proposal.verification_plan+"`nAcceptance criteria: "+$(if($proposal.PSObject.Properties['decomposition']){$proposal.decomposition.acceptance}else{$proposal.verification_plan})+"`nAllowed write scope (Luna only; Terra read-only): "+($(if($proposal.PSObject.Properties['routing_plan']){$proposal.routing_plan.workers[$i].files_to_write}else{$proposal.files_to_write}) -join ', ')) }
        })
        if($proposal.PSObject.Properties['acceptance_contract'] -and $null -ne $proposal.acceptance_contract){
            foreach($plan in $plans){$plan.message+="`nBound executable acceptance: "+(Get-ProposalPath $BatchId)+" (acceptance_contract). Read the original criteria and checks; do not weaken them. Return actual focused check results and log references. Root verifies stable integrated artifacts before final acceptance."}
        }
        if($proposal.PSObject.Properties['routing_plan']){
            for($i=0;$i -lt $proposal.agent_count;$i++){$w=$proposal.routing_plan.workers[$i];$plans[$i].message+="`nWorker assignment: "+($w|ConvertTo-Json -Depth 8 -Compress)}
        }
        [ordered]@{batch_id=$BatchId; schedule=$(if($proposal.PSObject.Properties['routing_plan']){[ordered]@{workers=@($proposal.routing_plan.workers | ForEach-Object {$_.id});waves=$proposal.routing_plan.waves}}else{$null}); actual_agents_launched=0; model_availability='unverified; check native runtime before dispatch'; spawn_arguments=$plans} | ConvertTo-Json -Depth 8
    }
    'set-strategy' {
        if ($Strategy -notin @('adaptive','direct')) { throw 'Specify adaptive or direct.' }
        $state = Read-State; $state.delegation_strategy = $Strategy; Save-State $state
    }
    'set-limits' {
        if ($MaxHelperCalls -lt 0 -or $MaxHelperCalls -gt 30 -or $MaxReworks -lt 0 -or $MaxReworks -gt 2 -or $WarnAfterMinutes -lt 1) { throw 'Invalid limits.' }
        $state = Read-State
        if (-not ($PSBoundParameters.ContainsKey('MaxHelperCalls') -or $PSBoundParameters.ContainsKey('MaxReworks') -or $PSBoundParameters.ContainsKey('WarnAfterMinutes'))) { throw 'Specify at least one limit; omitted limits are preserved.' }
        if ($PSBoundParameters.ContainsKey('MaxHelperCalls')) { $state.max_helper_calls = $MaxHelperCalls }
        if ($PSBoundParameters.ContainsKey('MaxReworks')) { $state.max_reworks = $MaxReworks }
        if ($PSBoundParameters.ContainsKey('WarnAfterMinutes')) { $state.warn_after_minutes = $WarnAfterMinutes }
        Save-State $state
    }

    'verify' {
        $proposal=Read-Proposal $BatchId
        if($proposal.status -notin @('ready_to_dispatch','ESCALATE')){throw 'Verification requires a dispatched batch or root takeover.'}
        if(-not $proposal.PSObject.Properties['acceptance_contract'] -or $null -eq $proposal.acceptance_contract){throw 'This legacy/read-only batch has no bound executable contract.'}
        Invoke-BoundAcceptance 'run' $proposal.acceptance_contract $BatchId ([int]$proposal.attempt) '' | ConvertTo-Json -Depth 12
    }
    'record-direct' {
        $state = Read-State
        foreach ($value in @($Task, $Scope, $Verification, $ReviewNotes, $Reviewer)) {
            if ([string]::IsNullOrWhiteSpace($value)) { throw 'Direct record requires Task, Scope, Verification, ReviewNotes and Reviewer.' }
        }
        if ($Disposition -notin @('PASS', 'REWORK', 'BLOCKED')) { throw 'Direct outcome must be PASS, REWORK or BLOCKED; direct execution is not ESCALATE.' }
        if ($null -eq $FilesToWrite -or @($FilesToWrite).Count -eq 0) { throw 'Direct record requires FilesToWrite; use none for read-only work.' }
        Test-WriteScope $FilesToWrite
        $pendingPath = Get-ProposalPath $BatchId
        $acceptanceEvidence=$null
        $directContract=$null
        if($AcceptanceContractPath){$directContract=Invoke-Acceptance 'contract' $AcceptanceContractPath '' 1 '' $FilesToWrite}
        if($Disposition -eq 'PASS'){
            if(@($FilesToWrite | Where-Object {$_ -cne 'none'}).Count -gt 0 -and $null -eq $directContract){throw 'Writing-task PASS requires -AcceptanceContractPath and real -CheckReportPath.'}
            if($null -ne $directContract){
                if(-not $CheckReportPath){throw 'PASS requires -CheckReportPath from an actual check run.'}
                $acceptanceEvidence=Invoke-BoundAcceptance 'validate' $directContract $BatchId 1 $CheckReportPath
            } elseif($CheckReportPath){throw 'CheckReportPath requires an acceptance contract.'}
        }
        $directDir = Join-Path $script:RootPath '.chrs/direct'
        $directPath = Join-Path $directDir ($BatchId + '.json')
        if ((Test-Path -LiteralPath $pendingPath) -or (Test-Path -LiteralPath $directPath)) { throw 'BatchId already exists; do not replace evidence.' }
        [void](New-Item -ItemType Directory -Force -Path $directDir)
        $record = [ordered]@{
            schema_version = '0.1'; batch_id = $BatchId; execution = 'DIRECT'
            agent_count = 0; delegation_reason = 'Root direct execution; no helper dispatch.'
            configured_root_model = $state.root_model; actual_model_evidence = 'unverified; attach runtime evidence separately'
            mode = $state.mode; task = $Task; scope = $Scope; files_to_write = @($FilesToWrite)
            verification_evidence = $Verification; disposition = $Disposition
            review_notes = $ReviewNotes; reviewer = $Reviewer; independent_review = $false
            acceptance_contract = $directContract; acceptance_evidence = $acceptanceEvidence
            acceptance_level = $(if($acceptanceEvidence){'executed_checks_root_review'}else{'unstructured_root_review'})
            recorded_utc = [DateTime]::UtcNow.ToString('o')
        }
        Write-AtomicJson $directPath $record
        Write-Output "Recorded direct execution: $directPath. No agent was launched."
    }
    'show' {
        $state = Read-State
        Write-Output ($state | ConvertTo-Json -Depth 8)
    }
    'set-mode' {
        if ($Mode -notin @('AUTO', 'CONFIRM')) { throw 'Set -Mode to AUTO or CONFIRM.' }
        $state = Read-State
        $state.mode = $Mode
        Save-State $state
        Write-Output "Mode set to $Mode."
    }
    'set-luna-count' {
        if ($Count -lt 0 -or $Count -gt 3) { throw 'Count must be between 0 and 3; zero disables CHRS delegation.' }
        $state = Read-State
        $state.max_luna_agents = $Count
        Save-State $state
        Write-Output "Maximum Luna agents set to $Count."
    }
    'set-reasoning' {
        if ([string]::IsNullOrWhiteSpace($RootEffort) -and [string]::IsNullOrWhiteSpace($LunaEffort)) { throw 'Set -RootEffort, -LunaEffort, or both.' }
        $state = Read-State
        if (-not [string]::IsNullOrWhiteSpace($RootEffort)) { $state.root_reasoning_effort = $RootEffort }
        if (-not [string]::IsNullOrWhiteSpace($LunaEffort)) { $state.luna_reasoning_effort = $LunaEffort }
        Save-State $state
        Write-Output "Root reasoning: $($state.root_reasoning_effort); Luna reasoning: $($state.luna_reasoning_effort)."
    }
    'propose' {
        $routed=$null
        if($RoutePlanPath){
            if($PSBoundParameters.ContainsKey('Model') -or $PSBoundParameters.ContainsKey('Effort') -or $PSBoundParameters.ContainsKey('AgentTasks') -or $PSBoundParameters.ContainsKey('AgentCount') -or $PSBoundParameters.ContainsKey('WorkMode')){throw 'Do not override routed workers; change the request and regenerate its plan.'}
            $routed=Invoke-RouterValidation $RoutePlanPath
            if($routed.work_mode -eq 'A'){throw 'Route chose A; use direct execution, not a delegated proposal.'}
            $Task=$routed.request.task;$WorkMode=$routed.work_mode;$AgentCount=@($routed.workers).Count
            $AgentTasks=@($routed.workers | ForEach-Object {$_.task})
            $FilesToWrite=@($routed.workers | ForEach-Object {$_.files_to_write} | Where-Object {$_ -cne 'none'} | Select-Object -Unique)
            if($FilesToWrite.Count -eq 0){$FilesToWrite=@('none')}
            $ExpectedOutputs=($routed.workers | ForEach-Object {$_.outputs}) -join ' | '
            $Verification=($routed.workers | ForEach-Object {$_.acceptance}) -join ' | '
            $IndependentTask=($routed.request.subtasks | ForEach-Object {$_.independence}) -join ' | '
            $TaskInputs=($routed.workers | ForEach-Object {$_.inputs}) -join ' | '
            $Deliverables=$ExpectedOutputs;$AcceptanceCriteria=$Verification
            $Benefit=($routed.request.subtasks | ForEach-Object {$_.benefit}) -join ' | '
        }
        $required = @{
            Task = $Task; Scope = $Scope; ExpectedOutputs = $ExpectedOutputs
            Verification = $Verification; Budget = $Budget; Tools = $Tools
            UserScope = $UserScope; FilesToWrite = $FilesToWrite
            AgentTasks = $AgentTasks; ExtraCost = $ExtraCost
            PermissionRequirements = $PermissionRequirements
        }
        foreach ($name in $required.Keys) { if ([string]::IsNullOrWhiteSpace($required[$name])) { throw "-$name is required when proposing a batch." } }
        $state = Read-State
        if ($state.delegation_strategy -eq 'direct' -or $state.work_mode -eq 'A') { throw 'Direct strategy or mode A forbids helper proposals.' }
        if ($AgentCount -gt $state.max_helper_calls) { throw 'Proposal exceeds helper-call budget.' }
        if ($AgentCount -lt 1 -or $AgentCount -gt [int]$state.max_luna_agents) { throw "AgentCount must be between 1 and configured maximum $($state.max_luna_agents)." }
        if ([string]::IsNullOrWhiteSpace($UserScope)) { throw '-UserScope is required to state the user-approved overall scope.' }
        if ($null -eq $FilesToWrite -or $FilesToWrite.Count -eq 0) { throw '-FilesToWrite must list the files or paths the agents may change.' }
        if ($null -eq $AgentTasks -or $AgentTasks.Count -ne $AgentCount) { throw 'Provide exactly one -AgentTasks entry per agent.' }
        if ([string]::IsNullOrWhiteSpace($ExtraCost)) { throw '-ExtraCost is required; use "none" when applicable.' }
        if ([string]::IsNullOrWhiteSpace($PermissionRequirements)) { throw '-PermissionRequirements is required; state the needed tools or permissions.' }
        if ($PSBoundParameters.ContainsKey('Model')) { Test-ModelId $Model }
        $proposalPath = Get-ProposalPath $BatchId
        if ((Test-Path -LiteralPath $proposalPath) -or (Test-Path -LiteralPath (Join-Path $script:RootPath ('.chrs/direct/' + $BatchId + '.json')))) { throw "A proposal for batch '$BatchId' already exists; proposals cannot be silently replaced." }
        $batchMode=if($WorkMode){$WorkMode}else{$state.work_mode}
        if($batchMode -eq 'AUTO'){$batchMode=if($AgentCount -eq 1){'B'}else{'C'}}
        if($batchMode -eq 'A' -or ($batchMode -eq 'B' -and $AgentCount -ne 1) -or ($batchMode -eq 'C' -and $AgentCount -lt 2)){throw 'A uses zero helpers, B exactly one Luna, C one or two Luna plus one Terra.'}
        foreach($value in @($IndependentTask,$TaskInputs,$Deliverables,$AcceptanceCriteria,$Benefit)) {if([string]::IsNullOrWhiteSpace($value)){throw 'Delegation requires independence, TaskInputs, Deliverables, AcceptanceCriteria and Benefit evidence.'}}
        $workers=@(for($i=0;$i -lt $AgentCount;$i++){
            if($batchMode -eq 'C' -and $i -eq $AgentCount-1){[ordered]@{role='Terra';model=$state.terra_model;reasoning_effort=$state.terra_reasoning_effort}}
            else{[ordered]@{role='Luna';model=$(if($Model){$Model}else{$state.luna_model});reasoning_effort=$(if($Effort){$Effort}else{$state.luna_reasoning_effort})}}
        })
        $boundContract=$null
        if($AcceptanceContractPath){$boundContract=Invoke-Acceptance 'contract' $AcceptanceContractPath '' 1 '' $FilesToWrite}
        if(@($FilesToWrite | Where-Object {$_ -cne 'none'}).Count -gt 0 -and $null -eq $boundContract){throw 'New writing proposals require -AcceptanceContractPath before dispatch.'}
        $proposal = [ordered]@{
            schema_version = '0.1'; batch_id = $BatchId; status = 'pending'
            work_mode=$batchMode; workers=$workers
            decomposition=[ordered]@{independence=$IndependentTask;inputs=$TaskInputs;outputs=$Deliverables;acceptance=$AcceptanceCriteria;benefit=$Benefit}
            mode_at_proposal = $state.mode; created_utc = [DateTime]::UtcNow.ToString('o')
            task = $Task; scope = $Scope; agent_count = $AgentCount
            model = $(if ($PSBoundParameters.ContainsKey('Model')) { $Model } else { $state.luna_model }); reasoning_effort = $(if ($PSBoundParameters.ContainsKey('Effort')) { $Effort } else { $state.luna_reasoning_effort })
            budget = $Budget; tools = $Tools; expected_outputs = $ExpectedOutputs
            user_approved_scope = $UserScope; files_to_write = @($FilesToWrite)
            agent_tasks = @($AgentTasks); extra_cost = $ExtraCost
            permission_requirements = $PermissionRequirements
            acceptance_contract = $boundContract
            verification_plan = $Verification; rework_count = 0; attempt = 1
            review_history = @(); approval_digest = $null; content_digest = $null
            disposition = $null; review_notes = $null; reviewer = $null
            approved_by = $null; approved_utc = $null
        }
        if($routed){if([string]::IsNullOrWhiteSpace($ParentSessionId)){throw 'Routed proposals require ParentSessionId or CODEX_THREAD_ID for native attribution.'};$proposal['orchestrator_session_id']=$ParentSessionId;$proposal['routing_plan']=$routed;$proposal.workers=@($routed.workers);$proposal.model=$routed.workers[0].model;$proposal.reasoning_effort=$routed.workers[0].reasoning_effort}
        Test-WriteScope $proposal.files_to_write
        $proposal['content_digest'] = Get-ProposalDigest $proposal
        Write-AtomicJson $proposalPath $proposal
        $state.pending_proposal = $BatchId
        Write-AtomicJson (Join-Path $script:RootPath 'chrs.json') $state
        Write-Output "Proposal created: $proposalPath"
    }
    'revise-route' {
        $proposal=Read-Proposal $BatchId
        if($proposal.status -ne 'REWORK' -or -not $proposal.PSObject.Properties['routing_plan']){throw 'Only a routed REWORK may receive a selection revision.'}
        if([string]::IsNullOrWhiteSpace($Verification) -or [string]::IsNullOrWhiteSpace($ReviewNotes)){throw 'Model revision requires failure/capability evidence and a rationale.'}
        $new=Invoke-RouterValidation $RoutePlanPath
        if($new.task_id -cne $proposal.routing_plan.task_id -or $new.work_mode -cne $proposal.work_mode -or @($new.workers).Count -ne $proposal.agent_count){throw 'Revision must retain task ID, mode and worker count; no budget reset.'}
        foreach($i in 0..($proposal.agent_count-1)){
            $old=$proposal.routing_plan.workers[$i];$next=$new.workers[$i]
            foreach($key in @('id','role','task','kind','files_to_write','depends_on','inputs','outputs','acceptance')){
                if(($old.$key|ConvertTo-Json -Depth 8 -Compress) -cne ($next.$key|ConvertTo-Json -Depth 8 -Compress)){throw "Revision cannot change approved worker scope: $key"}
            }
        }
        $state=Read-State
        if($proposal.agent_count*$proposal.attempt -gt $state.max_helper_calls -or $proposal.rework_count -gt $state.max_reworks){throw 'No remaining retry budget.'}
        $archive=Join-Path $script:RootPath ('.chrs/route-history/'+$BatchId+'/before-attempt-'+$proposal.attempt+'.json')
        if(Test-Path -LiteralPath $archive){throw 'This retry already has a model revision; history cannot be replaced.'}
        Write-AtomicJson $archive $proposal
        $proposal.routing_plan=$new;$proposal.workers=@($new.workers);$proposal.model=$new.workers[0].model;$proposal.reasoning_effort=$new.workers[0].reasoning_effort
        $proposal.approval_digest=$null;$proposal.approved_by=$null;$proposal.approved_utc=$null
        $proposal | Add-Member -NotePropertyName routing_revision_evidence -NotePropertyValue ([ordered]@{reason=$ReviewNotes;verification=$Verification;archive=$archive}) -Force
        $proposal.content_digest=Get-ProposalDigest $proposal
        Write-AtomicJson (Get-ProposalPath $BatchId) $proposal
        Write-Output 'Selection revision recorded; retry budget and approval requirements retained.'
    }
    'record-run' {
        $proposal=Read-Proposal $BatchId
        if($proposal.status -ne 'ready_to_dispatch' -or -not $proposal.PSObject.Properties['routing_plan']){throw 'Record a native run only for a ready routed proposal.'}
        if([string]::IsNullOrWhiteSpace($ParentSessionId) -or [string]::IsNullOrWhiteSpace($TurnId)){throw 'ParentSessionId and TurnId are required for attribution.'}
        $worker=@($proposal.workers | Where-Object {$_.id -ceq $WorkerId})
        if($worker.Count -ne 1){throw 'Unknown worker ID.'}
        $meta=$null;$turn=$null;$duration=$null;$complete=$false
        $reader=$null;$stream=$null
        try {
        $stream=[IO.File]::Open([IO.Path]::GetFullPath($SessionFile),[IO.FileMode]::Open,[IO.FileAccess]::Read,([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        $reader=[IO.StreamReader]::new($stream)
        while(($line=$reader.ReadLine()) -ne $null){
            $row=$line|ConvertFrom-Json;$payload=$row.payload
            if($row.type -eq 'session_meta'){$meta=$payload}
            if($row.type -eq 'turn_context' -and $payload.turn_id -ceq $TurnId){$turn=$payload}
            if($row.type -eq 'event_msg' -and $payload.type -eq 'task_complete' -and $payload.turn_id -ceq $TurnId){$complete=$true;if($payload.PSObject.Properties['duration_ms']){$duration=$payload.duration_ms}}
        }
        } finally {if($reader){$reader.Dispose()}elseif($stream){$stream.Dispose()}}
        if(-not $meta -or -not $turn -or -not $complete){throw 'Missing session, selected turn model metadata or completion evidence.'}
        if(-not $meta.source -or $meta.source -is [string] -or -not $meta.source.PSObject.Properties['subagent'] -or $meta.source.subagent.thread_spawn.parent_thread_id -cne $ParentSessionId){throw 'Native parent-child linkage does not match.'}
        $index=[array]::IndexOf(@($proposal.workers | ForEach-Object {$_.id}),$WorkerId)
        if($ParentSessionId -cne $proposal.orchestrator_session_id){throw 'ParentSessionId differs from the approved orchestrator session.'}
        $expectedName=$BatchId+'_a'+$proposal.attempt+'_'+($index+1)
        if(-not $meta.source.subagent.thread_spawn.PSObject.Properties['agent_path'] -or -not $meta.source.subagent.thread_spawn.agent_path.EndsWith('/'+$expectedName,[StringComparison]::Ordinal)){throw 'Native agent path does not match this batch worker dispatch name.'}
        if(-not $meta.PSObject.Properties['timestamp'] -or [DateTimeOffset]$meta.timestamp -lt [DateTimeOffset]$proposal.ready_utc){throw 'Child session predates this attempt dispatch.'}
        $match=$turn.model -ceq $worker[0].model -and $turn.effort -ceq $worker[0].reasoning_effort
        $record=[ordered]@{batch_id=$BatchId;attempt=$proposal.attempt;worker_id=$WorkerId;session_id=$meta.id;turn_id=$TurnId;parent_id=$ParentSessionId;expected_model=$worker[0].model;actual_model=$turn.model;expected_effort=$worker[0].reasoning_effort;actual_effort=$turn.effort;model_matches=$match;duration_ms=$duration;token_usage=$null;account_cost=$null;acceptance='not evaluated; root must inspect actual results';evidence_source=[IO.Path]::GetFullPath($SessionFile)}
        $path=Join-Path $script:RootPath ('.chrs/runs/'+$BatchId+'/'+$proposal.attempt+'-'+$WorkerId+'.json')
        if(Test-Path -LiteralPath $path){throw 'Worker attempt already has an execution record; do not duplicate calls.'}
        Write-AtomicJson $path $record
        if(-not $match){$proposal.status='BLOCKED';$proposal.review_notes='Native model/effort mismatch; see run record.';Write-AtomicJson (Get-ProposalPath $BatchId) $proposal;throw 'Actual native model/effort mismatch; batch BLOCKED.'}
        $record|ConvertTo-Json -Depth 8
    }
    'preview' {
        $proposalPath = Get-ProposalPath $BatchId
        $proposal = Read-Proposal $BatchId
        $fields = @('task', 'user_approved_scope', 'scope', 'files_to_write', 'agent_count', 'agent_tasks', 'model', 'reasoning_effort', 'budget', 'extra_cost', 'tools', 'permission_requirements', 'expected_outputs', 'verification_plan', 'mode_at_proposal', 'status', 'rework_count')
        if ($proposal.PSObject.Properties['work_mode']) { $fields += @('work_mode','workers','decomposition') }; if ($proposal.PSObject.Properties['routing_plan']){$fields+='routing_plan'}
        foreach ($field in ($fields | Where-Object { $_ -notin @('workers','decomposition','routing_plan') })) { if ([string]::IsNullOrWhiteSpace([string]$proposal.$field)) { throw "Proposal is missing required prebatch field '$field'." } }
        Write-Output "CHRS prebatch approval preview — $($proposal.batch_id)"
        foreach ($field in $fields) {
            $value = $proposal.$field
            if ($field -in @('workers','decomposition','routing_plan')) { $value=$value | ConvertTo-Json -Depth 8 -Compress }
            elseif ($value -is [array]) { $value = $value -join ' | ' }
            Write-Output ("{0}: {1}" -f $field, $value)
        }
        Write-Output ('human approval recorded: ' + [string](-not [string]::IsNullOrWhiteSpace([string]$proposal.approved_by)))
    }
    'approve' {
        if ([string]::IsNullOrWhiteSpace($ApprovedBy)) { throw 'ApprovedBy is required for an explicit human approval.' }
        $proposalPath = Get-ProposalPath $BatchId
        $proposal = Read-Proposal $BatchId
        if ($proposal.status -notin @('pending', 'REWORK')) { throw "Only pending or REWORK proposals can be approved (current status: $($proposal.status))." }
        $phrase = Read-Host "Human operator: type APPROVE $BatchId to record your direct approval"
        if ($phrase -cne "APPROVE $BatchId") { throw 'Approval phrase did not match; proposal remains unchanged.' }
        $proposal.approved_by = $ApprovedBy
        $proposal.approved_utc = [DateTime]::UtcNow.ToString('o')
        $proposal.approval_digest = Get-ProposalDigest $proposal
        $proposal.status = 'approved'
        Write-AtomicJson $proposalPath $proposal
        Write-Output "Approval recorded for batch '$BatchId' by '$ApprovedBy'."
    }
    'begin' {
        $state = Read-State
        $proposalPath = Get-ProposalPath $BatchId
        $proposal = Read-Proposal $BatchId
        if ($proposal.status -notin @('pending', 'approved', 'REWORK')) { throw "Proposal cannot begin from status '$($proposal.status)'." }
        if ($state.delegation_strategy -eq 'direct' -or $state.work_mode -eq 'A') { throw 'Direct strategy or mode A forbids helper dispatch.' }
        if ([int]$proposal.agent_count * [int]$proposal.attempt -gt $state.max_helper_calls) { throw 'Batch helper dispatch slots exceed budget including retries; reassess explicitly.' }
        if ([int]$proposal.rework_count -gt $state.max_reworks) { throw 'Batch exceeds current rework limit.' }
        if (($state.mode -eq 'CONFIRM' -or $proposal.mode_at_proposal -eq 'CONFIRM') -and $proposal.status -ne 'approved') { throw "CONFIRM mode requires a human approval before batch '$BatchId' can begin." }
        foreach ($field in @('task', 'user_approved_scope', 'scope', 'budget', 'extra_cost', 'tools', 'permission_requirements', 'expected_outputs', 'verification_plan', 'model', 'reasoning_effort')) {
            if ([string]::IsNullOrWhiteSpace([string]$proposal.$field)) { throw "Proposal is missing required field '$field'." }
        }
        if ([int]$proposal.agent_count -lt 1 -or [int]$proposal.agent_count -gt [int]$state.max_luna_agents) { throw 'Proposal agent_count is outside the current configured limit.' }
        if (@($proposal.agent_tasks).Count -ne [int]$proposal.agent_count -or @($proposal.files_to_write).Count -lt 1) { throw 'Proposal must provide one task per agent and at least one write-scope entry.' }
        Test-RoutedProposal $proposal
        # Dispatch uses the validated batch snapshot; defaults may change independently.
        $proposal.status = 'ready_to_dispatch'
        $proposal | Add-Member -NotePropertyName ready_utc -NotePropertyValue ([DateTime]::UtcNow.ToString('o')) -Force
        Write-AtomicJson $proposalPath $proposal
        Write-Output "Batch '$BatchId' is ready for the orchestrator to dispatch. No agent was launched by this script."
    }
    'review' {
        if ($Disposition -notin @('PASS', 'REWORK', 'ESCALATE', 'BLOCKED')) { throw '-Disposition must be PASS, REWORK, ESCALATE, or BLOCKED.' }
        if ([string]::IsNullOrWhiteSpace($ReviewNotes)) { throw '-ReviewNotes is required for a review outcome.' }
        if ([string]::IsNullOrWhiteSpace($Reviewer)) { throw '-Reviewer is required.' }
        $proposalPath = Get-ProposalPath $BatchId
        $proposal = Read-Proposal $BatchId
        $rootTakeover = $proposal.status -eq 'ESCALATE'
        if ($rootTakeover) {
            if ($Disposition -notin @('PASS', 'BLOCKED')) { throw 'Root takeover must finish with PASS or BLOCKED; do not restart helper retries.' }
            if ($Disposition -eq 'PASS' -and [string]::IsNullOrWhiteSpace($Verification)) { throw 'Root takeover PASS requires -Verification with actual acceptance evidence.' }
        }
        elseif ($proposal.status -eq 'REWORK' -or ($proposal.status -eq 'approved' -and [int]$proposal.rework_count -gt 0)) {
            if ($Disposition -notin @('ESCALATE', 'BLOCKED')) { throw 'A pending retry may only escalate or become blocked without another dispatch.' }
        }
        elseif ($proposal.status -ne 'ready_to_dispatch') { throw "Proposal cannot receive a review from status '$($proposal.status)'." }
        if($Disposition -eq 'PASS' -and $rootTakeover -and $proposal.PSObject.Properties['routing_plan'] -and $TakeoverMode -eq 'redo'){if([string]::IsNullOrWhiteSpace($Verification) -or [string]::IsNullOrWhiteSpace($IndependentEvidence)){throw 'Full root redo requires whole-task verification and independent evidence.'}}
        if($Disposition -eq 'PASS' -and $proposal.PSObject.Properties['routing_plan'] -and (-not $rootTakeover -or $TakeoverMode -ne 'redo')){
            foreach($w in $proposal.workers){
                $record=Join-Path $script:RootPath ('.chrs/runs/'+$BatchId+'/'+$proposal.attempt+'-'+$w.id+'.json')
                if(-not (Test-Path -LiteralPath $record)){throw 'Routed PASS requires actual native run metadata for every worker in this attempt.'}
                $run=Get-Content -LiteralPath $record -Raw | ConvertFrom-Json
                if($run.model_matches -ne $true -or $run.batch_id -cne $BatchId -or $run.worker_id -cne $w.id -or $run.attempt -ne $proposal.attempt -or $run.actual_model -cne $w.model -or $run.actual_effort -cne $w.reasoning_effort){throw 'Native run evidence does not match the approved worker.'}
            }
        }
        $acceptanceEvidence=$null
        if($Disposition -eq 'PASS') {
            if($proposal.PSObject.Properties['acceptance_contract'] -and $null -ne $proposal.acceptance_contract){
                if(-not $CheckReportPath){throw 'PASS requires -CheckReportPath from this attempt and unchanged artifacts.'}
                $acceptanceEvidence=Invoke-BoundAcceptance 'validate' $proposal.acceptance_contract $BatchId ([int]$proposal.attempt) $CheckReportPath
            } elseif($CheckReportPath){throw 'This batch has no bound contract for validating a check report.'}
            if([string]::IsNullOrWhiteSpace($Verification) -or [string]::IsNullOrWhiteSpace($IndependentEvidence)){throw 'PASS requires actual verification plus independent review/tool evidence; executor report alone is insufficient.'}
            if($Reviewer -match '^(Luna|Terra|executor|worker)$'){throw 'Only the root integrator records final acceptance.'}
        }
        $state = Read-State
        if ($proposal.PSObject.Properties['ready_utc'] -and ([DateTimeOffset]::UtcNow - [DateTimeOffset]$proposal.ready_utc).TotalMinutes -gt $state.warn_after_minutes) { Write-Warning 'Elapsed time exceeded the workflow warning threshold; reassess before further calls.' }
        $reviewedAttempt = [int]$proposal.attempt
        if ($Disposition -eq 'REWORK') {
            if ([int]$proposal.rework_count -ge $state.max_reworks) { throw "The configured rework limit ($($state.max_reworks)) has been reached." }
            $proposal.rework_count = [int]$proposal.rework_count + 1
            $proposal.attempt = [int]$proposal.attempt + 1
            $proposal.approved_by = $null
            $proposal.approved_utc = $null
            $proposal.approval_digest = $null
        }
        $history = @($proposal.review_history)
        $history += [ordered]@{
            disposition = $Disposition; notes = $ReviewNotes; reviewer = $Reviewer
            phase = $(if ($rootTakeover) { 'root_takeover' } else { 'helper_review' })
            verification_evidence = $Verification
            independent_evidence = $IndependentEvidence
            acceptance_evidence = $acceptanceEvidence
            acceptance_level = $(if($acceptanceEvidence){'executed_checks_root_review'}else{'legacy_or_readonly_unstructured'})
            takeover_mode = $(if($rootTakeover){$TakeoverMode}else{$null})
            reviewed_utc = [DateTime]::UtcNow.ToString('o'); attempt = $reviewedAttempt
            rework_count = [int]$proposal.rework_count
        }
        $proposal.review_history = $history
        $proposal.status = $Disposition
        $proposal.disposition = $Disposition
        $proposal.review_notes = $ReviewNotes
        $proposal.reviewer = $Reviewer
        $proposal | Add-Member -NotePropertyName reviewed_utc -NotePropertyValue ([DateTime]::UtcNow.ToString('o')) -Force
        Write-AtomicJson $proposalPath $proposal
        Write-Output "Recorded $Disposition for batch '$BatchId' (reworks: $($proposal.rework_count)/2)."
        if ($Disposition -eq 'ESCALATE') {
            $state.pending_proposal = $BatchId
            Write-AtomicJson (Join-Path $script:RootPath 'chrs.json') $state
        }
        if ($Disposition -in @('PASS', 'BLOCKED')) {
            $state = Read-State
            if ($state.pending_proposal -eq $BatchId) {
                $state.pending_proposal = $null
                Write-AtomicJson (Join-Path $script:RootPath 'chrs.json') $state
            }
        }
    }
}

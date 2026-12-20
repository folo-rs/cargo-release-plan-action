#Requires -Version 7.6
param([Parameter(Mandatory)][string] $Executable)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
Import-Module "$PSScriptRoot/../scripts/Bootstrap.psm1" -Force
Import-Module "$PSScriptRoot/../scripts/Workflow.psm1" -Force
$fixture = Join-Path $env:RUNNER_TEMP "release-plan-consumer-$([guid]::NewGuid())"
$artifacts = Join-Path $env:RUNNER_TEMP "release-plan-artifacts-$([guid]::NewGuid())"
$packageName = "release-plan-action-canary-$([guid]::NewGuid().ToString('N'))"
$originalEnvironment = @{}
foreach ($name in @('GITHUB_WORKSPACE', 'CRP_EXECUTABLE', 'CRP_COMMAND', 'CRP_WORKING_DIRECTORY', 'CRP_RELEASE_HISTORY', 'CRP_MERGE_TARGET', 'CRP_CONFIG', 'CRP_SOURCE', 'CRP_PUBLICATION', 'CRP_OUTPUT', 'CRP_DRY_RUN', 'CRP_BATCHES', 'CRP_DENY_FINDINGS', 'CRP_PLAN', 'CRP_PREPARED', 'CRP_OUTCOMES', 'CRP_REPOSITORY', 'CRP_JOBS', 'CRP_NO_ISSUE')) {
    $originalEnvironment[$name] = [Environment]::GetEnvironmentVariable($name)
}

try {
    # This query must work before a consumer workspace has been created.
    $identity = (Invoke-BootstrapCommand $Executable @('version') | Out-String) | ConvertFrom-Json
    $release = Get-Content "$PSScriptRoot/../release.json" -Raw | ConvertFrom-Json
    if ($identity.tool_version -cne $release.tools.'cargo-release-plan'.version) {
        throw 'Schema query identifies a different executable version.'
    }
    # Exact selected CLI contract; see docs/setup.md, Version selection.
    $schemas = @{ plan = 8; report = 8; prepared = 8; decisions = 2; compatibility = 4; release_context = 2 }
    foreach ($schema in $schemas.GetEnumerator()) {
        if ($identity.schemas.($schema.Key) -ne $schema.Value) {
            throw "Unsupported $($schema.Key) schema in executable identity."
        }
    }
    Write-Output 'Workspace-free schema query verified the selected CLI contract.'

    New-Item (Join-Path $fixture '.cargo') -ItemType Directory -Force | Out-Null
    # A unique unpublished library exercises nonempty registry work without reserving a crate name.
    @"
[package]
name = "$packageName"
version = "0.1.0"
edition = "2024"
include = ["lib.rs"]

[lib]
path = "lib.rs"

[package.metadata.docs.rs]
all-features = true
"@ | Set-Content (Join-Path $fixture 'Cargo.toml')
    '' | Set-Content (Join-Path $fixture 'lib.rs')
    @'
[toolchain]
channel = "1.98.1"
profile = "minimal"
'@ | Set-Content (Join-Path $fixture 'rust-toolchain.toml')
    @'
schema-version = 1
repository = "folo-rs/cargo-release-plan-action"
release-branch = "main"
targets = ["x86_64-unknown-linux-gnu"]
'@ | Set-Content (Join-Path $fixture '.cargo/release_plan.toml')
    Invoke-BootstrapCommand cargo @('+1.98.1', 'generate-lockfile', '--manifest-path', (Join-Path $fixture 'Cargo.toml'))
    Invoke-BootstrapCommand git @('-C', $fixture, 'init', '--quiet', '--initial-branch', 'main')
    Invoke-BootstrapCommand git @('-C', $fixture, 'add', '.')
    Invoke-BootstrapCommand git @('-C', $fixture, '-c', 'user.name=Action canary', '-c', 'user.email=canary@example.invalid', 'commit', '--quiet', '-m', 'Initial fixture')
    # Real context acquisition uses the configured URL, redirected only for this local fixture.
    Invoke-BootstrapCommand git @('-C', $fixture, 'config', "url.$fixture.insteadOf", 'https://github.com/folo-rs/cargo-release-plan-action.git')

    $env:GITHUB_WORKSPACE = $fixture
    $env:CRP_EXECUTABLE = $Executable
    $env:CRP_WORKING_DIRECTORY = '.'
    $env:CRP_RELEASE_HISTORY = Invoke-BootstrapCommand git @('-C', $fixture, 'rev-parse', 'HEAD')
    $env:CRP_MERGE_TARGET = ''
    $env:CRP_CONFIG = '.cargo/release_plan.toml'
    foreach ($command in @('version-readiness', 'check')) {
        $env:CRP_COMMAND = $command
        & "$PSScriptRoot/../scripts/Invoke-ReleasePlan.ps1"
    }
    $env:CRP_COMMAND = 'release-context'
    $json = & "$PSScriptRoot/../scripts/Invoke-ReleasePlan.ps1" | Out-String
    $context = Get-ContextRouting -Json $json -Repository 'folo-rs/cargo-release-plan-action'
    if ($context.release_history -cne $env:CRP_RELEASE_HISTORY -or
        $context.head -cne $env:CRP_RELEASE_HISTORY -or $null -ne $context.merge_target) {
        throw 'Release context did not retain the actual history, source and absent merge target.'
    }

    $history = $env:CRP_RELEASE_HISTORY
    $manifestPath = Join-Path $fixture 'Cargo.toml'
    Invoke-BootstrapCommand git @('-C', $fixture, 'switch', '--quiet', '--create', 'anticipated-parent')
    (Get-Content $manifestPath -Raw).Replace('version = "0.1.0"', 'version = "0.1.1"') | Set-Content $manifestPath
    'pub fn parent_api() {}' | Set-Content (Join-Path $fixture 'lib.rs')
    Invoke-BootstrapCommand cargo @('+1.98.1', 'generate-lockfile', '--offline', '--manifest-path', $manifestPath)
    Invoke-BootstrapCommand git @('-C', $fixture, 'add', '.')
    Invoke-BootstrapCommand git @('-C', $fixture, '-c', 'user.name=Action canary', '-c', 'user.email=canary@example.invalid', 'commit', '--quiet', '-m', 'Parent version')
    'pub fn parent_api() {} pub fn parent_final_api() {}' | Set-Content (Join-Path $fixture 'lib.rs')
    Invoke-BootstrapCommand git @('-C', $fixture, 'add', '.')
    Invoke-BootstrapCommand git @('-C', $fixture, '-c', 'user.name=Action canary', '-c', 'user.email=canary@example.invalid', 'commit', '--quiet', '-m', 'Parent final snapshot')
    $parent = Invoke-BootstrapCommand git @('-C', $fixture, 'rev-parse', 'HEAD')
    Invoke-BootstrapCommand git @('-C', $fixture, 'switch', '--quiet', '--create', 'anticipated-child')
    'pub fn parent_api() {} pub fn parent_final_api() {} pub fn child_api() {}' | Set-Content (Join-Path $fixture 'lib.rs')
    $env:CRP_RELEASE_HISTORY = ''
    $event = @{ pull_request = @{ base = @{ sha = $parent; ref = 'anticipated-parent' } } } | ConvertTo-Json -Depth 4
    $env:CRP_MERGE_TARGET = Get-CheckMergeTarget -EventName pull_request -EventJson $event
    $env:CRP_COMMAND = 'release-context'
    $json = & "$PSScriptRoot/../scripts/Invoke-ReleasePlan.ps1" | Out-String
    $context = Get-ContextRouting -Json $json -Repository 'folo-rs/cargo-release-plan-action'
    if ($context.release_history -cne $history -or $context.merge_target -cne $parent) {
        throw 'Stacked PR context conflated actual main history with its unmerged parent snapshot.'
    }
    $env:CRP_RELEASE_HISTORY = $context.release_history
    $env:CRP_MERGE_TARGET = $context.merge_target
    $env:CRP_COMMAND = 'version-readiness'
    $rejected = $false
    try { & "$PSScriptRoot/../scripts/Invoke-ReleasePlan.ps1" }
    catch {
        $rejected = $true
        Write-Output "Expected child increment requirement: $($_.Exception.Message)"
    }
    if (-not $rejected) { throw 'Changed child source reused its anticipated parent version.' }
    (Get-Content $manifestPath -Raw).Replace('version = "0.1.1"', 'version = "0.1.2"') | Set-Content $manifestPath
    Invoke-BootstrapCommand cargo @('+1.98.1', 'generate-lockfile', '--offline', '--manifest-path', $manifestPath)
    foreach ($command in @('version-readiness', 'check')) {
        $env:CRP_COMMAND = $command
        & "$PSScriptRoot/../scripts/Invoke-ReleasePlan.ps1"
    }
    $env:CRP_COMMAND = 'check-compatibility'
    $env:CRP_DENY_FINDINGS = 'true'
    $env:CRP_PREPARED = ''
    $env:CRP_PLAN = ''
    $env:CRP_OUTPUT = Join-Path $artifacts 'stack-compatibility'
    & "$PSScriptRoot/../scripts/Invoke-ReleasePlan.ps1"
    $stack = Get-Content (Join-Path $env:CRP_OUTPUT 'compatibility.json') -Raw | ConvertFrom-Json
    $stackReport = Get-Content (Join-Path $env:CRP_OUTPUT 'report.json') -Raw | ConvertFrom-Json
    if ($stack.schema_version -ne $schemas.compatibility -or -not $stack.completed -or $stack.findings -or $stack.packages.Count -ne 1 -or
        -not $stack.packages[0].compared -or $stack.packages[0].baseline_version -cne '0.1.1' -or
        $stack.packages[0].PSObject.Properties.Name -notcontains 'required_impact' -or
        $stackReport.schema_version -ne $schemas.report -or $stackReport.release_history -cne $history -or
        $stackReport.merge_target -cne $parent -or $stackReport.packages.Count -ne 1 -or
        $stackReport.packages[0].proc_macro -ne $false -or
        $stackReport.packages[0].PSObject.Properties.Name -notcontains 'public_origins' -or
        $stackReport.packages[0].public_origins.Count -ne 0) {
        throw 'Stack compatibility did not use the same history and final-parent version as readiness.'
    }
    $env:CRP_COMMAND = 'release-context'
    $env:CRP_RELEASE_HISTORY = $parent
    foreach ($target in @($parent, $history)) {
        $env:CRP_MERGE_TARGET = $target
        $json = & "$PSScriptRoot/../scripts/Invoke-ReleasePlan.ps1" | Out-String
        $normalized = Get-ContextRouting -Json $json -Repository 'folo-rs/cargo-release-plan-action'
        if ($normalized.release_history -cne $parent -or $null -ne $normalized.merge_target) {
            throw 'A merge target already in selected history was not normalized to null.'
        }
    }
    Invoke-BootstrapCommand git @('-C', $fixture, 'add', '.')
    Invoke-BootstrapCommand git @('-C', $fixture, '-c', 'user.name=Action canary', '-c', 'user.email=canary@example.invalid', 'commit', '--quiet', '-m', 'Child version')
    Invoke-BootstrapCommand git @('-C', $fixture, 'switch', '--quiet', 'main')
    $env:CRP_RELEASE_HISTORY = $history
    $env:CRP_MERGE_TARGET = ''
    Write-Output 'Actual-history acquisition, anticipated-parent readiness/compatibility and target normalization passed.'

    $env:CRP_COMMAND = 'check-compatibility'
    $env:CRP_DENY_FINDINGS = 'true'
    $env:CRP_PREPARED = ''
    $env:CRP_PLAN = ''
    $env:CRP_OUTPUT = Join-Path $artifacts 'compatibility'
    & "$PSScriptRoot/../scripts/Invoke-ReleasePlan.ps1"
    $compatibility = Get-Content (Join-Path $env:CRP_OUTPUT 'compatibility.json') -Raw | ConvertFrom-Json
    if ($compatibility.schema_version -ne $schemas.compatibility -or -not $compatibility.completed -or
        $compatibility.findings -or $compatibility.packages.Count) {
        throw 'Unchanged source must produce explicit empty compatibility evidence.'
    }
    'pub fn canary_api() {}' | Set-Content (Join-Path $fixture 'lib.rs')
    $env:CRP_OUTPUT = Join-Path $artifacts 'selected-compatibility'
    & "$PSScriptRoot/../scripts/Invoke-ReleasePlan.ps1"
    $comparison = Get-Content (Join-Path $env:CRP_OUTPUT 'compatibility.json') -Raw | ConvertFrom-Json
    if ($comparison.schema_version -ne $schemas.compatibility -or -not $comparison.completed -or $comparison.findings -or
        $comparison.checker -notmatch '0\.50\.0' -or
        $comparison.packages.Count -ne 1 -or -not $comparison.packages[0].compared -or
        $comparison.packages[0].baseline_version -cne '0.1.0' -or
        $comparison.packages[0].PSObject.Properties.Name -notcontains 'required_impact') {
        throw 'Real checker canary must compare changed anchored source with its Git baseline.'
    }

    $libraryManifest = Get-Content $manifestPath -Raw
    $lockfilePath = Join-Path $fixture 'Cargo.lock'
    $libraryLockfile = Get-Content $lockfilePath -Raw
    $newLibraryPath = Join-Path $fixture 'new-library'
    try {
        $libraryManifest.Replace(
            '[package.metadata.docs.rs]',
            "[dependencies]`nnew-library = { path = `"new-library`", version = `"=0.1.0`" }`n`n[workspace]`nmembers = [`".`", `"new-library`"]`n`n[package.metadata.docs.rs]"
        ) | Set-Content $manifestPath -NoNewline
        New-Item $newLibraryPath -ItemType Directory -Force | Out-Null
        @'
[package]
name = "new-library"
version = "0.1.0"
edition = "2024"

[lib]
path = "lib.rs"
'@ | Set-Content (Join-Path $newLibraryPath 'Cargo.toml') -NoNewline
        'pub fn helper() {}' | Set-Content (Join-Path $newLibraryPath 'lib.rs') -NoNewline
        Invoke-BootstrapCommand cargo @('+1.98.1', 'generate-lockfile', '--offline', '--manifest-path', $manifestPath)
        # Changed-package discovery reads Git state, so stage the new package with the other fixture changes.
        Invoke-BootstrapCommand git @('-C', $fixture, 'add', '.')
        $env:CRP_OUTPUT = Join-Path $artifacts 'unanchored-compatibility'
        & "$PSScriptRoot/../scripts/Invoke-ReleasePlan.ps1"
        $unanchored = Get-Content (Join-Path $env:CRP_OUTPUT 'compatibility.json') -Raw | ConvertFrom-Json
        $unanchoredNewLibrary = @($unanchored.packages | Where-Object { $_.name -ceq 'new-library' })
        $unanchoredAnchored = @($unanchored.packages | Where-Object { $_.name -ceq $packageName })
        if ($unanchored.schema_version -ne $schemas.compatibility -or -not $unanchored.completed -or
            $unanchored.findings -or $unanchored.packages.Count -ne 2 -or $unanchoredNewLibrary.Count -ne 1 -or
            $unanchoredAnchored.Count -ne 1 -or -not $unanchoredAnchored[0].compared -or
            $unanchoredNewLibrary[0].compared -or
            $unanchoredNewLibrary[0].PSObject.Properties.Name -notcontains 'required_impact' -or
            $null -ne $unanchoredNewLibrary[0].required_impact -or
            $null -ne $unanchoredNewLibrary[0].baseline_version -or
            $unanchoredNewLibrary[0].not_compared_reason -cne 'no-baseline') {
            throw 'Unanchored comparison must preserve the explicit no-baseline contract.'
        }
    }
    finally {
        $libraryManifest | Set-Content $manifestPath -NoNewline
        $libraryLockfile | Set-Content $lockfilePath -NoNewline
        Invoke-BootstrapCommand git @('-C', $fixture, 'reset', '--quiet', '--', '.')
        if (Test-Path -LiteralPath $newLibraryPath) {
            Remove-Item -LiteralPath $newLibraryPath -Recurse -Force
        }
    }

    # Unsupported macro targets need explicit exclusion evidence, not a fabricated comparison.
    $libraryManifest.Replace('[lib]', "[lib]`nproc-macro = true") | Set-Content $manifestPath -NoNewline
    '' | Set-Content (Join-Path $fixture 'lib.rs')
    $env:CRP_OUTPUT = Join-Path $artifacts 'macro-compatibility'
    & "$PSScriptRoot/../scripts/Invoke-ReleasePlan.ps1"
    $macro = Get-Content (Join-Path $env:CRP_OUTPUT 'compatibility.json') -Raw | ConvertFrom-Json
    $macroReport = Get-Content (Join-Path $env:CRP_OUTPUT 'report.json') -Raw | ConvertFrom-Json
    if ($macro.schema_version -ne $schemas.compatibility -or -not $macro.completed -or $macro.findings -or
        $macro.packages.Count -ne 1 -or $macro.packages[0].compared -or
        $macro.packages[0].not_compared_reason -cne 'unsupported-proc-macro' -or
        $null -ne $macro.packages[0].baseline_version -or $null -ne $macro.packages[0].required_impact -or
        $macroReport.schema_version -ne $schemas.report -or $macroReport.packages.Count -ne 1 -or
        $macroReport.packages[0].proc_macro -ne $true -or $macroReport.packages[0].consumer_contract -ne $true) {
        throw 'Unsupported macro comparison must preserve public-contract identity and an explicit unavailable reason.'
    }
    $libraryManifest | Set-Content $manifestPath -NoNewline
    '' | Set-Content (Join-Path $fixture 'lib.rs')

    $env:CRP_COMMAND = 'check'
    $env:CRP_CONFIG = '.cargo/missing.toml'
    $rejected = $false
    try {
        & "$PSScriptRoot/../scripts/Invoke-ReleasePlan.ps1"
    }
    catch {
        $rejected = $true
        Write-Output "Expected missing-config rejection: $($_.Exception.Message)"
    }
    if (-not $rejected) { throw 'Configured check accepted a missing configuration.' }
    $env:CRP_COMMAND = 'prepare-publish'
    $env:CRP_CONFIG = '.cargo/release_plan.toml'
    $env:CRP_SOURCE = $env:CRP_RELEASE_HISTORY
    $env:CRP_OUTPUT = Join-Path $artifacts 'publication.json'
    & "$PSScriptRoot/../scripts/Invoke-ReleasePlan.ps1"
    $publication = Get-Content $env:CRP_OUTPUT -Raw | ConvertFrom-Json
    if ($publication.id -cnotmatch '^[0-9a-f]{64}$' -or
        $publication.publication.source -cne $env:CRP_SOURCE -or
        $publication.publication.workspace_manifest -cne 'Cargo.toml' -or
        $publication.publication.packages.Count -ne 1 -or
        $publication.publication.packages[0].name -cne $packageName) {
        throw 'Publication envelope does not identify the selected source and fixture package.'
    }
    $digest = (Get-FileHash $env:CRP_OUTPUT).Hash
    & "$PSScriptRoot/../scripts/Invoke-ReleasePlan.ps1"
    if ((Get-FileHash $env:CRP_OUTPUT).Hash -cne $digest) {
        throw 'Repeated preparation changed immutable publication intent.'
    }
    if ($env:ACTIONS_ID_TOKEN_REQUEST_TOKEN -or $env:ACTIONS_ID_TOKEN_REQUEST_URL -or
        $env:CARGO_REGISTRIES_CRATES_IO_TOKEN -or $env:CARGO_REGISTRY_TOKEN) {
        throw 'The registry dry-run canary must not receive publication credentials or OIDC authority.'
    }
    $intent = $env:CRP_OUTPUT
    $env:CRP_COMMAND = 'publish-registry'
    $env:CRP_PUBLICATION = $intent
    $env:CRP_OUTPUT = Join-Path $artifacts 'registry-attempt-1.json'
    $env:CRP_DRY_RUN = 'true'
    Write-Output 'Checking live crates.io sparse-index availability with publish-registry --dry-run; no upload authority is present.'
    & "$PSScriptRoot/../scripts/Invoke-ReleasePlan.ps1"
    $outcome = Get-Content $env:CRP_OUTPUT -Raw | ConvertFrom-Json
    if ($outcome.schema_version -ne 1 -or $outcome.publication_id -cne $publication.id -or
        $outcome.phase -cne 'registry' -or $outcome.dry_run -ne $true -or
        $outcome.complete -ne $false -or $outcome.packages.Count -ne 1 -or
        $outcome.packages[0].name -cne $packageName -or
        $outcome.packages[0].version -cne '0.1.0' -or
        $outcome.packages[0].state -cne 'would_publish' -or $outcome.errors.Count -ne 0) {
        throw 'Nonempty registry dry-run did not preserve the expected incomplete outcome contract.'
    }
    $outcomeDigest = (Get-FileHash $env:CRP_OUTPUT).Hash
    $rejected = $false
    try {
        & "$PSScriptRoot/../scripts/Invoke-ReleasePlan.ps1"
    }
    catch {
        $rejected = $true
        Write-Output "Expected reused-outcome rejection: $($_.Exception.Message)"
    }
    if (-not $rejected -or (Get-FileHash $env:CRP_OUTPUT).Hash -cne $outcomeDigest) {
        throw 'Registry retry did not preserve its prior outcome.'
    }
    $env:CRP_PUBLICATION = Join-Path $artifacts 'missing-publication.json'
    $env:CRP_OUTPUT = Join-Path $artifacts 'registry-invalid-input.json'
    $rejected = $false
    try {
        & "$PSScriptRoot/../scripts/Invoke-ReleasePlan.ps1"
    }
    catch {
        $rejected = $true
        Write-Output "Expected missing-publication rejection: $($_.Exception.Message)"
    }
    if (-not $rejected -or (Test-Path $env:CRP_OUTPUT)) {
        throw 'Missing registry input must not become an empty-work outcome.'
    }
    $env:CRP_PUBLICATION = $intent
    $env:CRP_OUTPUT = Join-Path $artifacts 'registry-dirty-source.json'
    '// Modified source must fail before registry work.' | Set-Content (Join-Path $fixture 'lib.rs')
    $rejected = $false
    try {
        & "$PSScriptRoot/../scripts/Invoke-ReleasePlan.ps1"
    }
    catch {
        $rejected = $true
        Write-Output "Expected source-mismatch rejection: $($_.Exception.Message)"
    }
    if (-not $rejected) { throw 'Registry dry-run accepted source differing from its intent.' }
    $failed = Get-Content $env:CRP_OUTPUT -Raw | ConvertFrom-Json
    if ($failed.publication_id -cne $publication.id -or $failed.complete -ne $false -or
        $failed.dry_run -ne $true -or $failed.errors.Count -eq 0) {
        throw 'Failed registry attempt did not retain its linked outcome.'
    }
    '' | Set-Content (Join-Path $fixture 'lib.rs')
    if ((Get-FileHash $intent).Hash -cne $digest) {
        throw 'Registry operations changed immutable publication intent.'
    }
    $env:CRP_COMMAND = 'publish-github'
    $env:CRP_OUTPUT = Join-Path $artifacts 'github/outcome.json'
    $env:CRP_BATCHES = Join-Path $artifacts 'batches'
    $rejected = $false
    try { & "$PSScriptRoot/../scripts/Invoke-ReleasePlan.ps1" }
    catch {
        $rejected = $true
        Write-Output "Expected incomplete-registry prerequisite: $($_.Exception.Message)"
    }
    if (-not $rejected) { throw 'GitHub reconciliation accepted an unpublished registry prerequisite.' }
    $github = Get-Content $env:CRP_OUTPUT -Raw | ConvertFrom-Json
    if ($github.complete -or -not $github.dry_run -or $github.batches.Count) {
        throw 'GitHub dry-run did not preserve the registry prerequisite.'
    }
    $env:CRP_COMMAND = 'publish-report'
    $env:CRP_REPOSITORY = 'folo-rs/cargo-release-plan-action'
    $env:CRP_OUTCOMES = $artifacts
    $env:CRP_JOBS = Join-Path $artifacts 'jobs.json'
    $env:CRP_NO_ISSUE = 'true'
    $env:CRP_OUTPUT = Join-Path $artifacts 'incomplete-report.md'
    '{"prepare":"success","registry":"success","github":"failure","binaries":"skipped"}' | Set-Content $env:CRP_JOBS
    $rejected = $false
    try { & "$PSScriptRoot/../scripts/Invoke-ReleasePlan.ps1" }
    catch {
        $rejected = $true
        Write-Output "Expected incomplete report: $($_.Exception.Message)"
    }
    if (-not $rejected -or -not (Test-Path $env:CRP_OUTPUT)) { throw 'Incomplete reporting must fail and still write Markdown.' }
    $env:CRP_PUBLICATION = Join-Path $artifacts 'unavailable-publication.json'
    $env:CRP_OUTPUT = Join-Path $artifacts 'missing-intent-report.md'
    $rejected = $false
    try { & "$PSScriptRoot/../scripts/Invoke-ReleasePlan.ps1" }
    catch { $rejected = $true }
    if (-not $rejected -or -not (Test-Path $env:CRP_OUTPUT)) { throw 'Unavailable intent must still produce an incomplete report.' }

    # Empty work exercises successful phase/report wiring without network writes or OIDC.
    $cargoManifest = Join-Path $fixture 'Cargo.toml'
    (Get-Content $cargoManifest -Raw).Replace('edition = "2024"', "edition = `"2024`"`npublish = false") | Set-Content $cargoManifest
    Invoke-BootstrapCommand git @('-C', $fixture, 'add', 'Cargo.toml')
    Invoke-BootstrapCommand git @('-C', $fixture, '-c', 'user.name=Action canary', '-c', 'user.email=canary@example.invalid', 'commit', '--quiet', '-m', 'Private fixture')
    $env:CRP_SOURCE = Invoke-BootstrapCommand git @('-C', $fixture, 'rev-parse', 'HEAD')
    $env:CRP_COMMAND = 'prepare-publish'
    $env:CRP_OUTPUT = Join-Path $artifacts 'private/publication.json'
    & "$PSScriptRoot/../scripts/Invoke-ReleasePlan.ps1"
    $env:CRP_PUBLICATION = $env:CRP_OUTPUT
    $empty = Get-Content $env:CRP_PUBLICATION -Raw | ConvertFrom-Json
    if ($empty.publication.packages.Count) { throw 'Private fixture must contain no publishable requests.' }
    $env:CRP_DRY_RUN = 'false'
    $env:CRP_COMMAND = 'publish-registry'
    $env:CRP_OUTPUT = Join-Path $artifacts 'private/registry/outcome.json'
    & "$PSScriptRoot/../scripts/Invoke-ReleasePlan.ps1"
    $env:CRP_COMMAND = 'publish-github'
    $env:CRP_OUTPUT = Join-Path $artifacts 'private/github/outcome.json'
    $env:CRP_BATCHES = Join-Path $artifacts 'private/batches'
    & "$PSScriptRoot/../scripts/Invoke-ReleasePlan.ps1"
    $env:CRP_COMMAND = 'publish-report'
    $env:CRP_OUTPUT = Join-Path $artifacts 'private/report.md'
    $env:CRP_OUTCOMES = Join-Path $artifacts 'private'
    '{"prepare":"success","registry":"success","github":"success","binaries":"skipped"}' | Set-Content $env:CRP_JOBS
    & "$PSScriptRoot/../scripts/Invoke-ReleasePlan.ps1"
    if ((Get-Content $env:CRP_OUTPUT -Raw) -notmatch 'Release complete') { throw 'Empty publication did not report completion.' }
    $status = Invoke-BootstrapCommand git @('-C', $fixture, 'status', '--porcelain')
    if ($status) { throw "Read-only action operations changed the fixture: $status" }
    Write-Output 'Read-only command canary passed context, compatibility, preparation, registry, GitHub prerequisite and final reporting.'
}
finally {
    foreach ($entry in $originalEnvironment.GetEnumerator()) {
        [Environment]::SetEnvironmentVariable($entry.Key, $entry.Value)
    }
    if (Test-Path -LiteralPath $fixture) {
        Remove-Item -LiteralPath $fixture -Recurse -Force
    }
    if (Test-Path -LiteralPath $artifacts) {
        Remove-Item -LiteralPath $artifacts -Recurse -Force
    }
}

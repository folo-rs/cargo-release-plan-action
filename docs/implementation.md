# Implementation

## Bootstrap boundary

GitHub-owned orchestration lives in YAML and a small PowerShell bootstrap.
Cargo release-policy parsing, reconciliation and rendered reports belong in the
`cargo-release-plan` executable rather than in a second shell implementation.
The action repository's independent tag/release lifecycle uses PowerShell, Git
and GitHub CLI without invoking Cargo publication.

The composite passes its complete input object to the bootstrap's preparation
stage. One command-to-input table rejects nondefault command-specific values
before installation settings, cache access or execution. Empty values and normal
composite defaults are not evidence that an unrelated operation was requested.
Shared installation inputs remain common to every root command. The invocation
adapter retains the selected operation's existing required-value checks; internal
workflow steps supply their invocation environment directly rather than inferring
action inputs from ambient `CRP_*` variables.

## Exact reusable-workflow source

`action-source.yml` is a private reusable workflow called using a relative
workflow reference. GitHub selects it at the enclosing workflow's commit.
Before any action-owned file can execute, its inline bootstrap queries
`GET /repos/{owner}/{repo}/actions/runs/{run_id}/attempts/{attempt}` with the
caller's read-only token. It selects the exact action-source workflow path from
`referenced_workflows` and requires one unique, full commit SHA.

The attempt endpoint matters on reruns: a whole-run rerun can resolve a moving
reference again, whereas failed-job reruns retain the original called workflow.
The caller's `github.sha` and `github.workflow_ref` describe the caller and are
not evidence of the called action's revision. Neither a mutable-ref lookup nor
OIDC is a fallback when attempt metadata is missing.

Downstream jobs check out the public action repository at the resolved SHA with
persisted credentials disabled and call its composite through a local path.
Multiple action revisions in the same run are rejected if their source metadata
is ambiguous; the bootstrap does not guess which call it is serving.

References:

- [Workflow run attempts](https://docs.github.com/en/rest/actions/workflow-runs#get-a-workflow-run-attempt)
- [Reusing workflows and rerun behavior](https://docs.github.com/en/actions/how-tos/reuse-automations/reuse-workflows)

## Evidence

`ActionSource.Tests.ps1` extracts and executes the inline bootstrap itself.
Fixtures cover caller/source separation, SHA and tag spellings, nested calls,
repeated and ambiguous identities, missing metadata, API errors and attempts.
These are unit fixtures, not evidence that GitHub resolves a tag in a particular
way.

`identity.yml` is the read-only hosted canary. It checks out the resolved action,
executes an action from that checkout, compares its Git commit with the expected
SHA and writes caller/action identities to the job summary. Its optional
first-attempt failure exists solely to exercise rerun behavior. It requests no
OIDC, repository write or publication permission.

## Installation

The composite first validates its command and selects an installation root.
Released modes require the root `release.json`; its SHA-256 digest, installation
method, runner OS and architecture form the installed-executable cache key. There are no prefix
restore keys. Cache hits still verify the selected executable's exact version.
The release manifest carries `schema_version`, independent `action_version`,
`install_toolchain`, `cargo_binstall_version` and exact versions under `tools`.

The platform table uses latest hosted image aliases where they preserve native
architecture, with architecture-specific Linux and Windows ARM64 exceptions.
Consumer native routing and published-installation matrices read this table.
The source canary mirrors its runners and keeps controller transfer and external
checker exercises on the Linux x64 leg. Installation selects targets from runner
OS/architecture, and published acceptance rejects a mismatched native target;
neither selection depends on an OS image version.

Source mode uses a distinct installation root and never invokes the executable
cache. Cargo metadata supplies the selected package version for executable
verification, and `cargo install --path --locked --force` rebuilds from the
selected checkout even if its declared version matches an existing binary.
The source canary denies Rust warnings during this locked build. The bootstrap
explicitly selects the installation compiler; consumer rustup overrides cannot
silently select an older compiler.

The read-only installation canary invokes the standalone `version` command
before creating its consumer workspace and checks the supported schema inventory.
It verifies compatibility schema 4 with `required_impact` alongside the source-bound
schema-8 report, including defining-type origins, procedural-macro identity and
explicit `no-baseline` and `unsupported-proc-macro` reasons with null comparison
impacts. The macro fixture retains a public consumer contract so exclusion cannot
pass merely by declaring the package private.
Short `--version` probes and the root action's `version` command keep their
executable-identity role; schema discovery does not replace exact installation
pins or introduce runtime schema conversion.

The published-source path uses `cargo install --version =<version> --locked`.
The binstall path installs its exact installer and permits normal archive or
source fallback into the same isolated `--root`. A shared bootstrap helper runs
the exact manifest-selected `cargo install cargo-binstall` command and retries it
once only after the first attempt fails. The retry remains blocking, so a second
failure stops both controller and external-checker installation. A successful
initial attempt does not run the retry.
Published-archive acceptance must separately disable source
fallback and use a clean root. The required published-installation workflow derives
both methods for every non-macOS target directly from `release.json`. Each leg
checks native runner identity, uses a unique installation root without executable
caches, checks executable/schema/command contracts and stages a native batch
without uploads. The Linux published-source leg additionally installs the external
checker and runs the complete offline consumer fixture. Unit-test manifest
fixtures do not satisfy that acceptance gate.

The standalone `macos-advisory.yml` runs macOS tests and calls the same native
source/published installation helpers as the required Linux/Windows workflows.
No required aggregate depends on the macOS workflow, so queued macOS validation
does not delay those gates. The Linux archive leg independently downloads the
exact macOS archive with `crate-meta-data` only. `publish-action.yml` separately
requires native macOS installation before publication. See the
[advisory policy](setup.md#advisory-macos-validation) for agent expectations.

## Offline invocation

`version-readiness` forwards `check` with the selected manifest, immutable actual
release history, optional merge target and GitHub diagnostic format. It
deliberately omits publication configuration.
The `check` action operation additionally passes one workspace-relative `--config`
path. Rust owns parsing and validating that file. The action does not infer
success from diagnostic text or hide the executable's failure.

Both operations are offline checks, not a replacement for the external
compatibility checker in the full pull-request gate.

The root `release-history` input maps to `--release-history`; `merge-target` maps
independently to `--merge-target`. The CLI remains responsible for captured-input
combinations and Git relationships; the action does not add an ancestry or
release resolver.

## Publication preparation

`prepare-publish` forwards the explicit immutable `source`, workspace-relative
configuration and `output` destination to the installed controller. It runs from
the selected release checkout, independently of `source-path` used to install the
controller. Rust acquires release-branch history, validates the clean source and
creates or verifies the immutable publication file. The action does not parse
its human summary, fetch branch tips or rewrite its JSON.
GitHub-facing invocations export `github.token` as `GH_TOKEN` for their scoped
operations. Installation and offline invocation do not receive this credential
from the action.

The hosted consumer canary uses a disposable, tracked Cargo library and
repository-local Git URL rewriting to exercise the real read-only fetch and
preparation path. It checks envelope source linkage, unchanged output on repeated
preparation and a clean source afterward, without contacting a registry writer
or receiving OIDC authority.

## Publishing identity probe

The public `identity-probe.yml` workflow builds or installs the controller without
OIDC and requires a manual caller invocation before installing that controller.
A tar artifact preserves its executable mode and exact executable version
across jobs. The probe downloads that artifact by its exact ID, verifies the
application version and invokes the workspace-free identity command. Only this
job has `id-token: write` and the optional publishing environment. It performs no
source compilation or package upload. The platform's caller identity remains
the consumer workflow, including when this workflow is invoked from `release.yml`.

## Registry invocation

`publish-registry` forwards `publish registry`, the immutable publication path,
the original source manifest and a new outcome path. A canonical `dry-run`
boolean controls only the CLI's `--dry-run` switch. The bootstrap does not query
registry state, select package work or reinterpret exit status. Rust owns source
validation, Cargo ordering, OIDC exchange, credential cleanup and outcome creation.

The same immutable publication passes to each attempt. Outcomes are separate
files, and an error may leave either a failed outcome or no outcome if input
validation could not establish its identity. The adapter never creates a
substitute receipt, deletes a failed receipt or converts failure into a success.
A dry-run outcome is deliberately incomplete even when the invocation succeeds.

The source canary runs only dry-run registry operations with no OIDC or
publication credentials. It queries the real crates.io sparse index for a
uniquely named fixture package, checks `would_publish` without completion,
verifies that retry cannot overwrite an existing outcome and distinguishes
missing input from a valid failed-attempt receipt. No live upload or credential
exchange is part of this action-side proof.

## Reusable job graphs

`check.yml` resolves configured release history through the installed controller,
checks versions and publication inputs, then invokes `check-compatibility` with
the same immutable history/target pair and `--deny-findings`. Rust captures and
verifies the actual source for that comparison. Fork pull requests use ordinary
read-only execution, never `pull_request_target`.

Context schema 2 supplies `release_history` and nullable `merge_target` alongside
the existing source, repository and concurrency identities. The routing helper
checks their representation and caller identity, without interpreting ancestry.
The workflow forwards the normalized target, including its absence, rather than
reusing the raw event target after context resolution. The publication workflow
uses the same context-v2 reader for source and lock routing without a PR target.

The small event adapter reads `pull_request.base.sha` for PRs and
`merge_group.base_sha` for queue groups as target proposals. It does not inspect
branch names, group membership, commits or GitHub APIs. Push, schedule and manual
checks supply no target and fetch configured history by default. The optional
shared `release-history` input is for a caller-owned known history commit, never
an automatically selected candidate HEAD. Rust removes targets equal to or
ancestral to release history, projects a descendant snapshot as one anticipated
unit, and rejects divergent stale targets.

Compatibility still executes after a readiness failure when tool, context and
setup prerequisites succeeded. The readiness failure is not masked.
The existing read-only canary also exercises a real multi-commit anticipated
parent and child: it preserves actual branch history, requires the child's own
version movement, compares against the final parent snapshot and observes
core-provided null normalization for targets already in selected history.

`release.yml` captures source and the Rust-generated workspace concurrency group.
Its calling job holds `queue: max` with cancellation disabled around the complete
nested `_release.yml` execution. Phase jobs do not acquire separate locks.
`source` is an optional immutable recovery override, never a missing-artifact
fallback. Each new invocation captures its own intent. A separate invocation
checkout remains at `github.sha` for source-mode controller installation,
including historical-source recovery; `source` only selects release content.

The read-only context job installs the Linux controller once and transfers it by
exact artifact ID. Registry and GitHub/report jobs restore that controller instead
of compiling source with OIDC authority. Native binary slots install their own
platform controller only when their routing receipt requests a batch.

Preparation uploads one immutable manifest per workspace/run. Reruns require and
verify that artifact rather than rebuilding intent from current main. Registry
success is a hard dependency for GitHub reconciliation. Reconciliation retains
its failure status but uploads its partial outcome and valid frozen batches.

Native routing slots come from the release manifest's fixed supported platform
table, not from a potentially empty first-attempt batch output. This ensures a
failed reconciliation retry schedules newly unblocked targets. Each slot selects
its current batch from the exact producer artifact, validating only routing
linkage; Rust verifies the batch content identity and actual tag sources.
No-batch slots do no controller install, consumer checkout or compilation.

Attempt-qualified outcomes use distinct artifact names and retain `outcome.json`
inside separate download directories. The final reporter receives actual
`needs` result strings plus all retained receipts. A failed artifact download is
not treated as complete evidence; missing or unreadable intent remains explicit.
Only reporter download steps may continue after errors so Rust can emit the
incomplete report. No publishing phase uses `continue-on-error`.
Receipts identify themselves in their contents; the reporter does not derive
identity from directory names, including when a single downloaded artifact is
extracted at the download root.

The fixed optional consumer setup action runs before Cargo verification/build
operations. It must not modify source. CRP owns in-process ZIP creation for native
release archives; the action supplies no external ZIP-tool bootstrap. The native
canary checks the staged ZIP/checksum pair without an external archiver.
Controller transfer still uses tar artifacts to preserve executable permissions;
that transport and binstall's distribution extraction are independent of release
ZIP creation.

The pinned actionlint predates GitHub's supported `concurrency.queue` property.
Only its exact unsupported-key diagnostic is excluded. Unit tests assert
`queue: max` plus noncancellation and a read-only hosted scheduling fixture
exercises nested queued executions and partial-result artifact routing.

All same-run artifact consumers use `ArtifactPreflight.psm1` through the private
artifact-download action, then transfer archives with the pinned official
`actions/download-artifact`. The preflight reads the complete authenticated run
inventory for exact IDs, names and patterns, matching the official action's
authenticated selector path. It retries absent artifacts and recognized transient
metadata statuses within one bounded budget, while 401, 403, 410, expired
artifacts and statusless transport errors remain visible. The official action
owns archive transfer, digest verification and extraction. Both transfer attempts
use the immutable IDs selected by the preflight. A single ID uses the default
same-run artifact service; multiple IDs use the authenticated run inventory
because the same-run service can expose a narrower set.
The preflight uses a twelve-attempt budget with five-second delays and a
thirty-second timeout on each metadata request.

After a failed transfer, the job uses its own token to GET each selected archive
endpoint without following or logging the signed redirect. It retries transient
statuses with the metadata retry limits per artifact. A redirect authorizes the
next transfer attempt; it does not prove that the archive bytes are readable.
If a single ID persistently returns 404, the final transfer retries the same-run
service instead: the job cannot distinguish propagation delay from masked REST
access denial. Each attempt extracts into its own temporary directory; the job
moves only the completed transfer into the consumer's directory. For a selection
of multiple receipts, a successful download must contain exactly the artifact
directories named by the frozen IDs. A partial first transfer triggers recovery;
a partial retry never reaches the report. Other permanent
errors and failed final transfers remain failures.

Pattern consumers derive their expected count from successful, explicitly named
upload steps across every run attempt. The helper normalizes reusable-workflow job
prefixes and includes the release scope in each producer-step name, so unrelated
workflow invocations cannot inflate the expected count. It deduplicates reused
successful job copies by scoped execution identity and timestamps; a genuinely
rerun producer increases the count while an untouched producer does not. The
final reporter may continue after the optional evidence transfer fails, but
normal controller and publication paths preserve the exhausted-budget failure.

## Action version readiness and reconciliation

`Release.psm1` and `Publish-Release.ps1` implement the independent action release
boundary, adapted from the MIT-licensed
[benchmark action publisher](https://github.com/folo-rs/cargo-bench-history-action/tree/bb5159af77ed8827eadee9c20e2d9fc369e4fb95).
They do not parse Cargo manifests or implement CRP policy.

Action validation compares the candidate's release-bearing Git tree and
`action_version` with fetched main on pull requests or recovery validation.
Main pushes use the event's previous main commit. An absent baseline manifest
permits first publication. A pending feature increment is not compared against
its own predecessor. Existing full-version tags always constrain contents.
Runtime scripts, private actions and consumer workflows default to release-bearing;
only explicitly listed internal CI/publisher files are exempt. In particular,
consumer `release.yml` is release-bearing and `publish-action.yml` is internal.

The self-publisher runs only for this repository's main push or recovery dispatch.
Its read-only prerequisite repeats published installation at `github.sha`.
Only the dependent publication job has `contents: write` and persisted checkout
credentials. That job serializes through `queue: max` without cancellation,
refreshes the remote tag set and repeats version/content readiness before writes.

Reconciliation selects an existing equivalent immutable tag's original commit,
or the tested commit for a new version. It looks up releases with pagination,
rejects draft/prerelease conflicts, pushes the full tag without force, creates
missing generated release notes, then conditionally advances the major reference.
The major comparison is numeric and its force-with-lease uses the tag object
rather than a peeled commit, including for annotated tags. An older queued run
cannot regress a newer major pointer. GitHub API failures and failed writes
remain visible; retries refresh state and complete only missing work.

In-process release tests exercise policy and failure ordering. Integration tests
use real temporary Git repositories, a local bare remote and process exit
propagation, mocking only the GitHub API boundary. They cover first publication,
conflicts, partial retry, CI-only identity retention and out-of-order/leased major
updates. They do not publish against GitHub.

# PS.GitHub

[![ci](https://github.com/jjohns-dev/PS.GitHub/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/jjohns-dev/PS.GitHub/actions/workflows/ci.yml)
[![License](https://img.shields.io/badge/license-MIT-blue.svg)](https://github.com/jjohns-dev/PS.GitHub/blob/main/LICENSE)
[![PowerShell](https://img.shields.io/badge/PowerShell-7.4%2B-blue?logo=powershell&logoColor=white)](https://github.com/PowerShell/PowerShell)
[![GitHub release](https://img.shields.io/github/v/release/jjohns-dev/PS.GitHub)](https://github.com/jjohns-dev/PS.GitHub/releases/latest)

Portable PowerShell helpers wrapping the [`gh` CLI](https://cli.github.com/)
and the [GitHub REST API](https://docs.github.com/rest). Deliberately narrow:
the module targets a curated set of recurring pain points that always-on
author-time guidance cannot prevent, because the mistakes involve stateful
side effects that outlive the author's attention span.

See the [ADRs](https://github.com/jjohns-dev/PS.GitHub/tree/main/docs/adr) for architectural decisions and the closed [tracking issue #1](https://github.com/jjohns-dev/PS.GitHub/issues/1) for the original design rationale. Release notes are on the [releases page](https://github.com/jjohns-dev/PS.GitHub/releases).

## What it prevents

| Class of mistake | Helper |
|---|---|
| Orphaned temp body files after `gh --body-file` writes | `New-GhBody` (`-ScriptBlock` wrapper — cleanup impossible to forget) |
| Missing OAuth scopes surfacing as opaque HTTP 404s on `.github/workflows/*`, org-roles, or security-configuration writes | `Test-GhAuthScope` (preflight with exact remediation string on miss) |
| Tag-object SHA vs. commit SHA confusion when pinning GitHub Actions | `Resolve-GhCommitSha` (`/commits/{ref}` by default; `-CrossCheck` warns on disagreement) |
| Unsigned CI commits rejected by a verified-signature ruleset | `New-GhSignedCommit` (GitHub-signed commit via GraphQL `createCommitOnBranch`; single clean commit off the base tip) |
| PATs silently expiring and breaking a workflow opaquely | `Get-GhTokenExpiration` (side-effect-free probe returning `{ HasExpiration; ExpiresAt; DaysRemaining }`) |
| Native-command exit handling, silent 404 for optional resources, empty 204 short-circuit, pagination flatten, `string[]` boundary normalization | `Invoke-GhApi` (foundation wrapper the other helpers build on) |

Explicit non-goals are documented in
[`docs/adr/0003-rejected-function-scope.md`](https://github.com/jjohns-dev/PS.GitHub/blob/main/docs/adr/0003-rejected-function-scope.md).

## Requirements

- PowerShell **7.4** or later (Core edition).
- The `gh` CLI on `PATH`, authenticated via `gh auth login`. Scope
  requirements are endpoint-specific and enforced by `Test-GhAuthScope` at
  the point of use.

## Install

**From the [PowerShell Gallery](https://www.powershellgallery.com/packages/PS.GitHub)** (from `v0.4.1`):

```powershell
Install-PSResource -Name PS.GitHub -Scope CurrentUser
# or, with PowerShellGet 2.x:
Install-Module -Name PS.GitHub -Scope CurrentUser
```

**From a GitHub release (with [`SecurityTools`](https://github.com/jjohns-dev/SecurityTools)):**
`Install-GitHubModule` consumes the release-workflow output directly —
it fetches the latest release, downloads the `PS.GitHub-vX.Y.Z.zip` asset,
extracts it to your module path, and unblocks the files:

```powershell
# Requires SecurityTools:
# https://github.com/jjohns-dev/SecurityTools
Install-GitHubModule -Account 'jjohns-dev' -Repository 'PS.GitHub'
```

**From a clone:** import the manifest directly:

```powershell
git clone https://github.com/jjohns-dev/PS.GitHub.git
Import-Module ./PS.GitHub/PS.GitHub.psd1
```

In CI (GitHub Actions), install from the Gallery and pin the version:

```yaml
- shell: pwsh
  run: |
    Install-PSResource -Name PS.GitHub -Version 0.4.1 -Scope CurrentUser -TrustRepository
    Import-Module PS.GitHub
```

## Quickstart

```powershell
# Wrapped gh api with silent-404 and pagination flatten.
$repos = Invoke-GhApi -Path 'orgs/my-org/repos' -Paginate

# Author a GitHub body without hard-wrapping and without leaking temp files.
$body = @(
    'First paragraph. This will wrap in GitHub UI on its own; do not hard-wrap in source.'
    ''
    'Second paragraph.'
) -join "`n"

New-GhBody -Text $body -ScriptBlock {
    param($path)
    gh issue create --repo my-org/my-repo --title 'Example' --body-file $path
}

# Caller variables are already in scope inside -ScriptBlock -- do not use
# $using:, which is only valid in remoting contexts and fails at invoke
# time here. Pass loop/context variables in explicitly via -ArgumentList
# instead of relying on closure capture:
foreach ($n in $issueNumbers) {
    New-GhBody -Text $body -ArgumentList $n -ScriptBlock {
        param($path, $issueNumber)
        gh issue comment $issueNumber --body-file $path
    }
}

# Preflight OAuth scope before a write that would 404 without it.
Test-GhAuthScope -RequiredScope 'workflow'

# Resolve a tag to a commit SHA for Actions pinning.
$sha = Resolve-GhCommitSha -Owner actions -Repo checkout -Ref v6.0.3

# Write a GitHub-signed commit (satisfies a verified-signature ruleset).
# NOTE: this REPLACES HeadBranch with one commit off BaseBranch; anything
# previously on HeadBranch is discarded.
$commit = @{
    NameWithOwner = 'my-org/my-repo'
    BaseBranch    = 'main'
    HeadBranch    = 'automation/baseline'
    Headline      = 'chore(baseline): refresh (auto)'
    Addition      = @{ Path = 'baseline/data.json'; LiteralPath = './data.json' }
}
$oid = New-GhSignedCommit @commit

# Line endings are committed as-is (no autocrlf / .gitattributes). CRLF text
# triggers a warning; add -NormalizeLineEndings to convert CRLF to LF.

# Check the authenticated token's expiration (no side effects; caller decides).
$exp = Get-GhTokenExpiration
if ($exp.HasExpiration -and $exp.DaysRemaining -le 30) {
    Write-Warning ('Token expires in {0} days (on {1:yyyy-MM-dd}).' -f $exp.DaysRemaining, $exp.ExpiresAt)
}
```

## Cross-cutting behavior

Every public function honors five rules — see
[`AGENTS.md`](https://github.com/jjohns-dev/PS.GitHub/blob/main/AGENTS.md#cross-cutting-rules-every-public-function-honors)
for the full statement and rationale:

1. Isolates `$PSNativeCommandUseErrorActionPreference` inside its own scope
   so a caller with strict native-error handling cannot short-circuit the
   wrapper's exit-code logic.
   ([ADR 4](https://github.com/jjohns-dev/PS.GitHub/blob/main/docs/adr/0004-native-command-preference-isolation.md))
2. Normalizes `string[]` input to a single `string` at the boundary so
   `git show` / `gh view -q .body` capture patterns work.
3. Does not use `--jq` / `--query` for filter/project — callers receive
   deserialized objects and use the pwsh pipeline.
4. Owns temp-body lifecycle end-to-end — see
   [ADR 2](https://github.com/jjohns-dev/PS.GitHub/blob/main/docs/adr/0002-scriptblock-wrapper-for-body-lifecycle.md).
5. Rejects `$using:` inside a `New-GhBody -ScriptBlock` before writing the
   temp file — the block runs in the caller's session, so reference caller
   variables directly or pass them via `-ArgumentList` — see
   [ADR 9](https://github.com/jjohns-dev/PS.GitHub/blob/main/docs/adr/0009-new-ghbody-using-guard-and-argumentlist.md).

## Contributing

See [`CONTRIBUTING.md`](https://github.com/jjohns-dev/PS.GitHub/blob/main/CONTRIBUTING.md) for the new-function checklist and
function template. New functions require Pester tests, comment-based help
with a `.NOTES Status:` line, and an entry in `FunctionsToExport` in
[`PS.GitHub.psd1`](https://github.com/jjohns-dev/PS.GitHub/blob/main/PS.GitHub.psd1).

## License

[MIT](https://github.com/jjohns-dev/PS.GitHub/blob/main/LICENSE).

# Contributing Guide

- Minor fixes (typo, doc tweak) can go directly as a pull request.
- Substantive changes should start with a new issue on this repository. See
  the [ADRs](docs/adr/) for architecturally significant decisions that
  constrain what the module does and doesn't do; if a proposed change conflicts
  with an ADR, expect the PR to require a new ADR that supersedes it.
- **Focus each pull request on a single function or a single cross-cutting
  concern.** Big multi-function PRs are hard to review and hard to revert.

## Working conventions

- Branch off `main` using `<issue-number>-<short-slug>` (e.g.
  `1-scaffold-adrs-ci`, `12-fix-paginate-flatten`).
- Every commit that traces to an issue includes `(refs #N)` in the subject
  or body. Only the final commit of the last PR under an umbrella issue
  uses `closes #N`.
- Do not commit directly to `main`. All changes land through a PR that
  passes CI.
- Commit messages follow this shape: `action: scope`, then a blank line,
  then a rationale paragraph (or several) explaining *why*. Example:
  `docs: record 2026-07-01 preflight finding on D2 source path (refs #1)`.

## New Function Checklist

- Place the file under `Public/` (exported) or `Private/` (internal only).
- Name the file `Verb-Noun.ps1` matching the function name exactly.
- Use only [approved verbs](https://learn.microsoft.com/powershell/scripting/developer/cmdlet/approved-verbs-for-windows-powershell-commands).
- Always include comment-based help (`.SYNOPSIS`, `.DESCRIPTION`,
  `.PARAMETER`, `.INPUTS`, `.OUTPUTS`, `.EXAMPLE`, `.NOTES`). The `.NOTES`
  block must include a `Status:` line using one of the following values:

  | Value | Meaning |
  | --- | --- |
  | `Stable` | Production-ready; fully tested and supported |
  | `Beta` | Functional but may have rough edges or limited testing |
  | `Experimental` | Early development; API or behavior may change |
  | `Deprecated` | Still works but will be removed in a future release |

- Add a Pester test under `Tests/Unit/Verb-Noun.tests.ps1`. Mock external
  side effects (`gh`, `Invoke-RestMethod`, `Get-Content`) so tests are
  hermetic and cross-platform.
- If the function is **exported**, add its name to `FunctionsToExport` in
  [`PS.GitHub.psd1`](PS.GitHub.psd1).
- Honor the cross-cutting rules in
  [`AGENTS.md`](AGENTS.md#cross-cutting-rules-every-public-function-honors),
  which is the authoritative list. In short: isolate
  `$PSNativeCommandUseErrorActionPreference`, normalize `string[]` at the
  boundary, do not use `--jq`/`--query` for filter/project, never leave the
  caller responsible for temp-file cleanup, never write `$using:` inside a
  `New-GhBody -ScriptBlock`, and, if the function calls gh, take an
  optional `-Hostname`, resolve it with the private `Resolve-GhHostname`,
  and pass the result to every gh call as `--hostname`
  ([ADR 13](docs/adr/0013-host-targeting-for-gh-calls.md)).
- Run `Analyze` and `Test` locally before opening the PR (see
  [Running the build locally](#running-the-build-locally)).

## Function Template

```powershell
function Verb-Noun {
    <#
    .SYNOPSIS
        One-line summary of what the function does.
    .DESCRIPTION
        Longer description of behavior, side effects, and intended use.
        Mention any cross-cutting behavior the function participates in
        (silent-404, pagination flatten, temp-body lifecycle, etc.).
    .PARAMETER Foo
        Description of the Foo parameter.
    .INPUTS
        System.String.
    .OUTPUTS
        System.Object.
    .EXAMPLE
        PS C:\> Verb-Noun -Foo 'bar'
        Explanation of what the example does.
    .NOTES
        Status: Beta
        Notes: Isolates $PSNativeCommandUseErrorActionPreference.
    #>
    [CmdletBinding()]
    [OutputType([System.Object])]
    param (
        [Parameter(Mandatory, HelpMessage = 'What Foo is for.')]
        [ValidateNotNullOrEmpty()]
        [System.String] $Foo
    )

    begin {
        $PSNativeCommandUseErrorActionPreference = $false
    }

    process {
        # Implementation.
    }
}
```

## Running the build locally

`./Build/build.ps1` is a shim for the shared
[`pwsh-module-ci`](https://github.com/jjohns-dev/pwsh-module-ci) build harness,
pinned to the version in `.github/workflows/ci.yml`; see the consumer guide's
[Running the build locally](https://github.com/jjohns-dev/pwsh-module-ci/blob/main/docs/consumer-guide.md#running-the-build-locally).
First-time setup installs Pester, psake, and PSScriptAnalyzer:

```powershell
./Build/build.ps1 -ResolveDependency -TaskList Init
```

Then run the same tasks CI runs:

```powershell
./Build/build.ps1 -TaskList CombineFunctionsAndStage
./Build/build.ps1 -TaskList Analyze
./Build/build.ps1 -TaskList Test
```

`Staging/` and `Artifacts/` are gitignored — the harness rebuilds them each
run.

## Pull request checklist

Before requesting review:

- [ ] Function file follows the naming, placement, help-block, and
      `.NOTES Status:` conventions above.
- [ ] Pester tests exist and pass locally on your platform.
- [ ] `Analyze` passes locally (no PSScriptAnalyzer errors).
- [ ] `FunctionsToExport` in the manifest is updated for exported functions.
- [ ] Any body/message text the PR authors follows the
      one-paragraph-per-line convention (no hard-wrapping at 72–80 cols).
      This applies to PR descriptions and issue comments too, not just
      strings in code.
- [ ] Any architecturally significant decision (public interface,
      cross-cutting rule, dependency swap) is captured in a new ADR under
      [`docs/adr/`](docs/adr/) following the
      [ADR format](docs/adr/0001-dedicated-module-repository.md).

## Releasing

A release is cut by pushing a `vX.Y.Z` tag. The
[release workflow](.github/workflows/release.yml) then runs two jobs from
[`pwsh-module-ci`](https://github.com/jjohns-dev/pwsh-module-ci):

- `release` builds and tests the tagged commit and creates an immutable
  GitHub release, with notes generated from the merged PRs' labels and the
  `PS.GitHub-vX.Y.Z.zip` asset attached.
- `publish` verifies that zip against the release's attestation, checks the
  tag against the manifest, and uploads it to the PowerShell Gallery with the
  `PSGALLERY_API_KEY` repository secret. A version the Gallery already has is
  skipped. See the consumer guide's
  [Publishing to the PowerShell Gallery](https://github.com/jjohns-dev/pwsh-module-ci/blob/main/docs/consumer-guide.md#publishing-to-the-powershell-gallery).

On pull requests, `release` runs as a dry run that skips only the GitHub
release, and `publish` is skipped.

1. **Label every PR** with one of the labels in
   [`.github/release.yml`](.github/release.yml), such as `enhancement`, `bug`
   or `documentation`, so the release notes group it. Unlabeled PRs fall under
   "Other Changes"; `ignore-for-release` leaves a PR out.
2. **Set the version first.** `ModuleVersion` in
   [`PS.GitHub.psd1`](PS.GitHub.psd1) must equal the tag's version. Bump it in
   a PR and merge that before tagging: major for breaking changes, minor for
   new functions or features, patch for fixes. The GitHub release does not
   check this, and the zip is named from the manifest, so a mismatch ships a
   release whose zip carries a different version than its tag; `publish`
   then fails rather than upload it.
3. **Tag the merge commit on `main`** once CI is green there, with a
   signed tag, and push it:

   ```powershell
   git tag -s v0.5.0 -m 'v0.5.0: <one-line summary>' <commit-sha>
   git push origin v0.5.0
   ```

4. **Watch the `release` run** for the tag. Confirm the release page lists
   the notes and the `PS.GitHub-vX.Y.Z.zip` asset, and that `publish`
   uploaded the version to the
   [Gallery](https://www.powershellgallery.com/packages/PS.GitHub). If
   `publish` fails, fix the cause and re-run only that job, within 30 days of
   the run.

Never move, delete or reuse a version tag. If a release is wrong, fix forward
with a new patch version: a Gallery version can be unlisted but never
deleted.

**The Gallery API key** should be scoped to `PS.GitHub` alone, and it expires
after at most 365 days; the Gallery emails its owner ten days before.
Regenerate it, update the
secret with `gh secret set PSGALLERY_API_KEY -R jjohns-dev/PS.GitHub`, and
re-run the failed `publish` job.

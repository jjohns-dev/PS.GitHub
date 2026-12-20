# ADR 13: Host Targeting for gh Calls

## Status

Accepted — 2026-12-20

## Context

- Issue #54 (PR #55) added `-Hostname` to `Test-GhAuthScope`, defaulting
  to `github.com`. No other public function took a host: `Invoke-GhApi`,
  `Resolve-GhCommitSha`, `New-GhSignedCommit` and `Get-GhTokenExpiration`
  called `gh api` without `--hostname`, so gh chose the host.
- For `gh api`, gh documents that `--hostname` defaults to `github.com`
  and that `GH_HOST` names a different host when no hostname is given
  (`gh api --help`, `gh help environment`, gh 2.108.0).
- The two defaults disagreed. With `GH_HOST=ghe.example.com` set, a bare
  `Test-GhAuthScope` checked `github.com` while the write that followed
  went to `ghe.example.com`. The preflight could pass and the write still
  fail with the opaque 404 the preflight exists to prevent (issue #57).
- `Get-GhTokenExpiration` reported the expiry of whichever host's token gh
  picked, and nothing in its output named that host.
- `gh auth status` needs an explicit `--hostname` to report one host, so
  `Test-GhAuthScope` cannot leave the choice to gh the way `gh api` can.

Forces:

- Single-host callers, including those that rely on `GH_HOST` today, must
  see no change in where API calls go.
- A preflight and the calls it guards must target the same host without
  the caller passing the host twice.
- The host a function used should be visible to callers and assertable
  in tests, not inferred from gh's behavior.

## Decision

Every public function that calls gh takes an optional `-Hostname` and
resolves it through one private helper, `Resolve-GhHostname`:

1. `-Hostname`, when the caller passed one.
2. Else `$env:GH_HOST`, when set.
3. Else `github.com`.

The resolved host is always passed to gh explicitly as `--hostname`. It
is never omitted and left to gh. A function that makes several calls
resolves the host once and uses it for all of them.

Supporting choices:

- **Mirror gh's documented rule** rather than hard-code `github.com`, so
  callers that set `GH_HOST` keep sending API calls to the same host.
- **Always explicit** rather than "omit `--hostname` when unset", so
  `Test-GhAuthScope` agrees with the API functions and
  `Get-GhTokenExpiration` can name the host in its output (`Hostname`
  property) without guessing.
- **`Invoke-Gh` stays host-agnostic.** It is a generic `gh` wrapper; the
  public functions add `--hostname` to the arguments they build.
- `-Hostname` uses `[ValidateNotNullOrEmpty()]`: an explicit empty value
  is a caller error, not a request for the default.

## Consequences

Positive:

- A preflight and the calls after it resolve to the same host, whether
  the host comes from `-Hostname` or `GH_HOST`.
- Multi-host sessions can target a GitHub Enterprise host per call.
- `Get-GhTokenExpiration` output names the host it describes.
- Tests assert `--hostname` directly instead of relying on gh defaults.

Negative:

- `Test-GhAuthScope` behavior changes: with `GH_HOST` set and no
  `-Hostname`, it now checks the `GH_HOST` host instead of `github.com`.
  Callers who set `GH_HOST` but expected a bare preflight to check
  `github.com` must now pass `-Hostname github.com`.
- If gh's own default-host rule changes (for example, to infer the host
  from a local git remote for `gh api`), this module will keep the rule
  above until it is updated deliberately.
- Every new gh-calling public function must take `-Hostname` and resolve
  it through `Resolve-GhHostname`; this is a review item in `AGENTS.md`.

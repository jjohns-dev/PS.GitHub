function Test-GhAuthScope {
    <#
    .SYNOPSIS
        Verify the gh CLI is authenticated and has the required OAuth scope(s), or throw with a copy-paste remediation.
    .DESCRIPTION
        Parses the output of `gh auth status --active --hostname <Hostname>`
        (invoked via the private `Invoke-Gh` wrapper) and asserts that every
        scope in `-RequiredScope` is present on the active token for that
        host. On any failure, emits a
        `Write-Error -ErrorAction Stop` with a concrete remediation string.

        Motivating incident (referenced by ADR-3 and issue #1): writes to
        `.github/workflows/*` require the `workflow` OAuth scope. Without
        it, GitHub returns HTTP 404 -- indistinguishable from
        route-not-found or repo-not-found -- burning ~15 minutes per
        incident narrowing "repo-specific quirk" -> "body shape" -> "path
        prefix" -> "token scope". A cheap preflight at the start of a
        script that will write workflows converts that entire debug spiral
        into a single copy-paste remediation:

            gh auth refresh -h github.com -s workflow

        Only the host named by `-Hostname` is checked. Without `-Hostname`,
        that is `$env:GH_HOST` when set, else `github.com` -- the same host
        the module's other functions send their requests to (ADR-13).
        With several hosts logged in, `gh auth status` without a host prints
        one block per host; checking the first block would test whichever
        host gh lists first rather than the host the caller is about to write
        to. `--active --hostname` restricts the output to the active account
        on the target host, and the remediation strings are built from the
        same value.

        Failure modes covered:

          - `gh` is not authenticated on `-Hostname` (`gh auth status` exits
            non-zero): emits a `gh auth login -h <Hostname>` remediation.
          - `gh auth status` output does not contain a "Token scopes:"
            line: emits a diagnostic including the full output.
          - One or more `-RequiredScope` values are absent from the parsed
            token scope list: emits a concrete
            `gh auth refresh -h <Hostname> -s <missing1>,<missing2>`
            command in the error message.

        Scope matching uses exact string comparison against the parsed
        scope list, not substring regex. This avoids the subtle bug where
        passing `admin` as a required scope would falsely match `admin:org`
        via `-notmatch 'admin'`.

        Convention note: `Test-*` verbs conventionally return `$true`/`$false`
        without throwing. This function deliberately throws on miss because
        its whole value proposition is preventing execution of a script that
        will fail confusingly downstream if the scope is absent. Precedent:
        `Test-ModuleManifest` throws on an invalid manifest.
    .PARAMETER RequiredScope
        The OAuth scope name(s) that must be present on the current `gh`
        token (e.g. `workflow`, `admin:org`, `read:packages`). Compared
        exactly against the parsed token scope list; substring matches do
        not count.
    .PARAMETER Hostname
        The GitHub host whose active token is checked, and the host named in
        the remediation commands (e.g. `github.com` or a GitHub Enterprise
        host such as `example.ghe.com`). Defaults to `$env:GH_HOST` when set,
        else `github.com`, matching the module's other functions. Pass the
        host the caller is about to write to when more than one host is
        logged in.
    .INPUTS
        None.
    .OUTPUTS
        System.Boolean. Returns `$true` when every required scope is
        present. On any miss the function throws a terminating error via
        `Write-Error -ErrorAction Stop`.
    .EXAMPLE
        PS C:\> Test-GhAuthScope -RequiredScope 'workflow'

        Assert `workflow` scope before a script that writes to
        `.github/workflows/*`. Passes silently and returns `$true`, or
        throws with `gh auth refresh -h github.com -s workflow` in the
        error message.
    .EXAMPLE
        PS C:\> Test-GhAuthScope -RequiredScope 'workflow' -Hostname 'example.ghe.com'

        Assert `workflow` scope on the GitHub Enterprise host only, ignoring
        the token for any other logged-in host. On a miss the error message
        carries `gh auth refresh -h example.ghe.com -s workflow`.
    .EXAMPLE
        PS C:\> Test-GhAuthScope -RequiredScope 'admin:org', 'workflow'

        Assert both scopes before a script that both writes workflow
        files and manages organization membership.
    .NOTES
        Status: Stable
        - Invokes `gh auth status --active --hostname <Hostname>` via the
          private `Invoke-Gh` helper.
          Inherits `$PSNativeCommandUseErrorActionPreference` isolation
          (ADR-4) and the structured `[pscustomobject]` return shape
          (ADR-6).
        - `gh auth status` writes to stderr on some versions of `gh`;
          `Invoke-Gh` merges stderr into `Output` via `2>&1`.
    #>
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    Param(
        [Parameter(Mandatory, HelpMessage = 'OAuth scope name(s) that must be present.')]
        [ValidateNotNullOrEmpty()]
        [System.String[]] $RequiredScope,

        [Parameter(HelpMessage = 'GitHub host to check and to name in the remediation commands.')]
        [ValidateNotNullOrEmpty()]
        [System.String] $Hostname
    )
    Begin {
        Write-Verbose -Message ('Starting {0}' -f $MyInvocation.MyCommand)
    }
    Process {
        # Same host rule as every other gh-calling function (ADR-13).
        $Hostname = Resolve-GhHostname -Hostname $Hostname

        # Ask gh for the active account's auth state on the target host only.
        # Without --hostname, gh prints a block per logged-in host and the
        # first "Token scopes:" line would belong to whichever host gh lists
        # first. Invoke-Gh merges stderr into Output (2>&1) so the "Token
        # scopes:" line -- which gh writes to stderr on some versions -- is
        # captured either way.
        $result = Invoke-Gh -Arguments @('auth', 'status', '--active', '--hostname', $Hostname)
        $text = ($result.Output | Out-String)

        if ($result.ExitCode -ne 0) {
            $msg = 'gh CLI is not authenticated on {0} (gh auth status exit code: {1}). Run: gh auth login -h {0}' -f $Hostname, $result.ExitCode
            Write-Error -Message $msg -ErrorAction Stop
        }

        # Locate the "Token scopes:" line. --active --hostname leaves a
        # single host block with a single account, so there is one match.
        $scopesLine = @($text -split "`n") |
            Where-Object { $_ -match 'Token scopes:' } |
            Select-Object -First 1

        if (-not $scopesLine) {
            $msg = "Unable to locate 'Token scopes:' in gh auth status output for {0}. Full output:`n{1}" -f $Hostname, $text
            Write-Error -Message $msg -ErrorAction Stop
        }

        # Parse the scope list. Modern gh renders scopes as single-quoted
        # items separated by commas: `Token scopes: 'admin:org', 'workflow'`.
        # Older versions used a bare comma-separated list. Try quoted first;
        # fall back to the bare form.
        $quoted = [regex]::Matches($scopesLine, "'([^']+)'")
        if ($quoted.Count -gt 0) {
            $activeScopes = @($quoted | ForEach-Object { $_.Groups[1].Value })
        }
        else {
            # Everything after the first ':' is the scope list.
            $listPart = ($scopesLine -split ':', 2)[1]
            $activeScopes = @($listPart.Trim() -split ',\s*' | Where-Object { $_ })
        }

        # Compare requested vs active using exact string equality (via -in).
        # -notin against a $string[] is exact-match; substring collisions
        # like 'admin' matching 'admin:org' do not occur.
        $missing = @($RequiredScope | Where-Object { $_ -notin $activeScopes })

        if ($missing.Count -gt 0) {
            $refresh = 'gh auth refresh -h {0} -s {1}' -f $Hostname, ($missing -join ',')
            $msg = 'gh CLI is missing required OAuth scope(s) on {0}: [{1}]. Re-run: {2}' -f $Hostname, ($missing -join ', '), $refresh
            Write-Error -Message $msg -ErrorAction Stop
        }

        $true
    }
}

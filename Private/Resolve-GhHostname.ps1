function Resolve-GhHostname {
    <#
    .SYNOPSIS
        Internal helper: resolve the GitHub host a gh call should target.
    .DESCRIPTION
        Returns the first non-empty value of:

          1. `-Hostname`, when the caller passed one.
          2. `$env:GH_HOST`.
          3. `github.com`.

        This is the rule gh documents for `gh api` (`--hostname` defaults to
        `github.com`; `GH_HOST` names a different host when no hostname is
        given). Every host-aware public function resolves its host here and
        passes it to gh explicitly as `--hostname`, so the preflight
        (`Test-GhAuthScope`) and the calls that follow always agree, and the
        host is visible to callers and tests rather than inferred by gh
        (ADR-13).

        Module-private helper. Not exported via the manifest.
    .PARAMETER Hostname
        The host the caller asked for. `$null` or empty means "not given".
    .INPUTS
        None.
    .OUTPUTS
        System.String. The resolved hostname.
    .EXAMPLE
        PS C:\> Resolve-GhHostname -Hostname $Hostname

        Returns `$Hostname` if set, else `$env:GH_HOST` if set, else
        `github.com`.
    .NOTES
        Status: Stable
    #>
    [CmdletBinding()]
    [OutputType([System.String])]
    Param(
        [Parameter(HelpMessage = 'The host the caller asked for; empty means not given.')]
        [AllowNull()]
        [AllowEmptyString()]
        [System.String] $Hostname
    )
    Process {
        if (-not [System.String]::IsNullOrWhiteSpace($Hostname)) {
            return $Hostname
        }
        if (-not [System.String]::IsNullOrWhiteSpace($env:GH_HOST)) {
            return $env:GH_HOST
        }
        'github.com'
    }
}

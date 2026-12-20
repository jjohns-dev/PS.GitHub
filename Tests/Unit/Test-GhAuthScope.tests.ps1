#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

# Tests for Public/Test-GhAuthScope.ps1.
#
# Mocks Invoke-Gh (a regular PS function, easily mockable via Pester)
# to return synthetic PSCustomObjects covering every documented failure
# surface plus the happy paths for both scope-list formats.

BeforeAll {
    $script:ProjectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $script:ManifestPath = Join-Path -Path $script:ProjectRoot -ChildPath 'PS.GitHub.psd1'
    # psake's ImportStagingModule task may have already loaded the staged copy
    # of the module before Pester runs. InModuleScope requires exactly one
    # loaded instance, so tear down any pre-existing copy first.
    Get-Module -Name 'PS.GitHub' | Remove-Module -Force
    Import-Module -Name $script:ManifestPath -Force -ErrorAction Stop
    # ADR-13: the default host follows GH_HOST. Clear it so assertions do not
    # depend on the developer's environment; restore it in AfterAll.
    $script:SavedGhHost = $env:GH_HOST
    $env:GH_HOST = $null
}

AfterAll {
    $env:GH_HOST = $script:SavedGhHost
    Remove-Module -Name 'PS.GitHub' -Force -ErrorAction SilentlyContinue
}

Describe -Name 'Test-GhAuthScope' -Fixture {
    Context -Name 'Happy path (quoted scope format)' -Fixture {
        It -Name 'returns $true when all requested scopes are present' -Test {
            InModuleScope 'PS.GitHub' {
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{
                        ExitCode = 0
                        Output = @(
                            'github.com'
                            '  Logged in to github.com as johnsarie27 (keyring)'
                            '  Git operations for github.com configured to use https protocol.'
                            '  Token: gho_************************************'
                            "  Token scopes: 'admin:org', 'gist', 'repo', 'workflow'"
                        )
                        Arguments = $Arguments
                        Duration = [System.TimeSpan]::FromMilliseconds(5)
                    }
                }
                $r = Test-GhAuthScope -RequiredScope 'workflow'
                $r | Should -BeTrue
            }
        }
        It -Name 'returns $true when all of several required scopes are present' -Test {
            InModuleScope 'PS.GitHub' {
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{
                        ExitCode = 0
                        Output = @("  Token scopes: 'admin:org', 'gist', 'repo', 'workflow'")
                        Arguments = $Arguments
                        Duration = [System.TimeSpan]::FromMilliseconds(5)
                    }
                }
                $r = Test-GhAuthScope -RequiredScope 'admin:org', 'workflow'
                $r | Should -BeTrue
            }
        }
        It -Name 'passes (auth, status, --active, --hostname, github.com) to Invoke-Gh by default' -Test {
            InModuleScope 'PS.GitHub' {
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{
                        ExitCode = 0
                        Output = @("  Token scopes: 'workflow'")
                        Arguments = $Arguments
                        Duration = [System.TimeSpan]::Zero
                    }
                }
                Test-GhAuthScope -RequiredScope 'workflow' | Out-Null
                Should -Invoke -CommandName Invoke-Gh -Times 1 -Exactly -ParameterFilter {
                    $Arguments.Count -eq 5 -and
                    $Arguments[0] -eq 'auth' -and
                    $Arguments[1] -eq 'status' -and
                    $Arguments[2] -eq '--active' -and
                    $Arguments[3] -eq '--hostname' -and
                    $Arguments[4] -eq 'github.com'
                }
            }
        }
    }
    Context -Name 'Happy path (bare comma-separated scope format)' -Fixture {
        It -Name 'returns $true when scopes appear in the older unquoted format' -Test {
            InModuleScope 'PS.GitHub' {
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{
                        ExitCode = 0
                        Output = @('  - Token scopes: admin:org, gist, repo, workflow')
                        Arguments = $Arguments
                        Duration = [System.TimeSpan]::FromMilliseconds(5)
                    }
                }
                $r = Test-GhAuthScope -RequiredScope 'workflow'
                $r | Should -BeTrue
            }
        }
    }
    Context -Name 'Missing-scope error path' -Fixture {
        It -Name 'throws with the gh auth refresh remediation when one scope is missing' -Test {
            InModuleScope 'PS.GitHub' {
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{
                        ExitCode = 0
                        Output = @("  Token scopes: 'repo', 'admin:org'")
                        Arguments = $Arguments
                        Duration = [System.TimeSpan]::Zero
                    }
                }
                { Test-GhAuthScope -RequiredScope 'workflow' } |
                    Should -Throw -ExpectedMessage '*gh auth refresh -h github.com -s workflow*'
            }
        }
        It -Name 'lists ALL missing scopes in the remediation (comma-joined)' -Test {
            InModuleScope 'PS.GitHub' {
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{
                        ExitCode = 0
                        Output = @("  Token scopes: 'repo'")
                        Arguments = $Arguments
                        Duration = [System.TimeSpan]::Zero
                    }
                }
                { Test-GhAuthScope -RequiredScope 'workflow', 'admin:org' } |
                    Should -Throw -ExpectedMessage '*gh auth refresh -h github.com -s workflow,admin:org*'
            }
        }
        It -Name 'does NOT substring-match: `admin` required, only `admin:org` present -> throws' -Test {
            # The reference PS-MCS/gh-org code used regex substring matching
            # which would falsely say `admin` is present when only `admin:org`
            # is granted. This test locks in the exact-match improvement.
            InModuleScope 'PS.GitHub' {
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{
                        ExitCode = 0
                        Output = @("  Token scopes: 'admin:org'")
                        Arguments = $Arguments
                        Duration = [System.TimeSpan]::Zero
                    }
                }
                { Test-GhAuthScope -RequiredScope 'admin' } |
                    Should -Throw -ExpectedMessage '*admin*'
            }
        }
    }
    Context -Name 'Multi-host sessions (-Hostname)' -Fixture {
        BeforeEach {
            # Fixture mirroring `gh auth status` with two hosts logged in: a
            # block per host. The github.com token has `workflow`; the GHE
            # token does not. The mock behaves like gh and returns only the
            # block for the host passed via --hostname, so a function that
            # omits --hostname would parse the github.com block (listed
            # first) regardless of the host it was asked about. The fixture
            # lives in module script scope because the mock body runs there.
            InModuleScope 'PS.GitHub' {
                $script:TwoHostBlocks = @{
                    'github.com'      = @(
                        'github.com'
                        '  [OK] Logged in to github.com account octocat (keyring)'
                        '  - Active account: true'
                        '  - Git operations protocol: https'
                        "  - Token scopes: 'repo', 'workflow'"
                    )
                    'ghe.example.com' = @(
                        'ghe.example.com'
                        '  [OK] Logged in to ghe.example.com account octocat (keyring)'
                        '  - Active account: true'
                        '  - Git operations protocol: https'
                        "  - Token scopes: 'repo', 'read:org'"
                    )
                }
                Mock -CommandName Invoke-Gh -MockWith {
                    $hostIndex = [System.Array]::IndexOf($Arguments, '--hostname')
                    if ($hostIndex -ge 0) {
                        $out = $script:TwoHostBlocks[$Arguments[$hostIndex + 1]]
                    }
                    else {
                        $out = @($script:TwoHostBlocks['github.com']) + @($script:TwoHostBlocks['ghe.example.com'])
                    }
                    [PSCustomObject] @{
                        ExitCode = 0
                        Output = $out
                        Arguments = $Arguments
                        Duration = [System.TimeSpan]::Zero
                    }
                }
            }
        }
        It -Name 'fails when the scope exists only on the non-target host' -Test {
            # `workflow` is on github.com only; the target is the GHE host.
            InModuleScope 'PS.GitHub' {
                { Test-GhAuthScope -RequiredScope 'workflow' -Hostname 'ghe.example.com' } |
                    Should -Throw -ExpectedMessage '*gh auth refresh -h ghe.example.com -s workflow*'
            }
        }
        It -Name 'passes when the scope exists on the target host but not on the first-listed host' -Test {
            # `read:org` is on the GHE host only; github.com is listed first.
            InModuleScope 'PS.GitHub' {
                Test-GhAuthScope -RequiredScope 'read:org' -Hostname 'ghe.example.com' | Should -BeTrue
            }
        }
        It -Name 'defaults to github.com when -Hostname is omitted' -Test {
            InModuleScope 'PS.GitHub' {
                Test-GhAuthScope -RequiredScope 'workflow' | Should -BeTrue
                { Test-GhAuthScope -RequiredScope 'read:org' } |
                    Should -Throw -ExpectedMessage '*gh auth refresh -h github.com -s read:org*'
            }
        }
        It -Name 'defaults to GH_HOST when -Hostname is omitted (ADR-13)' -Test {
            InModuleScope 'PS.GitHub' {
                $env:GH_HOST = 'ghe.example.com'
                try {
                    Test-GhAuthScope -RequiredScope 'read:org' | Should -BeTrue
                    { Test-GhAuthScope -RequiredScope 'workflow' } |
                        Should -Throw -ExpectedMessage '*gh auth refresh -h ghe.example.com -s workflow*'
                }
                finally {
                    $env:GH_HOST = $null
                }
            }
        }
        It -Name 'prefers -Hostname over GH_HOST' -Test {
            InModuleScope 'PS.GitHub' {
                $env:GH_HOST = 'ghe.example.com'
                try {
                    Test-GhAuthScope -RequiredScope 'workflow' -Hostname 'github.com' | Should -BeTrue
                }
                finally {
                    $env:GH_HOST = $null
                }
            }
        }
        It -Name 'passes the -Hostname value through to gh auth status' -Test {
            InModuleScope 'PS.GitHub' {
                Test-GhAuthScope -RequiredScope 'read:org' -Hostname 'ghe.example.com' | Out-Null
                Should -Invoke -CommandName Invoke-Gh -Times 1 -Exactly -ParameterFilter {
                    ($Arguments -join ' ') -eq 'auth status --active --hostname ghe.example.com'
                }
            }
        }
    }
    Context -Name 'Not-authenticated error path' -Fixture {
        It -Name 'throws with the gh auth login remediation when gh auth status exits non-zero' -Test {
            InModuleScope 'PS.GitHub' {
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{
                        ExitCode = 1
                        Output = @('You are not logged into any GitHub hosts. Run gh auth login to authenticate.')
                        Arguments = $Arguments
                        Duration = [System.TimeSpan]::Zero
                    }
                }
                { Test-GhAuthScope -RequiredScope 'workflow' } |
                    Should -Throw -ExpectedMessage '*gh auth login*'
            }
        }
        It -Name 'names the target host in the gh auth login remediation' -Test {
            InModuleScope 'PS.GitHub' {
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{
                        ExitCode = 1
                        Output = @('You are not logged into any accounts on ghe.example.com')
                        Arguments = $Arguments
                        Duration = [System.TimeSpan]::Zero
                    }
                }
                { Test-GhAuthScope -RequiredScope 'workflow' -Hostname 'ghe.example.com' } |
                    Should -Throw -ExpectedMessage '*gh auth login -h ghe.example.com*'
            }
        }
    }
    Context -Name 'Unexpected-output error path' -Fixture {
        It -Name 'throws with a diagnostic message when gh auth status output has no Token scopes: line' -Test {
            InModuleScope 'PS.GitHub' {
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{
                        ExitCode = 0
                        Output = @('some completely unrelated output that gh might one day emit')
                        Arguments = $Arguments
                        Duration = [System.TimeSpan]::Zero
                    }
                }
                { Test-GhAuthScope -RequiredScope 'workflow' } |
                    Should -Throw -ExpectedMessage "*Unable to locate 'Token scopes:'*"
            }
        }
    }
    Context -Name 'Parameter validation' -Fixture {
        It -Name 'rejects a null RequiredScope' -Test {
            { Test-GhAuthScope -RequiredScope $null } | Should -Throw
        }
        It -Name 'rejects an empty RequiredScope' -Test {
            { Test-GhAuthScope -RequiredScope @() } | Should -Throw
        }
        It -Name 'rejects an empty Hostname' -Test {
            { Test-GhAuthScope -RequiredScope 'workflow' -Hostname '' } | Should -Throw
        }
    }
}

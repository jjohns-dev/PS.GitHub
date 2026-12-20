#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

# Tests for Public/Get-GhTokenExpiration.ps1.
#
# Approach: mock the private `Invoke-Gh` to return synthetic
# `gh api /user --include` output covering the four surfaces: a PAT with an
# expiration header, a token with no expiration header, a probe failure
# (non-zero exit), and a present-but-unparseable header.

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

Describe -Name 'Get-GhTokenExpiration' -Fixture {
    Context -Name 'Token with an expiration header' -Fixture {
        It -Name 'returns HasExpiration, the parsed UTC ExpiresAt, and floored DaysRemaining' -Test {
            InModuleScope 'PS.GitHub' {
                # 100 days out from a fixed UTC instant, formatted as GitHub emits it.
                $script:expDate = [System.DateTime]::SpecifyKind([System.DateTime]::UtcNow.Date.AddDays(100).AddHours(5), [System.DateTimeKind]::Utc)
                $script:headerValue = $script:expDate.ToString('yyyy-MM-dd HH:mm:ss') + ' UTC'
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{
                        ExitCode  = 0
                        Output    = @(
                            'HTTP/2.0 200 OK'
                            'content-type: application/json; charset=utf-8'
                            ('github-authentication-token-expiration: {0}' -f $script:headerValue)
                            'x-github-media-type: github.v3'
                            ''
                            '{"login":"octocat"}'
                        )
                        Arguments = $Arguments
                        Duration  = [System.TimeSpan]::Zero
                    }
                }

                $r = Get-GhTokenExpiration

                $r.HasExpiration | Should -BeTrue
                $r.ExpiresAt | Should -Be $script:expDate
                $r.DaysRemaining | Should -BeOfType [System.Int32]
                # Floor of ~100.2 days; allow a 1-day tolerance for the tiny
                # UtcNow drift between mock setup and the function's own read.
                $r.DaysRemaining | Should -BeGreaterOrEqual 99
                $r.DaysRemaining | Should -BeLessOrEqual 100
            }
        }
        It -Name 'reports a negative DaysRemaining for an already-expired token' -Test {
            InModuleScope 'PS.GitHub' {
                $past = [System.DateTime]::UtcNow.AddDays(-10)
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{
                        ExitCode  = 0
                        Output    = @(
                            'HTTP/2.0 200 OK'
                            ('github-authentication-token-expiration: {0} UTC' -f $past.ToString('yyyy-MM-dd HH:mm:ss'))
                            ''
                            '{"login":"octocat"}'
                        )
                        Arguments = $Arguments
                        Duration  = [System.TimeSpan]::Zero
                    }
                }

                $r = Get-GhTokenExpiration
                $r.HasExpiration | Should -BeTrue
                $r.DaysRemaining | Should -BeLessThan 0
            }
        }
        It -Name 'invokes gh with api /user --include' -Test {
            InModuleScope 'PS.GitHub' {
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{ ExitCode = 0; Output = @('HTTP/2.0 200 OK', ''); Arguments = $Arguments; Duration = [System.TimeSpan]::Zero }
                }

                Get-GhTokenExpiration | Out-Null

                Should -Invoke -CommandName Invoke-Gh -Times 1 -Exactly -ParameterFilter {
                    $Arguments[0] -eq 'api' -and $Arguments[1] -eq '/user' -and ($Arguments -contains '--include')
                }
            }
        }
    }
    Context -Name 'Token with no expiration header' -Fixture {
        It -Name 'returns HasExpiration $false with null ExpiresAt and DaysRemaining' -Test {
            InModuleScope 'PS.GitHub' {
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{
                        ExitCode  = 0
                        Output    = @(
                            'HTTP/2.0 200 OK'
                            'content-type: application/json; charset=utf-8'
                            'x-github-media-type: github.v3'
                            ''
                            '{"login":"octocat"}'
                        )
                        Arguments = $Arguments
                        Duration  = [System.TimeSpan]::Zero
                    }
                }

                $r = Get-GhTokenExpiration
                $r.HasExpiration | Should -BeFalse
                $r.ExpiresAt | Should -BeNullOrEmpty
                $r.DaysRemaining | Should -BeNullOrEmpty
            }
        }
    }
    Context -Name 'Probe failure' -Fixture {
        It -Name 'throws a terminating error when gh api /user exits non-zero' -Test {
            InModuleScope 'PS.GitHub' {
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{ ExitCode = 1; Output = 'gh: authentication required'; Arguments = $Arguments; Duration = [System.TimeSpan]::Zero }
                }

                { Get-GhTokenExpiration } | Should -Throw -ExpectedMessage '*probe failed*'
            }
        }
    }
    Context -Name 'Unparseable expiration header' -Fixture {
        It -Name 'throws a terminating error when the header value cannot be parsed' -Test {
            InModuleScope 'PS.GitHub' {
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{
                        ExitCode  = 0
                        Output    = @(
                            'HTTP/2.0 200 OK'
                            'github-authentication-token-expiration: not-a-real-date'
                            ''
                            '{"login":"octocat"}'
                        )
                        Arguments = $Arguments
                        Duration  = [System.TimeSpan]::Zero
                    }
                }

                { Get-GhTokenExpiration } | Should -Throw -ExpectedMessage '*unparseable*'
            }
        }
    }
    Context -Name 'Host targeting (ADR-13)' -Fixture {
        BeforeEach {
            $env:GH_HOST = $null
        }
        AfterEach {
            $env:GH_HOST = $null
        }
        It -Name 'probes github.com and names it in the output by default' -Test {
            InModuleScope 'PS.GitHub' {
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{ ExitCode = 0; Output = @('HTTP/2.0 200 OK', '', '{"login":"octocat"}'); Arguments = $Arguments; Duration = [System.TimeSpan]::Zero }
                }
                (Get-GhTokenExpiration).Hostname | Should -Be 'github.com'
                Should -Invoke -CommandName Invoke-Gh -Times 1 -Exactly -ParameterFilter {
                    $i = [System.Array]::IndexOf($Arguments, '--hostname')
                    $i -ge 0 -and $Arguments[$i + 1] -eq 'github.com'
                }
            }
        }
        It -Name 'probes GH_HOST when -Hostname is omitted' -Test {
            InModuleScope 'PS.GitHub' {
                $env:GH_HOST = 'ghe.example.com'
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{ ExitCode = 0; Output = @('HTTP/2.0 200 OK', '', '{"login":"octocat"}'); Arguments = $Arguments; Duration = [System.TimeSpan]::Zero }
                }
                (Get-GhTokenExpiration).Hostname | Should -Be 'ghe.example.com'
                Should -Invoke -CommandName Invoke-Gh -Times 1 -Exactly -ParameterFilter {
                    $i = [System.Array]::IndexOf($Arguments, '--hostname')
                    $i -ge 0 -and $Arguments[$i + 1] -eq 'ghe.example.com'
                }
            }
        }
        It -Name 'probes -Hostname and names it in the output when a header is present' -Test {
            InModuleScope 'PS.GitHub' {
                $env:GH_HOST = 'ghe.example.com'
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{
                        ExitCode  = 0
                        Output    = @('HTTP/2.0 200 OK', 'github-authentication-token-expiration: 2099-01-01 00:00:00 UTC', '', '{"login":"octocat"}')
                        Arguments = $Arguments
                        Duration  = [System.TimeSpan]::Zero
                    }
                }
                $r = Get-GhTokenExpiration -Hostname 'other.example.com'
                $r.Hostname | Should -Be 'other.example.com'
                $r.HasExpiration | Should -BeTrue
                Should -Invoke -CommandName Invoke-Gh -Times 1 -Exactly -ParameterFilter {
                    $i = [System.Array]::IndexOf($Arguments, '--hostname')
                    $i -ge 0 -and $Arguments[$i + 1] -eq 'other.example.com'
                }
            }
        }
        It -Name 'names the host in the probe-failure error' -Test {
            InModuleScope 'PS.GitHub' {
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{ ExitCode = 1; Output = 'HTTP 401: Bad credentials'; Arguments = $Arguments; Duration = [System.TimeSpan]::Zero }
                }
                { Get-GhTokenExpiration -Hostname 'ghe.example.com' } | Should -Throw -ExpectedMessage '*ghe.example.com*'
            }
        }
        It -Name 'rejects an empty -Hostname' -Test {
            { Get-GhTokenExpiration -Hostname '' } | Should -Throw
        }
    }}

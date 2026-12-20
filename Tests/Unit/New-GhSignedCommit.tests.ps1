#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

# Tests for Public/New-GhSignedCommit.ps1.
#
# Approach: mock the REST layer (`Invoke-GhApi`) for the base-ref read, the
# head-ref existence probe, the throwaway-ref create/delete, and the
# head-branch move, and mock the private `Invoke-Gh` for the GraphQL
# createCommitOnBranch call. New-GhBody runs for real: it writes the payload
# to a temp file and invokes the ScriptBlock, so the Invoke-Gh mock can read
# that file back to assert the exact payload shape (base64 encoding,
# expectedHeadOid, fileChanges).
#
# Read paths use `git/ref/heads/...` (singular) and write paths use
# `git/refs/...` (plural), so path-based ParameterFilters do not collide.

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

Describe -Name 'New-GhSignedCommit' -Fixture {
    Context -Name 'Atomic ref move (ADR-10)' -Fixture {
        It -Name 'stages the commit on a throwaway ref created at the base SHA' -Test {
            InModuleScope 'PS.GitHub' {
                Mock -CommandName Invoke-GhApi -MockWith { $null }
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Path -eq 'repos/o/r/git/ref/heads/main' } -MockWith {
                    [PSCustomObject] @{ object = [PSCustomObject] @{ sha = 'basebasebasebasebasebasebasebasebasebase' } }
                }
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Path -eq 'repos/o/r/git/ref/heads/automation/x' } -MockWith {
                    [PSCustomObject] @{ object = [PSCustomObject] @{ sha = 'oldoldoldoldoldoldoldoldoldoldoldoldoldo' } }
                }
                Mock -CommandName Invoke-Gh -MockWith {
                    $script:captured = Get-Content -LiteralPath $Arguments[$Arguments.IndexOf('--input') + 1] -Raw | ConvertFrom-Json
                    [PSCustomObject] @{ ExitCode = 0; Output = '{"data":{"createCommitOnBranch":{"commit":{"oid":"newcommitoid1234"}}}}'; Arguments = $Arguments; Duration = [System.TimeSpan]::Zero }
                }

                New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch 'main' -HeadBranch 'automation/x' -Headline 'chore: x' -Addition @{ Path = 'a.txt'; Content = 'alpha' } | Out-Null

                Should -Invoke -CommandName Invoke-GhApi -Times 1 -Exactly -ParameterFilter {
                    ($Path -eq 'repos/o/r/git/refs') -and
                    (($Body -join '') -match 'refs/heads/ps-github/tmp/[0-9a-f]{32}') -and
                    (($Body -join '') -match 'basebasebasebasebasebasebasebasebasebase')
                }
                # The mutation targets the throwaway ref, never HeadBranch.
                $script:captured.variables.input.branch.branchName | Should -BeLike 'ps-github/tmp/*'
            }
        }
        It -Name 'never points the head branch at the base SHA (regression: issue #29 PR auto-close)' -Test {
            InModuleScope 'PS.GitHub' {
                $script:baseSha = 'basebasebasebasebasebasebasebasebasebase'
                Mock -CommandName Invoke-GhApi -MockWith { $null }
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Path -eq 'repos/o/r/git/ref/heads/main' } -MockWith {
                    [PSCustomObject] @{ object = [PSCustomObject] @{ sha = $baseSha } }
                }
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Path -eq 'repos/o/r/git/ref/heads/automation/x' } -MockWith {
                    [PSCustomObject] @{ object = [PSCustomObject] @{ sha = 'oldoldoldoldoldoldoldoldoldoldoldoldoldo' } }
                }
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{ ExitCode = 0; Output = '{"data":{"createCommitOnBranch":{"commit":{"oid":"newcommitoid1234"}}}}'; Arguments = $Arguments; Duration = [System.TimeSpan]::Zero }
                }

                New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch 'main' -HeadBranch 'automation/x' -Headline 'chore: x' -Addition @{ Path = 'a.txt'; Content = 'alpha' } | Out-Null

                # No write to the head ref may ever carry the base SHA: that
                # is the zero-commits-ahead state that closes an open PR.
                Should -Invoke -CommandName Invoke-GhApi -Times 0 -Exactly -ParameterFilter {
                    ($Path -eq 'repos/o/r/git/refs/heads/automation/x') -and (($Body -join '') -match 'basebase')
                }
                Should -Invoke -CommandName Invoke-GhApi -Times 0 -Exactly -ParameterFilter {
                    ($Path -eq 'repos/o/r/git/refs') -and (($Body -join '') -match 'refs/heads/automation/x')
                }
            }
        }
        It -Name 'moves an existing head branch to the new commit in one forced PATCH' -Test {
            InModuleScope 'PS.GitHub' {
                Mock -CommandName Invoke-GhApi -MockWith { $null }
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Path -eq 'repos/o/r/git/ref/heads/main' } -MockWith {
                    [PSCustomObject] @{ object = [PSCustomObject] @{ sha = 'basebasebasebasebasebasebasebasebasebase' } }
                }
                # Head branch exists -> non-null probe result -> PATCH path.
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Path -eq 'repos/o/r/git/ref/heads/automation/x' } -MockWith {
                    [PSCustomObject] @{ object = [PSCustomObject] @{ sha = 'oldoldoldoldoldoldoldoldoldoldoldoldoldo' } }
                }
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{ ExitCode = 0; Output = '{"data":{"createCommitOnBranch":{"commit":{"oid":"newcommitoid1234"}}}}'; Arguments = $Arguments; Duration = [System.TimeSpan]::Zero }
                }

                $oid = New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch 'main' -HeadBranch 'automation/x' -Headline 'chore: x' -Addition @{ Path = 'a.txt'; Content = 'alpha' }

                $oid | Should -Be 'newcommitoid1234'
                Should -Invoke -CommandName Invoke-GhApi -Times 1 -Exactly -ParameterFilter {
                    ($Method -eq 'PATCH') -and
                    ($Path -eq 'repos/o/r/git/refs/heads/automation/x') -and
                    (($Body -join '') -match 'newcommitoid1234') -and
                    (($Body -join '') -match '"force":\s*true')
                }
            }
        }
        It -Name 'creates an absent head branch directly at the new commit' -Test {
            InModuleScope 'PS.GitHub' {
                Mock -CommandName Invoke-GhApi -MockWith { $null }
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Path -eq 'repos/o/r/git/ref/heads/main' } -MockWith {
                    [PSCustomObject] @{ object = [PSCustomObject] @{ sha = 'basebasebasebasebasebasebasebasebasebase' } }
                }
                # Head branch absent -> probe returns $null -> POST path.
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Path -eq 'repos/o/r/git/ref/heads/automation/x' } -MockWith { $null }
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{ ExitCode = 0; Output = '{"data":{"createCommitOnBranch":{"commit":{"oid":"newcommitoid1234"}}}}'; Arguments = $Arguments; Duration = [System.TimeSpan]::Zero }
                }

                New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch 'main' -HeadBranch 'automation/x' -Headline 'chore: x' -Addition @{ Path = 'a.txt'; Content = 'alpha' } | Out-Null

                Should -Invoke -CommandName Invoke-GhApi -Times 1 -Exactly -ParameterFilter {
                    ($Method -eq 'POST') -and
                    ($Path -eq 'repos/o/r/git/refs') -and
                    (($Body -join '') -match 'refs/heads/automation/x') -and
                    (($Body -join '') -match 'newcommitoid1234')
                }
                Should -Invoke -CommandName Invoke-GhApi -Times 0 -Exactly -ParameterFilter { $Method -eq 'PATCH' }
            }
        }
        It -Name 'passes -AllowNotFound on the head-ref existence probe' -Test {
            InModuleScope 'PS.GitHub' {
                Mock -CommandName Invoke-GhApi -MockWith { $null }
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Path -eq 'repos/o/r/git/ref/heads/main' } -MockWith {
                    [PSCustomObject] @{ object = [PSCustomObject] @{ sha = 'basebasebasebasebasebasebasebasebasebase' } }
                }
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{ ExitCode = 0; Output = '{"data":{"createCommitOnBranch":{"commit":{"oid":"oid"}}}}'; Arguments = $Arguments; Duration = [System.TimeSpan]::Zero }
                }

                New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch 'main' -HeadBranch 'automation/x' -Headline 'chore: x' -Addition @{ Path = 'a.txt'; Content = 'alpha' } | Out-Null

                Should -Invoke -CommandName Invoke-GhApi -Times 1 -Exactly -ParameterFilter {
                    ($Path -eq 'repos/o/r/git/ref/heads/automation/x') -and $AllowNotFound
                }
            }
        }
    }
    Context -Name 'Throwaway ref cleanup (ADR-10)' -Fixture {
        It -Name 'deletes the throwaway ref after a successful commit' -Test {
            InModuleScope 'PS.GitHub' {
                Mock -CommandName Invoke-GhApi -MockWith { $null }
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Path -eq 'repos/o/r/git/ref/heads/main' } -MockWith {
                    [PSCustomObject] @{ object = [PSCustomObject] @{ sha = 'basebasebasebasebasebasebasebasebasebase' } }
                }
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{ ExitCode = 0; Output = '{"data":{"createCommitOnBranch":{"commit":{"oid":"oid"}}}}'; Arguments = $Arguments; Duration = [System.TimeSpan]::Zero }
                }

                New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch 'main' -HeadBranch 'automation/x' -Headline 'chore: x' -Addition @{ Path = 'a.txt'; Content = 'alpha' } | Out-Null

                Should -Invoke -CommandName Invoke-GhApi -Times 1 -Exactly -ParameterFilter {
                    ($Method -eq 'DELETE') -and ($Path -match '^repos/o/r/git/refs/heads/ps-github/tmp/[0-9a-f]{32}$')
                }
            }
        }
        It -Name 'deletes the throwaway ref when the commit step fails' -Test {
            InModuleScope 'PS.GitHub' {
                Mock -CommandName Invoke-GhApi -MockWith { $null }
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Path -eq 'repos/o/r/git/ref/heads/main' } -MockWith {
                    [PSCustomObject] @{ object = [PSCustomObject] @{ sha = 'basebasebasebasebasebasebasebasebasebase' } }
                }
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{ ExitCode = 1; Output = 'gh: some failure'; Arguments = $Arguments; Duration = [System.TimeSpan]::Zero }
                }

                { New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch 'main' -HeadBranch 'automation/x' -Headline 'chore: x' -Addition @{ Path = 'a.txt'; Content = 'alpha' } } | Should -Throw

                Should -Invoke -CommandName Invoke-GhApi -Times 1 -Exactly -ParameterFilter {
                    ($Method -eq 'DELETE') -and ($Path -match '^repos/o/r/git/refs/heads/ps-github/tmp/')
                }
            }
        }
        It -Name 'deletes the throwaway ref when the head-branch move fails' -Test {
            InModuleScope 'PS.GitHub' {
                Mock -CommandName Invoke-GhApi -MockWith { $null }
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Path -eq 'repos/o/r/git/ref/heads/main' } -MockWith {
                    [PSCustomObject] @{ object = [PSCustomObject] @{ sha = 'basebasebasebasebasebasebasebasebasebase' } }
                }
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Path -eq 'repos/o/r/git/ref/heads/automation/x' } -MockWith {
                    [PSCustomObject] @{ object = [PSCustomObject] @{ sha = 'oldoldoldoldoldoldoldoldoldoldoldoldoldo' } }
                }
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Method -eq 'PATCH' } -MockWith { throw 'ref update rejected' }
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{ ExitCode = 0; Output = '{"data":{"createCommitOnBranch":{"commit":{"oid":"oid"}}}}'; Arguments = $Arguments; Duration = [System.TimeSpan]::Zero }
                }

                { New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch 'main' -HeadBranch 'automation/x' -Headline 'chore: x' -Addition @{ Path = 'a.txt'; Content = 'alpha' } } |
                Should -Throw -ExpectedMessage '*ref update rejected*'

                Should -Invoke -CommandName Invoke-GhApi -Times 1 -Exactly -ParameterFilter {
                    ($Method -eq 'DELETE') -and ($Path -match '^repos/o/r/git/refs/heads/ps-github/tmp/')
                }
            }
        }
        It -Name 'warns rather than masking the original error when cleanup fails' -Test {
            InModuleScope 'PS.GitHub' {
                Mock -CommandName Invoke-GhApi -MockWith { $null }
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Path -eq 'repos/o/r/git/ref/heads/main' } -MockWith {
                    [PSCustomObject] @{ object = [PSCustomObject] @{ sha = 'basebasebasebasebasebasebasebasebasebase' } }
                }
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Method -eq 'DELETE' } -MockWith { throw 'ref delete rejected' }
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{ ExitCode = 0; Output = '{"data":null,"errors":[{"message":"Ref update failed"}]}'; Arguments = $Arguments; Duration = [System.TimeSpan]::Zero }
                }

                # The GraphQL error survives; the cleanup failure does not replace it.
                { New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch 'main' -HeadBranch 'automation/x' -Headline 'chore: x' -Addition @{ Path = 'a.txt'; Content = 'alpha' } -WarningAction SilentlyContinue } |
                Should -Throw -ExpectedMessage '*Ref update failed*'
            }
        }
    }
    Context -Name 'Payload shape' -Fixture {
        It -Name 'base64-encodes Content as UTF-8 and sets expectedHeadOid to the base SHA' -Test {
            InModuleScope 'PS.GitHub' {
                $script:baseSha = '1111111111111111111111111111111111111111'
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Path -like '*git/ref/heads/main' } -MockWith {
                    [PSCustomObject] @{ object = [PSCustomObject] @{ sha = $baseSha } }
                }
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Path -like '*git/ref/heads/automation/x' } -MockWith {
                    [PSCustomObject] @{ object = [PSCustomObject] @{ sha = 'oldoldoldoldoldoldoldoldoldoldoldoldoldo' } }
                }
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Method -in @('PATCH', 'POST', 'DELETE') } -MockWith { $null }
                # Read the payload New-GhBody wrote to the temp file (still on
                # disk during the ScriptBlock) and stash it for assertions.
                Mock -CommandName Invoke-Gh -MockWith {
                    $script:captured = Get-Content -LiteralPath $Arguments[$Arguments.IndexOf('--input') + 1] -Raw | ConvertFrom-Json
                    [PSCustomObject] @{ ExitCode = 0; Output = '{"data":{"createCommitOnBranch":{"commit":{"oid":"oid"}}}}'; Arguments = $Arguments; Duration = [System.TimeSpan]::Zero }
                }

                # Non-ASCII headline built at runtime (source stays ASCII) to
                # exercise the UTF-8 round-trip through New-GhBody's temp file.
                $headline = 'h' + [System.Char] 0x00E9 + 'llo'
                New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch 'main' -HeadBranch 'automation/x' -Headline $headline -Addition @{ Path = 'a.txt'; Content = 'alpha' } | Out-Null

                $inputObj = $script:captured.variables.input
                $inputObj.expectedHeadOid | Should -Be $baseSha
                $inputObj.branch.repositoryNameWithOwner | Should -Be 'o/r'
                $inputObj.branch.branchName | Should -BeLike 'ps-github/tmp/*'
                $inputObj.message.headline | Should -Be $headline
                $expectedB64 = [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes('alpha'))
                $inputObj.fileChanges.additions[0].path | Should -Be 'a.txt'
                $inputObj.fileChanges.additions[0].contents | Should -Be $expectedB64
            }
        }
        It -Name 'supports multiple additions and deletions' -Test {
            InModuleScope 'PS.GitHub' {
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Path -like '*git/ref/heads/main' } -MockWith {
                    [PSCustomObject] @{ object = [PSCustomObject] @{ sha = 'basebasebasebasebasebasebasebasebasebase' } }
                }
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Path -like '*git/ref/heads/automation/x' } -MockWith {
                    [PSCustomObject] @{ object = [PSCustomObject] @{ sha = 'oldoldoldoldoldoldoldoldoldoldoldoldoldo' } }
                }
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Method -in @('PATCH', 'POST', 'DELETE') } -MockWith { $null }
                Mock -CommandName Invoke-Gh -MockWith {
                    $script:captured = Get-Content -LiteralPath $Arguments[$Arguments.IndexOf('--input') + 1] -Raw | ConvertFrom-Json
                    [PSCustomObject] @{ ExitCode = 0; Output = '{"data":{"createCommitOnBranch":{"commit":{"oid":"oid"}}}}'; Arguments = $Arguments; Duration = [System.TimeSpan]::Zero }
                }

                $additions = @(
                    @{ Path = 'a.txt'; Content = 'alpha' }
                    @{ Path = 'b.txt'; Content = 'beta' }
                )
                New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch 'main' -HeadBranch 'automation/x' -Headline 'chore: multi' -Addition $additions -Deletion 'old.txt' | Out-Null

                $fc = $script:captured.variables.input.fileChanges
                $fc.additions.Count | Should -Be 2
                $fc.additions.path | Should -Contain 'a.txt'
                $fc.additions.path | Should -Contain 'b.txt'
                $fc.deletions.Count | Should -Be 1
                $fc.deletions[0].path | Should -Be 'old.txt'
            }
        }
        It -Name 'reads bytes from a LiteralPath addition' -Test {
            InModuleScope 'PS.GitHub' {
                $script:srcFile = Join-Path -Path $TestDrive -ChildPath 'src.bin'
                [System.IO.File]::WriteAllBytes($script:srcFile, [byte[]] (1, 2, 3, 250, 251))
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Path -like '*git/ref/heads/main' } -MockWith {
                    [PSCustomObject] @{ object = [PSCustomObject] @{ sha = 'basebasebasebasebasebasebasebasebasebase' } }
                }
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Path -like '*git/ref/heads/automation/x' } -MockWith {
                    [PSCustomObject] @{ object = [PSCustomObject] @{ sha = 'oldoldoldoldoldoldoldoldoldoldoldoldoldo' } }
                }
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Method -in @('PATCH', 'POST', 'DELETE') } -MockWith { $null }
                Mock -CommandName Invoke-Gh -MockWith {
                    $script:captured = Get-Content -LiteralPath $Arguments[$Arguments.IndexOf('--input') + 1] -Raw | ConvertFrom-Json
                    [PSCustomObject] @{ ExitCode = 0; Output = '{"data":{"createCommitOnBranch":{"commit":{"oid":"oid"}}}}'; Arguments = $Arguments; Duration = [System.TimeSpan]::Zero }
                }

                New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch 'main' -HeadBranch 'automation/x' -Headline 'chore: bin' -Addition @{ Path = 'data.bin'; LiteralPath = $script:srcFile } | Out-Null

                $expectedB64 = [System.Convert]::ToBase64String([byte[]] (1, 2, 3, 250, 251))
                $script:captured.variables.input.fileChanges.additions[0].contents | Should -Be $expectedB64
            }
        }
    }
    Context -Name 'Line endings (ADR-12)' -Fixture {
        BeforeEach {
            InModuleScope 'PS.GitHub' {
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Path -like '*git/ref/heads/main' } -MockWith {
                    [PSCustomObject] @{ object = [PSCustomObject] @{ sha = 'basebasebasebasebasebasebasebasebasebase' } }
                }
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Path -like '*git/ref/heads/automation/x' } -MockWith { $null }
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Method -in @('PATCH', 'POST', 'DELETE') } -MockWith { $null }
                Mock -CommandName Invoke-Gh -MockWith {
                    $script:captured = Get-Content -LiteralPath $Arguments[$Arguments.IndexOf('--input') + 1] -Raw | ConvertFrom-Json
                    [PSCustomObject] @{ ExitCode = 0; Output = '{"data":{"createCommitOnBranch":{"commit":{"oid":"oid"}}}}'; Arguments = $Arguments; Duration = [System.TimeSpan]::Zero }
                }
            }
        }
        It -Name 'leaves LF content unchanged with no warning (<Source>)' -ForEach @(
            @{ Source = 'Content' }
            @{ Source = 'LiteralPath' }
        ) -Test {
            InModuleScope 'PS.GitHub' -Parameters @{ Source = $Source } {
                $text = 'a{0}b{0}' -f [char] 10
                $bytes = [System.Text.Encoding]::UTF8.GetBytes($text)
                $addition = @{ Path = 'a.txt' }
                if ($Source -eq 'Content') { $addition.Content = $text }
                else {
                    $f = Join-Path -Path $TestDrive -ChildPath 'lf.txt'
                    [System.IO.File]::WriteAllBytes($f, $bytes)
                    $addition.LiteralPath = $f
                }
                New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch 'main' -HeadBranch 'automation/x' -Headline 'x' -Addition $addition -WarningVariable w -WarningAction SilentlyContinue | Out-Null
                $w | Should -BeNullOrEmpty
                $script:captured.variables.input.fileChanges.additions[0].contents | Should -Be ([System.Convert]::ToBase64String($bytes))
            }
        }
        It -Name 'warns on CRLF text and commits it unchanged (<Source>)' -ForEach @(
            @{ Source = 'Content' }
            @{ Source = 'LiteralPath' }
        ) -Test {
            InModuleScope 'PS.GitHub' -Parameters @{ Source = $Source } {
                $text = 'a{0}b{0}' -f ([char] 13 + [char] 10)
                $bytes = [System.Text.Encoding]::UTF8.GetBytes($text)
                $addition = @{ Path = 'crlf.tf' }
                if ($Source -eq 'Content') { $addition.Content = $text }
                else {
                    $f = Join-Path -Path $TestDrive -ChildPath 'crlf.txt'
                    [System.IO.File]::WriteAllBytes($f, $bytes)
                    $addition.LiteralPath = $f
                }
                New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch 'main' -HeadBranch 'automation/x' -Headline 'x' -Addition $addition -WarningVariable w -WarningAction SilentlyContinue | Out-Null
                @($w).Count | Should -Be 1
                "$($w[0])" | Should -BeLike '*crlf.tf*CRLF*'
                $script:captured.variables.input.fileChanges.additions[0].contents | Should -Be ([System.Convert]::ToBase64String($bytes))
            }
        }
        It -Name 'normalizes CRLF to LF with -NormalizeLineEndings and does not warn (<Source>)' -ForEach @(
            @{ Source = 'Content' }
            @{ Source = 'LiteralPath' }
        ) -Test {
            InModuleScope 'PS.GitHub' -Parameters @{ Source = $Source } {
                # CRLF, a lone CR that must survive, and a trailing CRLF.
                $in = [byte[]] (0x61, 0x0D, 0x0A, 0x62, 0x0D, 0x63, 0x0D, 0x0A)
                $expected = [byte[]] (0x61, 0x0A, 0x62, 0x0D, 0x63, 0x0A)
                $addition = @{ Path = 'crlf.txt' }
                if ($Source -eq 'Content') { $addition.Content = [System.Text.Encoding]::UTF8.GetString($in) }
                else {
                    $f = Join-Path -Path $TestDrive -ChildPath 'crlf2.txt'
                    [System.IO.File]::WriteAllBytes($f, $in)
                    $addition.LiteralPath = $f
                }
                New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch 'main' -HeadBranch 'automation/x' -Headline 'x' -Addition $addition -NormalizeLineEndings -WarningVariable w -WarningAction SilentlyContinue | Out-Null
                $w | Should -BeNullOrEmpty
                $script:captured.variables.input.fileChanges.additions[0].contents | Should -Be ([System.Convert]::ToBase64String($expected))
            }
        }
        It -Name 'preserves a UTF-8 BOM when normalizing' -Test {
            InModuleScope 'PS.GitHub' {
                $in = [byte[]] (0xEF, 0xBB, 0xBF, 0x61, 0x0D, 0x0A)
                $f = Join-Path -Path $TestDrive -ChildPath 'bom.txt'
                [System.IO.File]::WriteAllBytes($f, $in)
                New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch 'main' -HeadBranch 'automation/x' -Headline 'x' -Addition @{ Path = 'bom.txt'; LiteralPath = $f } -NormalizeLineEndings | Out-Null
                $script:captured.variables.input.fileChanges.additions[0].contents | Should -Be ([System.Convert]::ToBase64String([byte[]] (0xEF, 0xBB, 0xBF, 0x61, 0x0A)))
            }
        }
        It -Name 'never alters or warns on binary content (NormalizeLineEndings=<Switch>)' -ForEach @(
            @{ Switch = $false }
            @{ Switch = $true }
        ) -Test {
            InModuleScope 'PS.GitHub' -Parameters @{ Switch = $Switch } {
                $bytes = [byte[]] (0x00, 0x0D, 0x0A, 0xFF, 0x0D, 0x0A)
                $f = Join-Path -Path $TestDrive -ChildPath 'bin.dat'
                [System.IO.File]::WriteAllBytes($f, $bytes)
                $p = @{ NameWithOwner = 'o/r'; BaseBranch = 'main'; HeadBranch = 'automation/x'; Headline = 'x'; Addition = @{ Path = 'bin.dat'; LiteralPath = $f }; NormalizeLineEndings = $Switch }
                New-GhSignedCommit @p -WarningVariable w -WarningAction SilentlyContinue | Out-Null
                $w | Should -BeNullOrEmpty
                $script:captured.variables.input.fileChanges.additions[0].contents | Should -Be ([System.Convert]::ToBase64String($bytes))
            }
        }
        It -Name 'warns only for the CRLF addition in a mixed change set' -Test {
            InModuleScope 'PS.GitHub' {
                $adds = @(
                    @{ Path = 'lf.txt'; Content = ('a{0}' -f [char] 10) }
                    @{ Path = 'crlf.txt'; Content = ('a{0}' -f ([char] 13 + [char] 10)) }
                )
                New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch 'main' -HeadBranch 'automation/x' -Headline 'x' -Addition $adds -WarningVariable w -WarningAction SilentlyContinue | Out-Null
                @($w).Count | Should -Be 1
                "$($w[0])" | Should -BeLike '*crlf.txt*'
            }
        }
        It -Name 'surfaces the warning under -WhatIf without committing' -Test {
            InModuleScope 'PS.GitHub' {
                $crlf = 'a{0}' -f ([char] 13 + [char] 10)
                New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch 'main' -HeadBranch 'automation/x' -Headline 'x' -Addition @{ Path = 'c.txt'; Content = $crlf } -WhatIf -WarningVariable w -WarningAction SilentlyContinue | Out-Null
                @($w).Count | Should -Be 1
                Should -Invoke -CommandName Invoke-Gh -Times 0 -Exactly
            }
        }
    }
    Context -Name 'GraphQL error handling' -Fixture {
        It -Name 'throws when the GraphQL response carries an errors array (HTTP 200 on error)' -Test {
            InModuleScope 'PS.GitHub' {
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Path -like '*git/ref/heads/main' } -MockWith {
                    [PSCustomObject] @{ object = [PSCustomObject] @{ sha = 'basebasebasebasebasebasebasebasebasebase' } }
                }
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Path -like '*git/ref/heads/automation/x' } -MockWith {
                    [PSCustomObject] @{ object = [PSCustomObject] @{ sha = 'oldoldoldoldoldoldoldoldoldoldoldoldoldo' } }
                }
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Method -in @('PATCH', 'POST', 'DELETE') } -MockWith { $null }
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{ ExitCode = 0; Output = '{"data":null,"errors":[{"message":"Ref update failed"}]}'; Arguments = $Arguments; Duration = [System.TimeSpan]::Zero }
                }

                { New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch 'main' -HeadBranch 'automation/x' -Headline 'chore: x' -Addition @{ Path = 'a.txt'; Content = 'alpha' } } |
                Should -Throw -ExpectedMessage '*Ref update failed*'
            }
        }
        It -Name 'throws when the GraphQL call exits non-zero' -Test {
            InModuleScope 'PS.GitHub' {
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Path -like '*git/ref/heads/main' } -MockWith {
                    [PSCustomObject] @{ object = [PSCustomObject] @{ sha = 'basebasebasebasebasebasebasebasebasebase' } }
                }
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Path -like '*git/ref/heads/automation/x' } -MockWith {
                    [PSCustomObject] @{ object = [PSCustomObject] @{ sha = 'oldoldoldoldoldoldoldoldoldoldoldoldoldo' } }
                }
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Method -in @('PATCH', 'POST', 'DELETE') } -MockWith { $null }
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{ ExitCode = 1; Output = 'gh: some failure'; Arguments = $Arguments; Duration = [System.TimeSpan]::Zero }
                }

                { New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch 'main' -HeadBranch 'automation/x' -Headline 'chore: x' -Addition @{ Path = 'a.txt'; Content = 'alpha' } } |
                Should -Throw -ExpectedMessage '*createCommitOnBranch call failed*'
            }
        }
    }
    Context -Name 'Change-set validation' -Fixture {
        It -Name 'throws when neither -Addition nor -Deletion is supplied' -Test {
            InModuleScope 'PS.GitHub' {
                { New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch 'main' -HeadBranch 'automation/x' -Headline 'chore: x' } |
                Should -Throw -ExpectedMessage '*At least one -Addition or -Deletion*'
            }
        }
        It -Name 'throws when an addition has no Path' -Test {
            InModuleScope 'PS.GitHub' {
                { New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch 'main' -HeadBranch 'automation/x' -Headline 'chore: x' -Addition @{ Content = 'alpha' } } |
                Should -Throw -ExpectedMessage '*non-empty Path*'
            }
        }
        It -Name 'throws when an addition has both Content and LiteralPath' -Test {
            InModuleScope 'PS.GitHub' {
                { New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch 'main' -HeadBranch 'automation/x' -Headline 'chore: x' -Addition @{ Path = 'a.txt'; Content = 'alpha'; LiteralPath = './x' } } |
                Should -Throw -ExpectedMessage '*exactly one of Content or LiteralPath*'
            }
        }
        It -Name 'throws when an addition has neither Content nor LiteralPath' -Test {
            InModuleScope 'PS.GitHub' {
                { New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch 'main' -HeadBranch 'automation/x' -Headline 'chore: x' -Addition @{ Path = 'a.txt' } } |
                Should -Throw -ExpectedMessage '*exactly one of Content or LiteralPath*'
            }
        }
        It -Name 'throws when a LiteralPath addition points at a missing file' -Test {
            InModuleScope 'PS.GitHub' {
                { New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch 'main' -HeadBranch 'automation/x' -Headline 'chore: x' -Addition @{ Path = 'a.txt'; LiteralPath = './definitely-not-here.xyz' } } |
                Should -Throw -ExpectedMessage '*LiteralPath not found*'
            }
        }
    }
    Context -Name '-WhatIf' -Fixture {
        It -Name 'performs no branch write and no commit under -WhatIf' -Test {
            InModuleScope 'PS.GitHub' {
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Path -like '*git/ref/heads/main' } -MockWith {
                    [PSCustomObject] @{ object = [PSCustomObject] @{ sha = 'basebasebasebasebasebasebasebasebasebase' } }
                }
                Mock -CommandName Invoke-GhApi -MockWith { $null }
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{ ExitCode = 0; Output = '{}'; Arguments = $Arguments; Duration = [System.TimeSpan]::Zero }
                }

                New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch 'main' -HeadBranch 'automation/x' -Headline 'chore: x' -Addition @{ Path = 'a.txt'; Content = 'alpha' } -WhatIf | Out-Null

                # No throwaway ref is created, so none needs deleting.
                Should -Invoke -CommandName Invoke-GhApi -Times 0 -Exactly -ParameterFilter { $Method -in @('PATCH', 'POST', 'DELETE') }
                Should -Invoke -CommandName Invoke-Gh -Times 0 -Exactly
            }
        }
    }
    Context -Name 'Parameter validation' -Fixture {
        It -Name 'rejects an empty NameWithOwner' -Test {
            { New-GhSignedCommit -NameWithOwner '' -BaseBranch 'main' -HeadBranch 'h' -Headline 'x' -Addition @{ Path = 'a'; Content = 'b' } } | Should -Throw
        }
        It -Name 'rejects an empty BaseBranch' -Test {
            { New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch '' -HeadBranch 'h' -Headline 'x' -Addition @{ Path = 'a'; Content = 'b' } } | Should -Throw
        }
        It -Name 'rejects an empty HeadBranch' -Test {
            { New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch 'main' -HeadBranch '' -Headline 'x' -Addition @{ Path = 'a'; Content = 'b' } } | Should -Throw
        }
        It -Name 'rejects an empty Headline' -Test {
            { New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch 'main' -HeadBranch 'h' -Headline '' -Addition @{ Path = 'a'; Content = 'b' } } | Should -Throw
        }
    }
    Context -Name 'Host targeting (ADR-13)' -Fixture {
        BeforeEach {
            $env:GH_HOST = $null
        }
        AfterEach {
            $env:GH_HOST = $null
        }
        It -Name 'sends every REST call and the GraphQL mutation to -Hostname' -Test {
            InModuleScope 'PS.GitHub' {
                Mock -CommandName Invoke-GhApi -MockWith { $null }
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Path -eq 'repos/o/r/git/ref/heads/main' } -MockWith {
                    [PSCustomObject] @{ object = [PSCustomObject] @{ sha = 'basebasebasebasebasebasebasebasebasebase' } }
                }
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Path -eq 'repos/o/r/git/ref/heads/automation/x' } -MockWith {
                    [PSCustomObject] @{ object = [PSCustomObject] @{ sha = 'oldoldoldoldoldoldoldoldoldoldoldoldoldo' } }
                }
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{ ExitCode = 0; Output = '{"data":{"createCommitOnBranch":{"commit":{"oid":"newcommitoid1234"}}}}'; Arguments = $Arguments; Duration = [System.TimeSpan]::Zero }
                }
                New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch 'main' -HeadBranch 'automation/x' -Headline 'chore: x' -Addition @{ Path = 'a.txt'; Content = 'alpha' } -Hostname 'ghe.example.com' | Out-Null

                # Base read, head probe, staging POST, head PATCH, staging DELETE.
                Should -Invoke -CommandName Invoke-GhApi -Times 5 -Exactly -ParameterFilter { $Hostname -eq 'ghe.example.com' }
                Should -Invoke -CommandName Invoke-GhApi -Times 0 -Exactly -ParameterFilter { $Hostname -ne 'ghe.example.com' }
                Should -Invoke -CommandName Invoke-Gh -Times 1 -Exactly -ParameterFilter {
                    $i = [System.Array]::IndexOf($Arguments, '--hostname')
                    $Arguments[1] -eq 'graphql' -and $i -ge 0 -and $Arguments[$i + 1] -eq 'ghe.example.com'
                }
            }
        }
        It -Name 'resolves the default host from GH_HOST for every call' -Test {
            InModuleScope 'PS.GitHub' {
                $env:GH_HOST = 'ghe.example.com'
                Mock -CommandName Invoke-GhApi -MockWith { $null }
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Path -eq 'repos/o/r/git/ref/heads/main' } -MockWith {
                    [PSCustomObject] @{ object = [PSCustomObject] @{ sha = 'basebasebasebasebasebasebasebasebasebase' } }
                }
                Mock -CommandName Invoke-GhApi -ParameterFilter { $Path -eq 'repos/o/r/git/ref/heads/automation/x' } -MockWith {
                    [PSCustomObject] @{ object = [PSCustomObject] @{ sha = 'oldoldoldoldoldoldoldoldoldoldoldoldoldo' } }
                }
                Mock -CommandName Invoke-Gh -MockWith {
                    [PSCustomObject] @{ ExitCode = 0; Output = '{"data":{"createCommitOnBranch":{"commit":{"oid":"newcommitoid1234"}}}}'; Arguments = $Arguments; Duration = [System.TimeSpan]::Zero }
                }
                New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch 'main' -HeadBranch 'automation/x' -Headline 'chore: x' -Addition @{ Path = 'a.txt'; Content = 'alpha' } | Out-Null

                Should -Invoke -CommandName Invoke-GhApi -Times 0 -Exactly -ParameterFilter { $Hostname -ne 'ghe.example.com' }
                Should -Invoke -CommandName Invoke-Gh -Times 1 -Exactly -ParameterFilter {
                    $i = [System.Array]::IndexOf($Arguments, '--hostname')
                    $i -ge 0 -and $Arguments[$i + 1] -eq 'ghe.example.com'
                }
            }
        }
        It -Name 'rejects an empty -Hostname' -Test {
            { New-GhSignedCommit -NameWithOwner 'o/r' -BaseBranch 'main' -HeadBranch 'h' -Headline 'x' -Addition @{ Path = 'a'; Content = 'b' } -Hostname '' } | Should -Throw
        }
    }}

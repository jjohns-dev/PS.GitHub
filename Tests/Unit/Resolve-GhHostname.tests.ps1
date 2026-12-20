#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

# Tests for Private/Resolve-GhHostname.ps1: the host rule every gh-calling
# function shares (ADR-13). -Hostname, else $env:GH_HOST, else github.com.

BeforeAll {
    $script:ProjectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $script:ManifestPath = Join-Path -Path $script:ProjectRoot -ChildPath 'PS.GitHub.psd1'
    # psake's ImportStagingModule task may have already loaded the staged copy
    # of the module before Pester runs. InModuleScope requires exactly one
    # loaded instance, so tear down any pre-existing copy first.
    Get-Module -Name 'PS.GitHub' | Remove-Module -Force
    Import-Module -Name $script:ManifestPath -Force -ErrorAction Stop
    $script:SavedGhHost = $env:GH_HOST
}

AfterAll {
    $env:GH_HOST = $script:SavedGhHost
    Remove-Module -Name 'PS.GitHub' -Force -ErrorAction SilentlyContinue
}

Describe -Name 'Resolve-GhHostname' -Fixture {
    BeforeEach {
        $env:GH_HOST = $null
    }
    It -Name 'returns github.com when neither -Hostname nor GH_HOST is set' -Test {
        InModuleScope 'PS.GitHub' {
            Resolve-GhHostname | Should -Be 'github.com'
            Resolve-GhHostname -Hostname '' | Should -Be 'github.com'
            Resolve-GhHostname -Hostname $null | Should -Be 'github.com'
        }
    }
    It -Name 'returns GH_HOST when -Hostname is not given' -Test {
        InModuleScope 'PS.GitHub' {
            $env:GH_HOST = 'ghe.example.com'
            Resolve-GhHostname | Should -Be 'ghe.example.com'
        }
    }
    It -Name 'prefers -Hostname over GH_HOST' -Test {
        InModuleScope 'PS.GitHub' {
            $env:GH_HOST = 'ghe.example.com'
            Resolve-GhHostname -Hostname 'other.example.com' | Should -Be 'other.example.com'
        }
    }
    It -Name 'ignores a whitespace-only GH_HOST' -Test {
        InModuleScope 'PS.GitHub' {
            $env:GH_HOST = ' '
            Resolve-GhHostname | Should -Be 'github.com'
        }
    }
    It -Name 'is not exported' -Test {
        (Get-Command -Module 'PS.GitHub').Name | Should -Not -Contain 'Resolve-GhHostname'
    }
}

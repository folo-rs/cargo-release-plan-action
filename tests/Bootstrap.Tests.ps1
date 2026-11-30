#Requires -Version 7.6

BeforeAll {
    Import-Module "$PSScriptRoot/../scripts/Bootstrap.psm1" -Force
}

Describe 'Installation selection' {
    BeforeEach {
        $script:Parameters = @{
            ActionPath = Join-Path $TestDrive 'action'
            Method = 'install'
            SourcePath = Join-Path $TestDrive 'source'
            TemporaryDirectory = $TestDrive
            RunnerOS = 'Linux'
            RunnerArch = 'X64'
        }
        New-Item $script:Parameters.ActionPath -ItemType Directory -Force | Out-Null
        Copy-Item "$PSScriptRoot/fixtures/release.json" (Join-Path $script:Parameters.ActionPath 'release.json')
    }

    It 'keys released binaries by exact manifest, operating system and architecture' {
        $original = Get-InstallationSettings @script:Parameters
        $script:Parameters.RunnerArch = 'ARM64'
        $arm = Get-InstallationSettings @script:Parameters
        $arm.CacheKey | Should -Not -Be $original.CacheKey
        $script:Parameters.RunnerOS = 'Windows'
        $windows = Get-InstallationSettings @script:Parameters
        $windows.CacheKey | Should -Not -Be $arm.CacheKey
        $script:Parameters.RunnerOS = 'Linux'
        $script:Parameters.RunnerArch = 'X64'
        $script:Parameters.Method = 'binstall'
        $binary = Get-InstallationSettings @script:Parameters
        $binary.CacheKey | Should -Not -Be $original.CacheKey
        $binary.Root | Should -Not -Be $original.Root
        $script:Parameters.Method = 'install'
        $manifestPath = Join-Path $script:Parameters.ActionPath 'release.json'
        (Get-Content $manifestPath -Raw).Replace('0.9.0', '0.9.1') | Set-Content $manifestPath
        $updated = Get-InstallationSettings @script:Parameters
        $updated.CacheKey | Should -Not -Be $original.CacheKey
        $updated.Root | Should -Not -Be $original.Root
    }

    It 'selects exact released controller settings from the manifest' {
        $script:Parameters.ActionPath = (Resolve-Path "$PSScriptRoot/..").Path
        $release = Get-Content (Join-Path $script:Parameters.ActionPath 'release.json') -Raw | ConvertFrom-Json -AsHashtable
        $settings = Get-InstallationSettings @script:Parameters
        $settings.Version | Should -Be $release.tools.'cargo-release-plan'.version
        $settings.BinstallVersion | Should -Be $release.cargo_binstall_version
        $settings.Target | Should -Be 'x86_64-unknown-linux-gnu'
    }

    It 'rejects an unavailable release manifest rather than using test pins' {
        Remove-Item (Join-Path $script:Parameters.ActionPath 'release.json')
        { Get-InstallationSettings @script:Parameters } | Should -Throw '*Action installation is blocked*'
    }

    It 'rejects floating versions and unsupported manifest schemas' -ForEach @(
        @{ Before = '"0.9.0"'; After = '"latest"' }
        @{ Before = '"schema_version": 1'; After = '"schema_version": 2' }
    ) {
        $manifestPath = Join-Path $script:Parameters.ActionPath 'release.json'
        (Get-Content $manifestPath -Raw).Replace($Before, $After) | Set-Content $manifestPath
        { Get-InstallationSettings @script:Parameters } | Should -Throw
    }

    It 'rejects targets with no promised native archive' {
        $script:Parameters.RunnerOS = 'macOS'
        { Get-InstallationSettings @script:Parameters } | Should -Throw '*Unsupported native platform*'
    }

    It 'selects source independently of released executable pins and caches' {
        $package = Join-Path $script:Parameters.SourcePath 'packages/cargo-release-plan'
        New-Item $package -ItemType Directory -Force | Out-Null
        '' | Set-Content (Join-Path $package 'Cargo.toml')
        $script:Parameters.Method = 'path'
        $settings = Get-InstallationSettings @script:Parameters
        $settings.CacheKey | Should -Be ''
        $settings.Version | Should -BeNullOrEmpty
        $settings.Root | Should -Be (Join-Path $TestDrive 'cargo-release-plan-source')
        $settings.Toolchain | Should -Be '1.98.1'
    }

    It 'takes the source-install compiler from the same release manifest' {
        $package = Join-Path $script:Parameters.SourcePath 'packages/cargo-release-plan'
        New-Item $package -ItemType Directory -Force | Out-Null
        '' | Set-Content (Join-Path $package 'Cargo.toml')
        $manifestPath = Join-Path $script:Parameters.ActionPath 'release.json'
        (Get-Content $manifestPath -Raw).Replace('1.98.1', '1.99.0') | Set-Content $manifestPath
        $script:Parameters.Method = 'path'
        (Get-InstallationSettings @script:Parameters).Toolchain | Should -Be '1.99.0'
    }
}

Describe 'Executable installation' {
    BeforeEach {
        $script:Settings = @{
            Method = 'install'
            Root = Join-Path $TestDrive 'tools'
            Toolchain = '1.98.1'
            Version = '0.9.0'
            Target = 'x86_64-unknown-linux-gnu'
            BinstallVersion = '1.23.0'
            PackagePath = Join-Path $TestDrive 'source/packages/cargo-release-plan'
        }
        Mock Invoke-BootstrapCommand -ModuleName Bootstrap {
            if ($Arguments -contains '--version' -and $Executable -like '*cargo-release-plan*') {
                'cargo-release-plan 0.9.0'
            }
            elseif ($Arguments -contains 'metadata') {
                '{"packages":[{"name":"cargo-release-plan","version":"0.9.0"}]}'
            }
        }
        Mock Test-Path -ModuleName Bootstrap { $false }
    }

    It 'installs the exact published package with the pinned compiler and lockfile' {
        Install-ReleasePlan $script:Settings | Should -Match 'cargo-release-plan'
        Should -Invoke Invoke-BootstrapCommand -ModuleName Bootstrap -Times 1 -ParameterFilter {
            $Executable -eq 'cargo' -and $Arguments[0] -eq '+1.98.1' -and
            $Arguments -contains 'install' -and $Arguments -contains '--locked' -and
            $Arguments -contains '=0.9.0'
        }
    }

    It 'verifies an existing released executable without rebuilding' {
        Mock Test-Path -ModuleName Bootstrap { $true }
        Install-ReleasePlan $script:Settings | Should -Match 'cargo-release-plan'
        Should -Invoke Invoke-BootstrapCommand -ModuleName Bootstrap -Times 0 -ParameterFilter { $Executable -eq 'cargo' }
    }

    It 'rejects a stale executable identity even on a cache hit' {
        Mock Test-Path -ModuleName Bootstrap { $true }
        Mock Invoke-BootstrapCommand -ModuleName Bootstrap { 'cargo-release-plan 0.3.0' }
        { Install-ReleasePlan $script:Settings } | Should -Throw '*identity mismatch*'
    }

    It 'always builds selected source even when a same-version executable exists' {
        Mock Test-Path -ModuleName Bootstrap { $true }
        $script:Settings.Method = 'path'
        $script:Settings.Version = $null
        Install-ReleasePlan $script:Settings | Should -Match 'cargo-release-plan'
        $script:Settings.Version | Should -Be '0.9.0'
        Should -Invoke Invoke-BootstrapCommand -ModuleName Bootstrap -Times 1 -ParameterFilter {
            $Executable -eq 'cargo' -and $Arguments -contains 'install' -and
            $Arguments -contains '--path' -and $Arguments -contains '--force' -and
            $Arguments -contains '--locked' -and $Arguments[0] -eq '+1.98.1'
        }
    }

    It 'uses exact binstall pins and permits normal source fallback' {
        $script:Settings.Method = 'binstall'
        Mock Invoke-BootstrapCommand -ModuleName Bootstrap -ParameterFilter {
            $Executable -like '*cargo-binstall*'
        } {
            $env:RUSTUP_TOOLCHAIN | Should -Be '1.98.1'
        }
        Install-ReleasePlan $script:Settings | Should -Match 'cargo-release-plan'
        Should -Invoke Invoke-BootstrapCommand -ModuleName Bootstrap -Times 1 -ParameterFilter {
            $Executable -eq 'cargo' -and $Arguments -contains '=1.23.0'
        }
        Should -Invoke Invoke-BootstrapCommand -ModuleName Bootstrap -Times 1 -ParameterFilter {
            $Executable -like '*cargo-binstall*' -and $Arguments -contains '=0.9.0' -and
            $Arguments -contains '--locked' -and $Arguments -contains '--no-confirm' -and
            $Arguments -contains '--root' -and $Arguments -contains $script:Settings.Root -and
            $Arguments -notcontains '--install-path' -and $Arguments -notcontains '--strategies'
        }
    }

    It 'retries a failed cargo-binstall bootstrap once with the same inputs' {
        $script:Settings.Method = 'binstall'
        $script:BootstrapAttempts = 0
        Mock Invoke-BootstrapCommand -ModuleName Bootstrap -ParameterFilter {
            $Executable -eq 'cargo' -and $Arguments -contains 'cargo-binstall'
        } {
            $script:BootstrapAttempts++
            if ($script:BootstrapAttempts -eq 1) { throw 'Transient bootstrap failure.' }
        }

        Install-ReleasePlan $script:Settings | Should -Match 'cargo-release-plan'
        Should -Invoke Invoke-BootstrapCommand -ModuleName Bootstrap -Times 2 -Exactly -ParameterFilter {
            $Executable -eq 'cargo' -and $Arguments[0] -eq '+1.98.1' -and
            $Arguments -contains 'cargo-binstall' -and $Arguments -contains '=1.23.0' -and
            $Arguments -contains '--locked' -and $Arguments -contains '--root'
        }
    }

    It 'fails when the cargo-binstall bootstrap retry fails' {
        $script:Settings.Method = 'binstall'
        Mock Invoke-BootstrapCommand -ModuleName Bootstrap -ParameterFilter {
            $Executable -eq 'cargo' -and $Arguments -contains 'cargo-binstall'
        } { throw 'Persistent bootstrap failure.' }

        { Install-ReleasePlan $script:Settings } | Should -Throw '*Persistent bootstrap failure*'
        Should -Invoke Invoke-BootstrapCommand -ModuleName Bootstrap -Times 2 -Exactly -ParameterFilter {
            $Executable -eq 'cargo' -and $Arguments -contains 'cargo-binstall'
        }
        Should -Invoke Invoke-BootstrapCommand -ModuleName Bootstrap -Times 0 -ParameterFilter {
            $Executable -like '*cargo-binstall*'
        }
    }

    It 'restricts archive acceptance to publisher metadata without source fallback' {
        $script:Settings.Method = 'binstall'
        Install-ReleasePlan $script:Settings -ArchiveOnly | Should -Match 'cargo-release-plan'
        Should -Invoke Invoke-BootstrapCommand -ModuleName Bootstrap -Times 1 -ParameterFilter {
            $Executable -like '*cargo-binstall*' -and
            $Arguments -contains '--strategies' -and $Arguments -contains 'crate-meta-data'
        }
    }

    It 'propagates installation failures without claiming executable success' {
        Mock Invoke-BootstrapCommand -ModuleName Bootstrap { throw 'Installation failed.' }
        { Install-ReleasePlan $script:Settings } | Should -Throw '*Installation failed*'
    }
}

Describe 'External checker installation' {
    BeforeEach {
        $script:CheckerSettings = @{
            Method = 'path'
            Root = Join-Path $TestDrive 'controller'
            Toolchain = '1.98.1'
            Target = 'x86_64-unknown-linux-gnu'
        }
        Mock Test-Path -ModuleName Bootstrap { $false }
        Mock Invoke-BootstrapCommand -ModuleName Bootstrap {
            if ($Executable -like '*cargo-semver-checks*') { 'cargo-semver-checks 0.50.0' }
        }
    }

    It 'pins the external checker independently of source-controller version' {
        $action = (Resolve-Path "$PSScriptRoot/..").Path
        Install-CompatibilityChecker -ActionPath $action -Settings $script:CheckerSettings | Should -Match 'cargo-semver-checks'
        Should -Invoke Invoke-BootstrapCommand -ModuleName Bootstrap -Times 1 -ParameterFilter {
            $Executable -like '*cargo-binstall*' -and $Arguments -contains '=0.50.0'
        }
    }

    It 'uses the bounded cargo-binstall bootstrap retry for the external checker' {
        $script:BootstrapAttempts = 0
        Mock Invoke-BootstrapCommand -ModuleName Bootstrap -ParameterFilter {
            $Executable -eq 'cargo' -and $Arguments -contains 'cargo-binstall'
        } {
            $script:BootstrapAttempts++
            if ($script:BootstrapAttempts -eq 1) { throw 'Transient checker bootstrap failure.' }
        }

        Install-CompatibilityChecker -ActionPath (Resolve-Path "$PSScriptRoot/..").Path -Settings $script:CheckerSettings |
            Should -Match 'cargo-semver-checks'
        Should -Invoke Invoke-BootstrapCommand -ModuleName Bootstrap -Times 2 -Exactly -ParameterFilter {
            $Executable -eq 'cargo' -and $Arguments -contains 'cargo-binstall' -and
            $Arguments -contains '=1.23.0'
        }
    }

    It 'honors published-source installation for the external checker' {
        $script:CheckerSettings.Method = 'install'
        Install-CompatibilityChecker -ActionPath (Resolve-Path "$PSScriptRoot/..").Path -Settings $script:CheckerSettings
        Should -Invoke Invoke-BootstrapCommand -ModuleName Bootstrap -Times 1 -ParameterFilter {
            $Executable -eq 'cargo' -and $Arguments -contains 'cargo-semver-checks' -and $Arguments -contains '--locked' -and $Arguments -contains '=0.50.0'
        }
    }

    It 'rejects a wrong checker executable even when it exists' {
        Mock Test-Path -ModuleName Bootstrap { $true }
        Mock Invoke-BootstrapCommand -ModuleName Bootstrap { 'cargo-semver-checks 0.49.0' }
        { Install-CompatibilityChecker -ActionPath (Resolve-Path "$PSScriptRoot/..").Path -Settings $script:CheckerSettings } |
            Should -Throw '*identity mismatch*'
    }
}

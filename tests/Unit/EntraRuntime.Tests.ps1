BeforeAll {
    $script:root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    Import-Module (Join-Path $script:root 'src\SimpleSqlAssessment\SimpleSqlAssessment.psd1') -Force
    $script:runtimeProbe = Join-Path $TestDrive 'probe-runtime.ps1'
    @'
param([string]$Root, [switch]$PreloadIncompatible)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $Root 'src\SimpleSqlAssessment\SimpleSqlAssessment.psd1') -Force
& (Get-Module SimpleSqlAssessment) {
    param($PreloadIncompatible)
    if ($PreloadIncompatible) {
        Initialize-SsaSqlLibrary
        $null = [Type]::GetType('Microsoft.Identity.Client.PublicClientApplicationBuilder, Microsoft.Identity.Client', $true)
        $method = [Microsoft.Data.SqlClient.ActiveDirectoryAuthenticationProvider].GetMethod('CreateClientAppInstance', [Reflection.BindingFlags]'Static,Instance,NonPublic')
        try {
            [Runtime.CompilerServices.RuntimeHelpers]::PrepareMethod($method.MethodHandle)
            throw 'The bundled assembly did not reproduce the missing method.'
        } catch {
            if ($_.Exception.ToString() -notmatch 'WithParentActivityOrWindow') { throw }
        }
        try {
            $null = New-SsaSqlConnection -SqlInstance 'fixture.invalid' -Authentication EntraInteractive
            throw 'The incompatible runtime was not rejected.'
        } catch {
            if ($_.Exception.Message -notlike 'An incompatible Microsoft.Identity.Client*') { throw }
            if ($_.Exception.Message -notmatch 'NoProfile') { throw }
        }
        'Conflict detected before connecting.'
    } else {
        $connection = New-SsaSqlConnection -SqlInstance 'fixture.invalid' -Authentication EntraInteractive
        try {
            $method = [Microsoft.Data.SqlClient.ActiveDirectoryAuthenticationProvider].GetMethod('CreateClientAppInstance', [Reflection.BindingFlags]'Static,Instance,NonPublic')
            [Runtime.CompilerServices.RuntimeHelpers]::PrepareMethod($method.MethodHandle)
            if ($connection.State -ne 'Closed') { throw 'Offline probe unexpectedly opened a connection.' }
            'Interactive client builder compiled without connecting.'
        } finally { $connection.Dispose() }
    }
} $PreloadIncompatible
'@ | Set-Content -LiteralPath $script:runtimeProbe -Encoding UTF8
}

Describe 'Entra runtime compatibility' {
    It 'compiles the real Windows PowerShell interactive provider without the missing parent-window method' {
        $output = & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File $script:runtimeProbe -Root $script:root 2>&1
        $LASTEXITCODE | Should -Be 0 -Because ($output -join "`n")
        ($output -join "`n") | Should -Match 'Interactive client builder compiled without connecting'
    }
    It 'reproduces the bundled framework mismatch and rejects that loaded assembly before connecting' {
        $output = & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File $script:runtimeProbe -Root $script:root -PreloadIncompatible 2>&1
        $LASTEXITCODE | Should -Be 0 -Because ($output -join "`n")
        ($output -join "`n") | Should -Match 'Conflict detected before connecting'
    }
    It 'leaves ordinary SQL authentication independent of the Entra runtime' {
        Mock Initialize-SsaEntraRuntime -ModuleName SimpleSqlAssessment { throw 'Must not initialize Entra.' }
        $connection = & (Get-Module SimpleSqlAssessment) { New-SsaSqlConnection -SqlInstance 'fixture.invalid' }
        try { $connection.State.ToString() | Should -Be Closed } finally { $connection.Dispose() }
        Should -Invoke Initialize-SsaEntraRuntime -ModuleName SimpleSqlAssessment -Times 0 -Exactly
    }
    It 'reports an Entra runtime prerequisite failure without attempting a SQL connection' {
        Mock Initialize-SsaSqlLibrary -ModuleName SimpleSqlAssessment {}
        Mock Initialize-SsaEntraRuntime -ModuleName SimpleSqlAssessment { throw 'Fixture incompatible MSAL runtime.' }
        Mock New-SsaSqlConnection -ModuleName SimpleSqlAssessment { throw 'Must not connect.' }
        $checks = @(Test-SsaPrerequisite -SqlInstance 'fixture.invalid' -Authentication EntraInteractive)
        @($checks | Where-Object { $_.Check -eq 'SqlLibraries' -and -not $_.Passed })[0].Message | Should -Match 'incompatible MSAL runtime'
        Should -Invoke New-SsaSqlConnection -ModuleName SimpleSqlAssessment -Times 0 -Exactly
    }
}

Describe 'Pinned Entra runtime restoration' {
    BeforeEach {
        $script:fixtureRoot = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $script:fixtureDependencies = Join-Path $script:fixtureRoot 'src\SimpleSqlAssessment\Dependencies'
        $tools = Join-Path $script:fixtureRoot 'tools'
        $null = New-Item -ItemType Directory -Path $tools,$script:fixtureDependencies -Force
        Copy-Item -LiteralPath (Join-Path $script:root 'tools\Restore-EntraRuntime.ps1') -Destination $tools
        $script:restore = Join-Path $tools 'Restore-EntraRuntime.ps1'
        $script:payload = Join-Path $script:fixtureRoot 'fixture.dll'
        [IO.File]::WriteAllText($script:payload, 'fixture assembly contents')
        $script:fixtureArchive = Join-Path $script:fixtureRoot 'fixture.nupkg'
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [IO.Compression.ZipFile]::Open($script:fixtureArchive, [IO.Compression.ZipArchiveMode]::Create)
        try {
            $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $script:payload, 'lib/net462/fixture.dll')
        } finally { $zip.Dispose() }
        $script:packageHash = (Get-FileHash -LiteralPath $script:fixtureArchive -Algorithm SHA256).Hash
        $script:assemblyHash = (Get-FileHash -LiteralPath $script:payload -Algorithm SHA256).Hash
        Mock Invoke-RestMethod { [pscustomobject]@{resources=@([pscustomobject]@{'@type'='PackageBaseAddress/3.0.0';'@id'='https://fixture.invalid/packages/'})} }
        $archiveToCopy = $script:fixtureArchive
        Mock Invoke-WebRequest -MockWith ({ param($OutFile) Copy-Item -LiteralPath $archiveToCopy -Destination $OutFile }.GetNewClosure())
    }
    It 'restores only the verified framework asset and performs no download when already restored' {
        "@{Package='Fixture';Version='1.0';PackageSha256='$script:packageHash';ArchivePath='lib/net462/fixture.dll';AssemblyPath='net462\fixture.dll';AssemblySha256='$script:assemblyHash'}" |
            Set-Content -LiteralPath (Join-Path $script:fixtureDependencies 'entra-runtime.psd1')
        & $script:restore -NuGetSource 'https://fixture.invalid/index.json'
        $destination = Join-Path $script:fixtureDependencies 'net462\fixture.dll'
        (Get-FileHash -LiteralPath $destination -Algorithm SHA256).Hash | Should -Be $script:assemblyHash
        & $script:restore -NuGetSource 'https://fixture.invalid/index.json'
        Should -Invoke Invoke-WebRequest -Times 1 -Exactly
    }
    It 'does not install an unverified <Mismatch> or leave a staged assembly' -ForEach @(
        @{Mismatch='package'}, @{Mismatch='assembly'}
    ) {
        if ($Mismatch -eq 'package') { $script:packageHash = '0' * 64 }
        else { $script:assemblyHash = '0' * 64 }
        "@{Package='Fixture';Version='1.0';PackageSha256='$script:packageHash';ArchivePath='lib/net462/fixture.dll';AssemblyPath='net462\fixture.dll';AssemblySha256='$script:assemblyHash'}" |
            Set-Content -LiteralPath (Join-Path $script:fixtureDependencies 'entra-runtime.psd1')
        { & $script:restore -NuGetSource 'https://fixture.invalid/index.json' } | Should -Throw "*$Mismatch SHA-256*"
        Test-Path -LiteralPath (Join-Path $script:fixtureDependencies 'net462\fixture.dll') | Should -BeFalse
        @(Get-ChildItem -LiteralPath $script:fixtureDependencies -Recurse -Filter '*.tmp').Count | Should -Be 0
    }
}

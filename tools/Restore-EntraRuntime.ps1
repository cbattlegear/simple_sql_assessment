[CmdletBinding()]
param(
    [string]$NuGetSource = $(if ($env:NUGET_SOURCE) { $env:NUGET_SOURCE } else { 'https://api.nuget.org/v3/index.json' })
)
$ErrorActionPreference = 'Stop'
$directory = Join-Path (Split-Path $PSScriptRoot -Parent) 'src\SimpleSqlAssessment\Dependencies'
$runtime = Import-PowerShellDataFile (Join-Path $directory 'entra-runtime.psd1')
$destination = Join-Path $directory $runtime.AssemblyPath
if ((Test-Path -LiteralPath $destination) -and (Get-FileHash -LiteralPath $destination -Algorithm SHA256).Hash -eq $runtime.AssemblySha256) {
    return
}
if (([uri]$NuGetSource).Scheme -ne 'https') { throw 'The NuGet v3 source must use HTTPS.' }
$index = Invoke-RestMethod -Uri $NuGetSource -ErrorAction Stop
$base = @($index.resources | Where-Object { $_.'@type' -like 'PackageBaseAddress*' } | Select-Object -First 1)
if (-not $base.Count) { throw 'The NuGet v3 source has no PackageBaseAddress resource.' }
$address = [uri]$base[0].'@id'
if ($address.Scheme -ne 'https') { throw 'The NuGet package endpoint must use HTTPS.' }
$package = $runtime.Package.ToLowerInvariant()
$version = $runtime.Version
$archive = Join-Path ([IO.Path]::GetTempPath()) ('ssa-msal-' + [guid]::NewGuid().ToString('N') + '.nupkg')
$temporary = $destination + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
$zip = $null
try {
    Write-Host "Restoring $($runtime.Package) $version (.NET Framework) from $NuGetSource."
    Invoke-WebRequest -Uri ($address.AbsoluteUri.TrimEnd('/') + "/$package/$version/$package.$version.nupkg") -OutFile $archive -UseBasicParsing -ErrorAction Stop
    if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $runtime.PackageSha256) {
        throw 'The MSAL package SHA-256 does not match the pinned dependency.'
    }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead($archive)
    $entry = $zip.GetEntry($runtime.ArchivePath)
    if (-not $entry) { throw 'The pinned MSAL package is missing its .NET Framework assembly.' }
    [void][IO.Directory]::CreateDirectory((Split-Path $destination -Parent))
    [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $temporary)
    if ((Get-FileHash -LiteralPath $temporary -Algorithm SHA256).Hash -ne $runtime.AssemblySha256) {
        throw 'The MSAL assembly SHA-256 does not match the pinned dependency.'
    }
    if ([IO.File]::Exists($destination)) { [IO.File]::Replace($temporary, $destination, [NullString]::Value) }
    else { [IO.File]::Move($temporary, $destination) }
} finally {
    if ($zip) { $zip.Dispose() }
    if ([IO.File]::Exists($archive)) { [IO.File]::Delete($archive) }
    if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) }
}

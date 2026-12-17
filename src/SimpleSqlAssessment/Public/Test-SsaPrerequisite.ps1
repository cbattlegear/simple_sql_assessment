function Test-SsaPrerequisite {
    [CmdletBinding()]
    param(
        [string]$SqlInstance, [pscredential]$Credential,
        [switch]$SkipPerformance, [switch]$TrustServerCertificate,
        [ValidateSet('Auto','Windows','Sql','EntraInteractive','EntraManagedIdentity','EntraServicePrincipal','EntraDefault')]
        [string]$Authentication = 'Auto',
        [string]$UserId
    )
    $resolvedAuthentication = Resolve-SsaSqlAuthentication -Authentication $Authentication -Credential $Credential -UserId $UserId
    $checks = New-Object 'System.Collections.Generic.List[object]'
    $checks.Add([pscustomobject]@{ Check = 'WindowsX64'; Passed = ($env:OS -eq 'Windows_NT' -and [Environment]::Is64BitProcess); Message = 'Windows x64 is required.' })
    try {
        Initialize-SsaSqlLibrary
        if ($resolvedAuthentication -like 'Entra*') { Initialize-SsaEntraRuntime }
        $checks.Add([pscustomobject]@{ Check = 'SqlLibraries'; Passed = $true; Message = 'Pinned SQL connectivity and ScriptDom libraries loaded.' })
    } catch {
        $checks.Add([pscustomobject]@{ Check = 'SqlLibraries'; Passed = $false; Message = $_.Exception.Message })
        return $checks.ToArray()
    }
    if ($SqlInstance) {
        $connection = $null
        try {
            $connection = New-SsaSqlConnection -SqlInstance $SqlInstance -Database 'master' -Credential $Credential -TrustServerCertificate:$TrustServerCertificate -Authentication $Authentication -UserId $UserId
            $source = Get-SsaSource $connection
            $checks.Add([pscustomobject]@{ Check = 'Source'; Passed = $true; Message = "$($source.Instance), SQL major version $($source.VersionMajor)." })
            if (-not $SkipPerformance) {
                $databases = @(Invoke-SsaQuery $connection 'SELECT database_id AS Id,name AS Name,state_desc AS State FROM sys.databases WHERE database_id>4 AND source_database_id IS NULL;')
                $null = Get-SsaRawSample $connection ([pscustomobject]@{ Source = $source; Databases = $databases })
                $checks.Add([pscustomobject]@{ Check = 'SqlPerformanceDmvs'; Passed = $true; Message = 'SQL CPU, memory, file I/O, and volume DMVs accessible through the SQL connection.' })
            }
        } catch {
            $checks.Add([pscustomobject]@{ Check = 'SourceOrSqlDmvs'; Passed = $false; Message = $_.Exception.Message })
        } finally { if ($connection) { $connection.Dispose() } }
    }
    return $checks.ToArray()
}

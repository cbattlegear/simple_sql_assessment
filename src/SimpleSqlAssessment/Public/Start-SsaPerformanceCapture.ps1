function Start-SsaPerformanceCapture {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$CollectionPath,
        [timespan]$Duration = ([timespan]::FromDays(7)),
        [ValidateRange(1,3600)][double]$SampleIntervalSeconds = 30,
        [pscredential]$Credential, [switch]$TrustServerCertificate,
        [ValidateSet('Auto','Windows','Sql','EntraInteractive','EntraManagedIdentity','EntraServicePrincipal','EntraDefault')]
        [string]$Authentication = 'Auto',
        [string]$UserId
    )
    Invoke-SsaCapture @PSBoundParameters
}

function Resume-SsaPerformanceCapture {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$CollectionPath, [pscredential]$Credential, [switch]$TrustServerCertificate,
        [ValidateSet('Auto','Windows','Sql','EntraInteractive','EntraManagedIdentity','EntraServicePrincipal','EntraDefault')]
        [string]$Authentication = 'Auto',
        [string]$UserId
    )
    Invoke-SsaCapture @PSBoundParameters -Resume
}

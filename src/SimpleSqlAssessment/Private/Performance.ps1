function Get-SsaUtcNow { [datetime]::UtcNow }

function Get-SsaCaptureConfigurationHash {
    param([double]$RequestedSeconds, [double]$SampleIntervalSeconds, [string]$PerformanceSource = '')
    $configuration = $RequestedSeconds.ToString('R',[cultureinfo]::InvariantCulture)+'|'+$SampleIntervalSeconds.ToString('R',[cultureinfo]::InvariantCulture)
    if ($PerformanceSource) { $configuration += '|'+$PerformanceSource }
    Get-SsaHash $configuration
}

function Assert-SsaPerformanceValues {
    param($Row, [string[]]$Names)
    foreach ($name in $Names) {
        $value = Get-SsaValue $Row $name
        if ($null -eq $value -or $value -is [DBNull] -or [double]::IsNaN([double]$value) -or [double]::IsInfinity([double]$value) -or [double]$value -lt 0) {
            throw "Required SQL performance observation '$name' is missing or invalid."
        }
    }
}

function Get-SsaRawSample {
    param($Connection, $Bundle)
    $ErrorActionPreference = 'Stop'
    $source = Get-SsaSource $Connection
    if ($source.Identity -ne $Bundle.Source.Identity) { throw 'The source host/instance identity changed. Start a new collection; do not mix hosts after failover.' }
    if ($source.LogicalProcessors -ne $Bundle.Source.LogicalProcessors -or $source.VersionMajor -ne $Bundle.Source.VersionMajor -or $source.Edition -ne $Bundle.Source.Edition) { throw 'Source CPU topology, engine version, or edition changed. Create a fresh static collection.' }
    if ($source.LogicalProcessors -lt 1) { throw 'Logical processor count must be known for performance normalization.' }
    $files = @(Invoke-SsaQuery $Connection "SELECT v.database_id AS DatabaseId,d.name AS DatabaseName,v.file_id AS FileId,CONVERT(varchar(36),m.file_guid) AS FileGuid,m.type_desc AS Type,m.size/128.0 AS SizeMB,v.num_of_reads AS Reads,v.num_of_writes AS Writes,v.num_of_bytes_read AS ReadBytes,v.num_of_bytes_written AS WriteBytes,v.io_stall_read_ms AS ReadStallMs,v.io_stall_write_ms AS WriteStallMs,vs.volume_mount_point AS Volume,vs.total_bytes AS VolumeTotalBytes,vs.available_bytes AS VolumeAvailableBytes FROM sys.dm_io_virtual_file_stats(NULL,NULL) v JOIN sys.master_files m ON m.database_id=v.database_id AND m.file_id=v.file_id JOIN sys.databases d ON d.database_id=v.database_id OUTER APPLY sys.dm_os_volume_stats(v.database_id,v.file_id) vs WHERE d.source_database_id IS NULL;")
    $memory = @(Invoke-SsaQuery $Connection "SELECT cntr_value AS MemoryKB,cntr_type AS CounterType FROM sys.dm_os_performance_counters WHERE RTRIM(object_name) LIKE '%:Memory Manager' AND counter_name='Total Server Memory (KB)';")
    $resources = @(Invoke-SsaQuery $Connection 'SELECT CONVERT(varchar(33),i.sqlserver_start_time,126) AS StartTime,i.ms_ticks AS UptimeMs,i.process_kernel_time_ms AS KernelTimeMs,i.process_user_time_ms AS UserTimeMs,p.physical_memory_in_use_kb AS ProcessMemoryKB,m.total_physical_memory_kb AS HostTotalMemoryKB,m.available_physical_memory_kb AS HostAvailableMemoryKB FROM sys.dm_os_sys_info i CROSS JOIN sys.dm_os_process_memory p CROSS JOIN sys.dm_os_sys_memory m;')
    if ($memory.Count -ne 1) { throw 'SQL committed-memory counter is missing or ambiguous.' }
    Assert-SsaPerformanceValues $memory[0] @('MemoryKB','CounterType')
    if ($memory[0].CounterType -ne 65792) { throw 'SQL committed-memory counter is not a supported snapshot counter.' }
    if ($resources.Count -ne 1) { throw 'SQL CPU/process/host-memory observations are missing or ambiguous.' }
    $resource = $resources[0]
    Assert-SsaPerformanceValues $resource @('UptimeMs','KernelTimeMs','UserTimeMs','ProcessMemoryKB','HostTotalMemoryKB','HostAvailableMemoryKB')
    if (-not $resource.StartTime -or $resource.HostTotalMemoryKB -le 0 -or $resource.HostAvailableMemoryKB -gt $resource.HostTotalMemoryKB) { throw 'SQL startup time or host-memory observations are invalid.' }
    foreach ($file in $files) { Assert-SsaPerformanceValues $file @('SizeMB','Reads','Writes','ReadBytes','WriteBytes','ReadStallMs','WriteStallMs') }
    foreach ($db in $Bundle.Databases) {
        if ($db.State -eq 'ONLINE' -and -not @($files | Where-Object { $_.DatabaseId -eq $db.Id }).Count) { throw "Required file I/O observations are missing for database '$($db.Name)'." }
        if (@($files | Where-Object { $_.DatabaseId -eq $db.Id -and $_.DatabaseName -ne $db.Name }).Count) { throw 'A database was renamed. Create a fresh static collection before resuming performance analysis.' }
    }
    $knownIds = @($Bundle.Databases | ForEach-Object { $_.Id })
    if (@($files | Where-Object { $_.DatabaseId -gt 4 -and $_.DatabaseId -notin $knownIds }).Count) { throw 'Database membership changed. Create a fresh static collection before resuming performance analysis.' }
    [pscustomobject]@{
        Timestamp = (Get-SsaUtcNow).ToString('o'); SourceIdentity = $source.Identity
        SqlProcessId = $source.SqlProcessId; StartTime = $resource.StartTime
        PerformanceSource = 'SqlDmv'
        SqlCpu = [pscustomobject]@{ KernelTimeMs = $resource.KernelTimeMs; UserTimeMs = $resource.UserTimeMs; UptimeMs = $resource.UptimeMs; LogicalProcessors = $source.LogicalProcessors }
        MemoryGB = [Math]::Max($memory[0].MemoryKB,$resource.ProcessMemoryKB) / 1MB
        CommittedMemoryGB = $memory[0].MemoryKB / 1MB; ProcessMemoryGB = $resource.ProcessMemoryKB / 1MB
        HostUsedMemoryGB = ($resource.HostTotalMemoryKB-$resource.HostAvailableMemoryKB) / 1MB
        AvailableMemoryGB = $resource.HostAvailableMemoryKB / 1MB
        Volumes = @($files | Where-Object { $_.Volume -and $null -ne $_.VolumeTotalBytes -and $null -ne $_.VolumeAvailableBytes } | Group-Object Volume | ForEach-Object {
            [pscustomobject]@{ Volume = $_.Name; TotalGB = ($_.Group | Measure-Object VolumeTotalBytes -Maximum).Maximum / 1GB; FreeGB = ($_.Group | Measure-Object VolumeAvailableBytes -Minimum).Minimum / 1GB }
        })
        Files = $files
        ClientSnapshot = Get-SsaClientSnapshot $Connection $source.VersionMajor
    }
}

function ConvertTo-SsaRateSample {
    param($Previous, $Current, [double]$SampleIntervalSeconds)
    $elapsed = 0.0; $valid = $false; $reason = 'Initial baseline'
    $sqlCpu = Get-SsaValue $Current 'SqlCpu'
    $legacyWindows = Get-SsaValue $Current 'Windows'
    $cpuPercent = $null; $usedCores = $null
    if ($Previous) {
        $elapsed = ([datetime]$Current.Timestamp - [datetime]$Previous.Timestamp).TotalSeconds
        $valid = $elapsed -gt 0 -and $elapsed -le $SampleIntervalSeconds * 2.5 -and $Previous.StartTime -eq $Current.StartTime -and $Previous.SqlProcessId -eq $Current.SqlProcessId -and @($Previous.Files).Count -eq @($Current.Files).Count
        $reason = 'Counter discontinuity or observation gap'
    }
    if ($sqlCpu) {
        $oldCpu = Get-SsaValue $Previous 'SqlCpu'
        if ($valid) {
            $valid = $null -ne $oldCpu -and $sqlCpu.LogicalProcessors -gt 0 -and $sqlCpu.LogicalProcessors -eq $oldCpu.LogicalProcessors -and
                $sqlCpu.UptimeMs -gt $oldCpu.UptimeMs -and $sqlCpu.KernelTimeMs -ge $oldCpu.KernelTimeMs -and $sqlCpu.UserTimeMs -ge $oldCpu.UserTimeMs
            if ($valid) {
                $usedCores = (([double]$sqlCpu.KernelTimeMs-$oldCpu.KernelTimeMs)+([double]$sqlCpu.UserTimeMs-$oldCpu.UserTimeMs)) / ($sqlCpu.UptimeMs-$oldCpu.UptimeMs)
                $cpuPercent = 100.0*$usedCores/$sqlCpu.LogicalProcessors
            }
        }
    } else {
        # Preserve offline interpretation of already committed Windows/SQL observations.
        $cpuPercent = Get-SsaValue $legacyWindows 'CpuPercent'
        $usedCores = Get-SsaValue $legacyWindows 'UsedCores'
        if ($null -eq $cpuPercent -or $null -eq $usedCores) { $valid = $false }
    }
    $databases = New-Object 'System.Collections.Generic.List[object]'
    $fileLatency = New-Object 'System.Collections.Generic.List[object]'
    if ($valid) {
        $oldFiles = @{}
        foreach ($file in $Previous.Files) { $oldFiles["$($file.DatabaseId)|$($file.FileId)|$($file.FileGuid)"] = $file }
        $group = @{}
        foreach ($file in $Current.Files) {
            $key = "$($file.DatabaseId)|$($file.FileId)|$($file.FileGuid)"
            if (-not $oldFiles.ContainsKey($key)) { $valid = $false; break }
            $old = $oldFiles[$key]
            foreach ($metric in @('Reads','Writes','ReadBytes','WriteBytes','ReadStallMs','WriteStallMs')) {
                if ([double]$file.$metric -lt [double]$old.$metric) { $valid = $false; break }
            }
            if (-not $valid) { break }
            $readCount = $file.Reads-$old.Reads; $writeCount = $file.Writes-$old.Writes
            $fileLatency.Add([pscustomobject]@{
                DatabaseId=$file.DatabaseId; FileId=$file.FileId; Type=$file.Type; Volume=Get-SsaValue $file 'Volume'
                ReadLatencyMs=$(if ($readCount -gt 0) { ($file.ReadStallMs-$old.ReadStallMs)/[double]$readCount } else { $null })
                WriteLatencyMs=$(if ($writeCount -gt 0) { ($file.WriteStallMs-$old.WriteStallMs)/[double]$writeCount } else { $null })
            })
            if (-not $group.ContainsKey([string]$file.DatabaseId)) {
                $group[[string]$file.DatabaseId] = [ordered]@{ Database = $file.DatabaseName; DatabaseId = $file.DatabaseId; Iops = 0.0; ThroughputMBps = 0.0; LogMBps = 0.0; DataGB = 0.0; LogGB = 0.0; DataIops = 0.0; LogIops = 0.0; DataThroughputMBps = 0.0; LogThroughputMBps = 0.0 }
            }
            $db = $group[[string]$file.DatabaseId]
            $db.Iops += (($file.Reads-$old.Reads)+($file.Writes-$old.Writes)) / $elapsed
            $db.ThroughputMBps += (($file.ReadBytes-$old.ReadBytes)+($file.WriteBytes-$old.WriteBytes)) / $elapsed / 1MB
            if ($file.Type -eq 'LOG') {
                $db.LogGB += $file.SizeMB / 1024
                $db.LogMBps += ($file.WriteBytes-$old.WriteBytes) / $elapsed / 1MB
                $db.LogIops += (($file.Reads-$old.Reads)+($file.Writes-$old.Writes)) / $elapsed
                $db.LogThroughputMBps += (($file.ReadBytes-$old.ReadBytes)+($file.WriteBytes-$old.WriteBytes)) / $elapsed / 1MB
            } else {
                $db.DataGB += $file.SizeMB / 1024
                $db.DataIops += (($file.Reads-$old.Reads)+($file.Writes-$old.Writes)) / $elapsed
                $db.DataThroughputMBps += (($file.ReadBytes-$old.ReadBytes)+($file.WriteBytes-$old.WriteBytes)) / $elapsed / 1MB
            }
        }
        if ($valid) { foreach ($db in $group.Values) { $databases.Add([pscustomobject]$db) } }
    }
    [pscustomobject]@{
        Timestamp = $Current.Timestamp; UsableSeconds = $(if ($valid) { $elapsed } else { 0.0 })
        GapReason = $(if ($valid) { $null } else { $reason })
        PerformanceSource = $(if ($sqlCpu) { 'SqlDmv' } else { 'LegacyWindowsAndSql' })
        CpuPercent = $(if ($valid) { $cpuPercent } else { $null }); UsedCores = $(if ($valid) { $usedCores } else { $null })
        HostCpuPercent = Get-SsaValue $legacyWindows 'HostCpuPercent'; MemoryGB = $Current.MemoryGB
        HostUsedMemoryGB = Get-SsaValue $Current 'HostUsedMemoryGB'
        HostIops = Get-SsaValue $legacyWindows 'HostIops'; HostThroughputMBps = Get-SsaValue $legacyWindows 'HostThroughputMBps'
        FileIoLatency = @($(if ($valid) { $fileLatency.ToArray() } else { @() }))
        DiskPressure = @(Get-SsaValue $legacyWindows 'DiskPressure' @())
        Databases = $databases.ToArray()
    }
}

function Read-SsaCaptureRecords {
    param([string]$CollectionPath, $Bundle)
    $path = Join-Path $CollectionPath 'performance'
    if (-not (Test-Path -LiteralPath $path)) { return }
    $sequence = 0
    foreach ($file in @(Get-ChildItem -LiteralPath $path -Filter 'sample-*.json' | Sort-Object Name)) {
        $wrapper = Read-SsaJson $file.FullName
        $sequence++
        if ($wrapper.SchemaVersion -ne '1.0' -or $wrapper.Sequence -ne $sequence -or $wrapper.CollectionId -ne $Bundle.CollectionId -or (Get-SsaHash $wrapper.Payload) -ne $wrapper.Sha256) { throw "Corrupt, unsupported, or inconsistent committed sample: $($file.Name)" }
        $payload = $wrapper.Payload | ConvertFrom-Json -ErrorAction Stop
        if ($payload.Raw.SourceIdentity -ne $Bundle.Source.Identity) { throw "Mismatched source identity in $($file.Name)." }
        $payload
    }
}

function Invoke-SsaCapture {
    param(
        [string]$CollectionPath, [timespan]$Duration = ([timespan]::FromDays(7)), [double]$SampleIntervalSeconds = 30,
        [pscredential]$Credential, [switch]$TrustServerCertificate, [switch]$Resume,
        [ValidateSet('Auto','Windows','Sql','EntraInteractive','EntraManagedIdentity','EntraServicePrincipal','EntraDefault')]
        [string]$Authentication = 'Auto',
        [string]$UserId
    )
    $null = Resolve-SsaSqlAuthentication -Authentication $Authentication -Credential $Credential -UserId $UserId
    $root = Resolve-SsaFileSystemPath $CollectionPath
    $bundle = Read-SsaBundle $root
    if ($Duration.TotalSeconds -le 0 -or $SampleIntervalSeconds -lt 1) { throw 'Capture duration must be positive and sample interval must be at least one second.' }
    $capturePath = Join-Path $root 'capture.json'
    $lock = [IO.File]::Open((Join-Path $root 'capture.lock'), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    $connection = $null; $state = $null
    try {
        if ($Resume) {
            $state = Read-SsaJson $capturePath
            if ($state.SchemaVersion -ne '1.0' -or $state.CollectionId -ne $bundle.CollectionId) { throw 'Capture checkpoint does not match the collection/schema.' }
            if ($state.RequestedSeconds -le 0 -or $state.SampleIntervalSeconds -lt 1 -or $state.LastSequence -lt 0) { throw 'Capture checkpoint contains invalid duration, interval, or sequence values.' }
            $expectedConfig = Get-SsaCaptureConfigurationHash $state.RequestedSeconds $state.SampleIntervalSeconds (Get-SsaValue $state 'PerformanceSource' '')
            if ($expectedConfig -ne $state.ConfigurationHash) { throw 'Capture configuration was modified. Start a separate collection instead of mixing observation settings.' }
            $Duration = [timespan]::FromSeconds($state.RequestedSeconds)
            $SampleIntervalSeconds = $state.SampleIntervalSeconds
        } elseif (Test-Path -LiteralPath $capturePath) { throw 'Capture already exists. Use Resume-SsaPerformanceCapture.' }
        else {
            $state = [pscustomobject]@{ SchemaVersion = '1.0'; CollectionId = $bundle.CollectionId; PerformanceSource = 'SqlDmv'; State = 'Pending'; StartedAt = (Get-SsaUtcNow).ToString('o'); UpdatedAt = $null; RequestedSeconds = $Duration.TotalSeconds; SampleIntervalSeconds = $SampleIntervalSeconds; ConfigurationHash = Get-SsaCaptureConfigurationHash $Duration.TotalSeconds $SampleIntervalSeconds 'SqlDmv'; UsableSeconds = 0.0; LastSequence = 0; Error = $null }
        }
        $committedCount = 0; $usableSeconds = 0.0
        Read-SsaCaptureRecords $root $bundle | ForEach-Object { $committedCount++; $usableSeconds += $_.Sample.UsableSeconds }
        if ($state.LastSequence -gt $committedCount) { throw 'Checkpoint references missing committed observations.' }
        $state.LastSequence = $committedCount
        $state.UsableSeconds = $usableSeconds
        if ($state.UsableSeconds -ge $state.RequestedSeconds) { $state.State = 'Completed'; Write-SsaJson $capturePath $state; return $state }
        if ((Get-SsaValue $state 'PerformanceSource') -ne 'SqlDmv') { throw 'Legacy Windows/SQL captures remain readable offline but cannot be extended by the DMV-only collector. Create a new collection for SQL DMV capture.' }
        # Never calculate a rate across a stopped collector, regardless of elapsed time.
        $previous = $null
        $endpoint = Get-SsaValue $bundle.Source 'ConnectionEndpoint' $bundle.Source.Instance
        $connection = New-SsaSqlConnection -SqlInstance $endpoint -Database 'master' -Credential $Credential -TrustServerCertificate:$TrustServerCertificate -Authentication $Authentication -UserId $UserId
        $state.State = 'Running'; $state.Error = $null
        Write-SsaJson $capturePath $state
        while ($state.UsableSeconds -lt $state.RequestedSeconds) {
            $iterationStart = Get-SsaUtcNow
            $raw = $null
            for ($attempt = 0; $attempt -lt 3; $attempt++) {
                try { $raw = Get-SsaRawSample $connection $bundle; break }
                catch {
                    if ($attempt -eq 2) { throw }
                    Write-Warning "Performance sample failed; retry $($attempt+1) of 2. No failure interval is counted as usable."
                    Start-Sleep -Seconds ([Math]::Pow(2,$attempt))
                    $previous = $null
                }
            }
            $sample = ConvertTo-SsaRateSample $previous $raw $SampleIntervalSeconds
            $sequence = $state.LastSequence + 1
            $payload = ConvertTo-Json -InputObject ([pscustomobject]@{ Raw = $raw; Sample = $sample }) -Depth 30 -Compress
            $wrapper = [pscustomobject]@{ SchemaVersion = '1.0'; Sequence = $sequence; CollectionId = $bundle.CollectionId; Sha256 = Get-SsaHash $payload; Payload = $payload }
            $samplePath = Join-Path $root ('performance\sample-{0:D10}.json' -f $sequence)
            Write-SsaJson $samplePath $wrapper
            $state.LastSequence = $sequence
            $state.UsableSeconds += $sample.UsableSeconds
            $state.UpdatedAt = $raw.Timestamp
            Write-SsaJson $capturePath $state
            $previous = $raw
            Write-Progress -Activity 'SQL assessment performance capture' -Status ("{0:N1} of {1:N1} observation hours" -f ($state.UsableSeconds/3600),($state.RequestedSeconds/3600)) -PercentComplete ([Math]::Min(100,100*$state.UsableSeconds/$state.RequestedSeconds))
            if ($state.UsableSeconds -lt $state.RequestedSeconds) {
                $remaining = [Math]::Max(0,$SampleIntervalSeconds-((Get-SsaUtcNow)-$iterationStart).TotalSeconds)
                if ($remaining -gt 0) { Start-Sleep -Milliseconds ([int]($remaining*1000)) }
            }
        }
        $state.State = 'Completed'
        Write-SsaJson $capturePath $state
        return $state
    } catch {
        if ($state -and $state.State -eq 'Running') {
            $state.State = 'FailedResumable'; $state.Error = 'Capture failed. Verify SQL connectivity, authentication, and DMV permissions; resume with the authentication options and fresh credentials if needed.'
            $state.UpdatedAt = (Get-SsaUtcNow).ToString('o')
            Write-SsaJson $capturePath $state
        }
        throw
    } finally {
        if ($state -and $state.State -eq 'Running') {
            $state.State = 'Interrupted'; $state.UpdatedAt = (Get-SsaUtcNow).ToString('o')
            Write-SsaJson $capturePath $state
        }
        if ($connection) { $connection.Dispose() }
        $lock.Dispose()
        Write-Progress -Activity 'SQL assessment performance capture' -Completed
    }
}

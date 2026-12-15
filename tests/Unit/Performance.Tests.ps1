BeforeAll {
    $root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    Import-Module (Join-Path $root 'src\SimpleSqlAssessment\SimpleSqlAssessment.psd1') -Force
    . (Join-Path (Split-Path $PSScriptRoot -Parent) 'TestHelpers.ps1')
    $script:module = Get-Module SimpleSqlAssessment
}
Describe 'SQL DMV performance collection' {
    BeforeEach {
        $bundle = New-TestBundle
        $fixture = New-TestRawSample
        $resources = New-TestSqlResource
        $memory = [pscustomobject]@{ MemoryKB = 1048576L; CounterType = 65792 }
        Mock Get-SsaSource -ModuleName SimpleSqlAssessment { $bundle.Source }
        Mock Get-Counter -ModuleName SimpleSqlAssessment { throw 'Windows counters must never be called.' }
        Mock Get-SsaClientSnapshot -ModuleName SimpleSqlAssessment { [pscustomobject]@{Status='Collected';Rows=@()} }
        Mock Invoke-SsaQuery -ModuleName SimpleSqlAssessment {
            param($Query)
            if ($Query -like '*sys.dm_io_virtual_file_stats*') { $fixture.Files }
            elseif ($Query -like '*sys.dm_os_performance_counters*') { $memory }
            elseif ($Query -like '*sys.dm_os_sys_info*') { $resources }
            elseif ($Query -like '*FROM sys.databases*') { $bundle.Databases }
            else { throw "Unexpected query: $Query" }
        }
    }
    It 'collects CPU, memory, file I/O and deduplicated volume space only through SQL' {
        $sample = & $script:module { param($b) Get-SsaRawSample $null $b } $bundle
        $sample.PerformanceSource | Should -Be SqlDmv
        $sample.SqlCpu.KernelTimeMs | Should -Be 100000
        $sample.SqlCpu.UserTimeMs | Should -Be 200000
        $sample.SqlCpu.LogicalProcessors | Should -Be 4
        $sample.MemoryGB | Should -Be 1
        $sample.HostUsedMemoryGB | Should -Be 8
        $sample.AvailableMemoryGB | Should -Be 8
        $sample.PSObject.Properties.Name | Should -Not -Contain Windows
        $sample.Volumes.Count | Should -Be 1
        $sample.Volumes[0].TotalGB | Should -Be 100
        $sample.Volumes[0].FreeGB | Should -Be 10
        Should -Invoke Get-Counter -ModuleName SimpleSqlAssessment -Times 0 -Exactly
        Should -Invoke Invoke-SsaQuery -ModuleName SimpleSqlAssessment -Times 1 -Exactly -ParameterFilter { $Query -like '*sys.dm_os_process_memory*sys.dm_os_sys_memory*' }
        Should -Invoke Invoke-SsaQuery -ModuleName SimpleSqlAssessment -Times 1 -Exactly -ParameterFilter { $Query -like '*RTRIM(object_name)*' -and $Query -like '*Total Server Memory (KB)*' }
    }
    It 'uses the larger of SQL committed and process physical memory without double counting' {
        $resources.ProcessMemoryKB = 2097152L
        (& $script:module { param($b) Get-SsaRawSample $null $b } $bundle).MemoryGB | Should -Be 2
        $memory.MemoryKB = 4194304L
        (& $script:module { param($b) Get-SsaRawSample $null $b } $bundle).MemoryGB | Should -Be 4
    }
    It 'rejects invalid <Field> observations rather than turning them into zero' -ForEach @(
        @{Field='KernelTimeMs';Value=$null}, @{Field='UserTimeMs';Value=-1},
        @{Field='UptimeMs';Value=[double]::NaN}, @{Field='ProcessMemoryKB';Value=[double]::PositiveInfinity},
        @{Field='HostAvailableMemoryKB';Value=$null}, @{Field='HostTotalMemoryKB';Value=-1}
    ) {
        $resources.$Field = $Value
        { & $script:module { param($b) Get-SsaRawSample $null $b } $bundle } | Should -Throw "*$Field*"
    }
    It 'rejects impossible host memory and missing or wrongly typed memory counters' {
        $resources.HostAvailableMemoryKB = $resources.HostTotalMemoryKB+1
        { & $script:module { param($b) Get-SsaRawSample $null $b } $bundle } | Should -Throw '*host-memory*'
        $resources.HostAvailableMemoryKB = 8388608L
        $memory.CounterType = 272696576
        { & $script:module { param($b) Get-SsaRawSample $null $b } $bundle } | Should -Throw '*snapshot counter*'
        $memory = @()
        { & $script:module { param($b) Get-SsaRawSample $null $b } $bundle } | Should -Throw '*committed-memory counter*'
    }
    It 'fails visibly on missing file evidence, invalid file counters or denied DMV access' {
        $fixture.Files[0].Reads = $null
        { & $script:module { param($b) Get-SsaRawSample $null $b } $bundle } | Should -Throw '*Reads*'
        $fixture.Files = @()
        { & $script:module { param($b) Get-SsaRawSample $null $b } $bundle } | Should -Throw '*file I/O observations*'
        Mock Invoke-SsaQuery -ModuleName SimpleSqlAssessment { throw 'VIEW SERVER PERFORMANCE STATE denied.' }
        { & $script:module { param($b) Get-SsaRawSample $null $b } $bundle } | Should -Throw '*PERFORMANCE STATE denied*'
    }
    It 'keeps absent volume space unknown instead of reporting zero free space' {
        foreach ($file in $fixture.Files) { $file.VolumeTotalBytes = $null; $file.VolumeAvailableBytes = $null }
        $sample = & $script:module { param($b) Get-SsaRawSample $null $b } $bundle
        $sample.Volumes.Count | Should -Be 0
    }
    It 'checks SQL DMVs in prerequisites and skips them only for a static-only check' {
        Mock Initialize-SsaSqlLibrary -ModuleName SimpleSqlAssessment {}
        Mock New-SsaSqlConnection -ModuleName SimpleSqlAssessment { New-Object IO.MemoryStream }
        $checks = @(Test-SsaPrerequisite -SqlInstance fixture)
        ($checks | Where-Object Check -EQ SqlPerformanceDmvs).Passed | Should -BeTrue
        @($checks | Where-Object { -not $_.Passed }).Count | Should -Be 0
        $static = @(Test-SsaPrerequisite -SqlInstance fixture -SkipPerformance)
        @($static | Where-Object Check -EQ SqlPerformanceDmvs).Count | Should -Be 0
        Should -Invoke Get-Counter -ModuleName SimpleSqlAssessment -Times 0 -Exactly
        Mock Invoke-SsaQuery -ModuleName SimpleSqlAssessment { throw 'Required SQL DMV is inaccessible.' }
        $denied = @(Test-SsaPrerequisite -SqlInstance fixture)
        ($denied | Where-Object Check -EQ SourceOrSqlDmvs).Passed | Should -BeFalse
        ($denied | Where-Object Check -EQ SourceOrSqlDmvs).Message | Should -BeLike '*inaccessible*'
    }
    It 'uses <Authentication> for source and performance prerequisite checks' -ForEach @(
        @{Authentication='EntraInteractive'}, @{Authentication='EntraManagedIdentity'},
        @{Authentication='EntraServicePrincipal'}, @{Authentication='EntraDefault'}
    ) {
        Mock Initialize-SsaSqlLibrary -ModuleName SimpleSqlAssessment {}
        Mock New-SsaSqlConnection -ModuleName SimpleSqlAssessment { New-Object IO.MemoryStream }
        $options = @{ Authentication = $Authentication; UserId = 'fixture-identity-hint'; Credential = $null }
        if ($Authentication -eq 'EntraServicePrincipal') {
            $options.UserId = ''
            $secret = New-Object Security.SecureString; $secret.AppendChar('x')
            $options.Credential = New-Object Management.Automation.PSCredential('fixture-client-id', $secret)
        }
        $checks = @(Test-SsaPrerequisite -SqlInstance fixture @options)
        @($checks | Where-Object { -not $_.Passed }).Count | Should -Be 0
        Should -Invoke New-SsaSqlConnection -ModuleName SimpleSqlAssessment -Times 1 -Exactly -ParameterFilter {
            $Authentication -eq $options.Authentication -and $UserId -eq $options.UserId -and $Credential -eq $options.Credential
        }
    }
}
Describe 'Rate and usable-duration accounting' {
    It 'does not count a first baseline or an outage as usable time' {
        $first = New-TestRawSample 0
        $later = New-TestRawSample 300
        $baseline = & $script:module {param($x) ConvertTo-SsaRateSample $null $x 30} $first
        $gap = & $script:module {param($a,$b) ConvertTo-SsaRateSample $a $b 30} $first $later
        $baseline.UsableSeconds | Should -Be 0
        $gap.UsableSeconds | Should -Be 0
    }
    It 'calculates actual elapsed-time rates and converts bytes into MiB' {
        $a = New-TestRawSample 0; $b = New-TestRawSample 30
        $sample = & $script:module {param($a,$b) ConvertTo-SsaRateSample $a $b 30} $a $b
        $sample.UsableSeconds | Should -Be 30
        ($sample.Databases | Where-Object Database -EQ App).Iops | Should -Be 15
        ($sample.Databases | Where-Object Database -EQ App).ThroughputMBps | Should -Be (122880.0/1MB)
        $sample.CpuPercent | Should -Be 10
        $sample.UsedCores | Should -Be 0.4
        $sample.HostCpuPercent | Should -BeNullOrEmpty
        $sample.HostIops | Should -BeNullOrEmpty
        $sample.HostThroughputMBps | Should -BeNullOrEmpty
        @($sample.DiskPressure).Count | Should -Be 0
    }
    It 'normalizes SQL CPU time across processors using server monotonic elapsed time' {
        $a = New-TestRawSample 0; $b = New-TestRawSample 30
        $b.SqlCpu.KernelTimeMs = $a.SqlCpu.KernelTimeMs+15000
        $b.SqlCpu.UserTimeMs = $a.SqlCpu.UserTimeMs+45000
        $sample = & $script:module {param($a,$b) ConvertTo-SsaRateSample $a $b 30} $a $b
        $sample.UsedCores | Should -Be 2
        $sample.CpuPercent | Should -Be 50
        $b.SqlCpu.UptimeMs = $a.SqlCpu.UptimeMs+60000
        $sample = & $script:module {param($a,$b) ConvertTo-SsaRateSample $a $b 30} $a $b
        $sample.UsedCores | Should -Be 1
        $sample.CpuPercent | Should -Be 25
    }
    It 'rebaselines on CPU counter resets, non-increasing server time and CPU topology changes' {
        $a = New-TestRawSample 0
        foreach ($field in @('KernelTimeMs','UserTimeMs','UptimeMs','LogicalProcessors')) {
            $b = New-TestRawSample 30
            $b.SqlCpu.$field = $a.SqlCpu.$field-1
            $sample = & $script:module {param($a,$b) ConvertTo-SsaRateSample $a $b 30} $a $b
            $sample.UsableSeconds | Should -Be 0
            $sample.UsedCores | Should -BeNullOrEmpty
            $sample.Databases.Count | Should -Be 0
        }
        $b = New-TestRawSample 30; $b.SqlCpu.UptimeMs = $a.SqlCpu.UptimeMs
        (& $script:module {param($a,$b) ConvertTo-SsaRateSample $a $b 30} $a $b).UsableSeconds | Should -Be 0
    }
    It 'preserves saved legacy rates for offline latency derivation without mixing CPU sources' {
        $a = New-TestRawSample 0; $b = New-TestRawSample 30
        foreach ($raw in @($a,$b)) {
            $raw.PSObject.Properties.Remove('SqlCpu')
            $raw | Add-Member NoteProperty Windows ([pscustomobject]@{CpuPercent=10;UsedCores=0.4;HostCpuPercent=15;HostIops=10;HostThroughputMBps=1})
        }
        $sample = & $script:module {param($a,$b) ConvertTo-SsaRateSample $a $b 30} $a $b
        $sample.UsableSeconds | Should -Be 30
        $sample.UsedCores | Should -Be 0.4
        $sample.HostIops | Should -Be 10
        $sample.FileIoLatency.Count | Should -Be 2
        $new = New-TestRawSample 60
        (& $script:module {param($a,$b) ConvertTo-SsaRateSample $a $b 30} $b $new).UsableSeconds | Should -Be 0
    }
    It 'rebaselines after a SQL restart, PID change, or counter decrease' {
        $a = New-TestRawSample 30
        foreach ($b in @((New-TestRawSample 60 101),(New-TestRawSample 60 100 'restarted'),(New-TestRawSample 0))) {
            $sample = & $script:module {param($a,$b) ConvertTo-SsaRateSample $a $b 30} $a $b
            $sample.UsableSeconds | Should -Be 0
        }
    }
    It 'uses nearest-rank percentiles and rejects invalid resource values' {
        (& $script:module { Get-SsaPercentile -Values (1..100) -Percentile 95 }) | Should -Be 95
        { & $script:module { Get-SsaPercentile -Values @(1,-1) } } | Should -Throw
    }
    It 'aggregates simultaneous database samples before taking the percentile' {
        $samples = @(
            [pscustomobject]@{Timestamp='2026-01-01T00:00:00Z';UsableSeconds=30;Databases=@([pscustomobject]@{Iops=100},[pscustomobject]@{Iops=0})},
            [pscustomobject]@{Timestamp='2026-01-01T00:11:00Z';UsableSeconds=30;Databases=@([pscustomobject]@{Iops=0},[pscustomobject]@{Iops=100})}
        )
        (& $script:module {param($s) Get-SsaDemand $s 'Iops' '' 95} $samples) | Should -Be 100
    }
}
Describe 'Durable capture' {
    BeforeEach {
        $script:collection = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = Save-TestBundle $script:collection
        $rawSamples = @(0..20 | ForEach-Object { New-TestRawSample $_ })
        & $script:module { param($samples) $script:FixtureSecond = 0; $script:FixtureRawSamples=$samples; $script:FixtureFailure=$false } $rawSamples
        Mock New-SsaSqlConnection -ModuleName SimpleSqlAssessment { New-Object IO.MemoryStream }
        Mock Start-Sleep -ModuleName SimpleSqlAssessment {}
        Mock Get-SsaRawSample -ModuleName SimpleSqlAssessment {
            & (Get-Module SimpleSqlAssessment) {
                if ($script:FixtureFailure -and $script:FixtureSecond -ge 1) { throw 'Injected connection failure.' }
                $script:FixtureRawSamples[$script:FixtureSecond++]
            }
        }
    }
    It 'persists and resumes completed captures without duplicating samples' {
        $state = Start-SsaPerformanceCapture -CollectionPath $script:collection -Duration ([timespan]::FromSeconds(1)) -SampleIntervalSeconds 1
        $state.State | Should -Be 'Completed'
        $state.PerformanceSource | Should -Be SqlDmv
        $state.UsableSeconds | Should -Be 1
        $state.LastSequence | Should -Be 2
        $resumed = Resume-SsaPerformanceCapture -CollectionPath $script:collection
        $resumed.LastSequence | Should -Be 2
        @(Get-ChildItem (Join-Path $script:collection 'performance') -Filter 'sample-*.json').Count | Should -Be 2
    }
    It 'starts and resumes relative collection paths in the PowerShell working directory' {
        Push-Location -LiteralPath (Split-Path $script:collection -Parent)
        try {
            $relative = '.\' + (Split-Path $script:collection -Leaf)
            $state = Start-SsaPerformanceCapture -CollectionPath $relative -Duration ([timespan]::FromSeconds(1)) -SampleIntervalSeconds 1
            $state.State | Should -Be Completed
            $resumed = Resume-SsaPerformanceCapture -CollectionPath $relative
            $resumed.LastSequence | Should -Be 2
            Test-Path -LiteralPath (Join-Path $script:collection 'capture.json') | Should -BeTrue
        } finally { Pop-Location }
    }
    It 'detects a corrupted committed segment rather than discarding it' {
        $null = Start-SsaPerformanceCapture -CollectionPath $script:collection -Duration ([timespan]::FromSeconds(1)) -SampleIntervalSeconds 1
        $file = Join-Path $script:collection 'performance\sample-0000000001.json'
        $record = Get-Content -Raw $file | ConvertFrom-Json
        $record.Sha256 = 'tampered'
        [IO.File]::WriteAllText($file,($record | ConvertTo-Json -Depth 20))
        { Resume-SsaPerformanceCapture -CollectionPath $script:collection } | Should -Throw '*Corrupt*'
    }
    It 'extends observation collection after failure without counting outage time' {
        & $script:module { $script:FixtureFailure = $true }
        { Start-SsaPerformanceCapture -CollectionPath $script:collection -Duration ([timespan]::FromSeconds(1)) -SampleIntervalSeconds 1 } | Should -Throw '*Injected*'
        $checkpoint = Get-Content -Raw (Join-Path $script:collection 'capture.json') | ConvertFrom-Json
        $checkpoint.State | Should -Be 'FailedResumable'
        $checkpoint.UsableSeconds | Should -Be 0
        & $script:module { $script:FixtureFailure = $false; $script:FixtureSecond = 10 }
        $state = Resume-SsaPerformanceCapture -CollectionPath $script:collection
        $state.State | Should -Be 'Completed'
        $state.UsableSeconds | Should -Be 1
        $state.LastSequence | Should -Be 3
        $analysis = & $script:module {param($p) $b=Read-SsaBundle $p; Get-SsaPerformanceAnalysis $p $b} $script:collection
        $analysis.WallSeconds | Should -Be 11
        $analysis.Gaps.Count | Should -Be 1
    }
    It 'starts and resumes <Authentication> captures without persisting identity inputs' -ForEach @(
        @{Authentication='EntraInteractive'}, @{Authentication='EntraManagedIdentity'},
        @{Authentication='EntraServicePrincipal'}, @{Authentication='EntraDefault'}
    ) {
        $options = @{ Authentication = $Authentication; UserId = 'fixture-identity-hint'; Credential = $null }
        if ($Authentication -eq 'EntraServicePrincipal') {
            $options.UserId = ''
            $secret = New-Object Security.SecureString; $secret.AppendChar('x')
            $options.Credential = New-Object Management.Automation.PSCredential('fixture-client-id', $secret)
        }
        & $script:module { $script:FixtureFailure = $true }
        { Start-SsaPerformanceCapture -CollectionPath $script:collection -Duration ([timespan]::FromSeconds(1)) -SampleIntervalSeconds 1 @options } | Should -Throw '*Injected*'
        $checkpoint = Get-Content -LiteralPath (Join-Path $script:collection 'capture.json') -Raw
        $checkpoint | Should -Not -Match 'fixture-identity-hint|fixture-client-id|"(UserId|Credential|Password|AccessToken)"\s*:'
        & $script:module { $script:FixtureFailure = $false; $script:FixtureSecond = 10 }
        $state = Resume-SsaPerformanceCapture -CollectionPath $script:collection @options
        $state.State | Should -Be Completed
        $state.UsableSeconds | Should -Be 1
        Should -Invoke New-SsaSqlConnection -ModuleName SimpleSqlAssessment -Times 2 -Exactly -ParameterFilter {
            $Authentication -eq $options.Authentication -and $UserId -eq $options.UserId -and $Credential -eq $options.Credential
        }
        foreach ($file in @(Get-ChildItem -LiteralPath $script:collection -Filter '*.json' -Recurse)) {
            (Get-Content -LiteralPath $file.FullName -Raw) | Should -Not -Match 'fixture-identity-hint|fixture-client-id|"(UserId|Credential|Password|AccessToken)"\s*:'
        }
    }
    It 'rejects changed checkpoint configuration instead of mixing settings' {
        $null = Start-SsaPerformanceCapture -CollectionPath $script:collection -Duration ([timespan]::FromSeconds(1)) -SampleIntervalSeconds 1
        $path = Join-Path $script:collection 'capture.json'
        $checkpoint = Get-Content -Raw $path | ConvertFrom-Json
        $checkpoint.SampleIntervalSeconds = 60
        [IO.File]::WriteAllText($path,($checkpoint | ConvertTo-Json))
        { Resume-SsaPerformanceCapture -CollectionPath $script:collection } | Should -Throw '*configuration was modified*'
    }
    It 'includes the DMV source in checkpoint integrity validation' {
        $null = Start-SsaPerformanceCapture -CollectionPath $script:collection -Duration ([timespan]::FromSeconds(1)) -SampleIntervalSeconds 1
        $path = Join-Path $script:collection 'capture.json'
        $checkpoint = Get-Content -Raw $path | ConvertFrom-Json
        $checkpoint.PerformanceSource = 'Windows'
        [IO.File]::WriteAllText($path,($checkpoint | ConvertTo-Json))
        { Resume-SsaPerformanceCapture -CollectionPath $script:collection } | Should -Throw '*configuration was modified*'
    }
    It 'keeps completed legacy captures readable but refuses to append a different performance source' {
        $null = Start-SsaPerformanceCapture -CollectionPath $script:collection -Duration ([timespan]::FromSeconds(1)) -SampleIntervalSeconds 1
        $path = Join-Path $script:collection 'capture.json'
        $checkpoint = Get-Content -Raw $path | ConvertFrom-Json
        $checkpoint.PSObject.Properties.Remove('PerformanceSource')
        $checkpoint.ConfigurationHash = & $script:module { Get-SsaCaptureConfigurationHash 1 1 }
        [IO.File]::WriteAllText($path,($checkpoint | ConvertTo-Json))
        (Resume-SsaPerformanceCapture -CollectionPath $script:collection).State | Should -Be Completed
        $checkpoint.RequestedSeconds = 10
        $checkpoint.ConfigurationHash = & $script:module { Get-SsaCaptureConfigurationHash 10 1 }
        [IO.File]::WriteAllText($path,($checkpoint | ConvertTo-Json))
        { Resume-SsaPerformanceCapture -CollectionPath $script:collection } | Should -Throw '*Create a new collection*'
        @(Get-ChildItem (Join-Path $script:collection 'performance') -Filter 'sample-*.json').Count | Should -Be 2
    }
    It 'rejects a second writer without changing the first writer checkpoint' {
        $lock = [IO.File]::Open((Join-Path $script:collection 'capture.lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
        try {
            { Start-SsaPerformanceCapture -CollectionPath $script:collection -Duration ([timespan]::FromSeconds(1)) } | Should -Throw
            Test-Path (Join-Path $script:collection 'capture.json') | Should -BeFalse
        } finally { $lock.Dispose() }
    }
    It 'resumes fractional settings across collector locale changes' {
        $original = [Threading.Thread]::CurrentThread.CurrentCulture
        try {
            [Threading.Thread]::CurrentThread.CurrentCulture = [cultureinfo]'fr-FR'
            $null = Start-SsaPerformanceCapture -CollectionPath $script:collection -Duration ([timespan]::FromSeconds(1.5)) -SampleIntervalSeconds 1.25
            [Threading.Thread]::CurrentThread.CurrentCulture = [cultureinfo]'en-US'
            $state = Resume-SsaPerformanceCapture -CollectionPath $script:collection
            $state.State | Should -Be Completed
            $state.RequestedSeconds | Should -Be 1.5
        } finally { [Threading.Thread]::CurrentThread.CurrentCulture = $original }
    }
}

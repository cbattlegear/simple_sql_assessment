BeforeAll {
    $root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    Import-Module (Join-Path $root 'src\SimpleSqlAssessment\SimpleSqlAssessment.psd1') -Force
    $script:module = Get-Module SimpleSqlAssessment
}
Describe 'Module and persistence contracts' {
    It 'exports only its nine approved commands' {
        @(Get-Command -Module SimpleSqlAssessment).Count | Should -Be 9
    }
    It 'atomically replaces UTF-8 JSON without leaving temporary files' {
        $path = Join-Path $TestDrive 'state.json'
        & $script:module {param($p) Write-SsaJson $p @{State='first'}; Write-SsaJson $p @{State='second'}} $path
        (Get-Content -Raw $path | ConvertFrom-Json).State | Should -Be 'second'
        @(Get-ChildItem $TestDrive -Filter '*.tmp').Count | Should -Be 0
    }
    It 'creates an encrypted SQL connection without connecting or storing a password in its string' {
        $connection = & $script:module { New-SsaSqlConnection -SqlInstance 'fixture.invalid' }
        try {
            $connection.State.ToString() | Should -Be 'Closed'
            $connection.ConnectionString | Should -Match 'Encrypt=True|Encrypt=Mandatory'
            $connection.ConnectionString | Should -Match 'Integrated Security=True'
            $connection.ConnectionString | Should -Not -Match 'Password='
        } finally { $connection.Dispose() }
    }
    It 'keeps encryption enabled when certificate trust is explicitly requested' {
        $connection = & $script:module { New-SsaSqlConnection -SqlInstance 'fixture.invalid' -TrustServerCertificate }
        try {
            $connection.ConnectionString | Should -Match 'Encrypt=True|Encrypt=Mandatory'
            $connection.ConnectionString | Should -Match 'Trust Server Certificate=True|TrustServerCertificate=True'
        } finally { $connection.Dispose() }
    }
    It 'creates a closed <Authentication> connection with the matching built-in Entra provider' -ForEach @(
        @{Authentication='EntraInteractive';Expected='ActiveDirectoryInteractive'},
        @{Authentication='EntraManagedIdentity';Expected='ActiveDirectoryManagedIdentity'},
        @{Authentication='EntraServicePrincipal';Expected='ActiveDirectoryServicePrincipal'},
        @{Authentication='EntraDefault';Expected='ActiveDirectoryDefault'}
    ) {
        $options = @{ Authentication = $Authentication; SqlInstance = 'fixture.invalid'; Database = 'App' }
        $secret = New-Object Security.SecureString
        $secret.AppendChar('x')
        if ($Authentication -eq 'EntraServicePrincipal') {
            $options.Credential = New-Object Management.Automation.PSCredential('11111111-1111-1111-1111-111111111111', $secret)
        }
        $connection = & $script:module { param($options) New-SsaSqlConnection @options } $options
        try {
            $builder = New-Object Microsoft.Data.SqlClient.SqlConnectionStringBuilder($connection.ConnectionString)
            $builder.Authentication.ToString() | Should -Be $Expected
            [Microsoft.Data.SqlClient.SqlAuthenticationProvider]::GetProvider($builder.Authentication) | Should -Not -BeNullOrEmpty
            $builder.InitialCatalog | Should -Be App
            $builder.IntegratedSecurity | Should -BeFalse
            $builder.ConnectTimeout | Should -Be 120
            $builder.TrustServerCertificate | Should -BeFalse
            $connection.ConnectionString | Should -Match 'Encrypt=True|Encrypt=Mandatory'
            $connection.ConnectionString | Should -Not -Match 'Password=|User ID='
            $connection.State.ToString() | Should -Be Closed
            if ($Authentication -eq 'EntraServicePrincipal') {
                $connection.Credential.UserId | Should -Be $options.Credential.UserName
                $connection.Credential.Password.IsReadOnly() | Should -BeTrue
                $secret.IsReadOnly() | Should -BeFalse
            } else { $connection.Credential | Should -BeNullOrEmpty }
        } finally { $connection.Dispose(); $secret.Dispose() }
    }
    It 'keeps legacy SQL credentials secure with <Authentication> authentication' -ForEach @(
        @{Authentication='Auto'}, @{Authentication='Sql'}
    ) {
        $secret = New-Object Security.SecureString
        $secret.AppendChar('x')
        $credential = New-Object Management.Automation.PSCredential('fixture-sql-login', $secret)
        $connection = & $script:module {
            param($mode, $credential)
            New-SsaSqlConnection -SqlInstance 'fixture.invalid' -Authentication $mode -Credential $credential
        } $Authentication $credential
        try {
            $connection.Credential.UserId | Should -Be fixture-sql-login
            $connection.Credential.Password.IsReadOnly() | Should -BeTrue
            $secret.IsReadOnly() | Should -BeFalse
            $connection.ConnectionString | Should -Match 'Integrated Security=False'
            $connection.ConnectionString | Should -Not -Match 'Password=|User ID='
            $connection.ConnectionTimeout | Should -Be 15
            $connection.State.ToString() | Should -Be Closed
        } finally { $connection.Dispose(); $secret.Dispose() }
    }
    It 'passes an optional identity hint safely for <Authentication>' -ForEach @(
        @{Authentication='EntraInteractive'}, @{Authentication='EntraManagedIdentity'}, @{Authentication='EntraDefault'}
    ) {
        $hint = 'fixture-user;Encrypt=False'
        $connection = & $script:module {
            param($mode, $hint)
            New-SsaSqlConnection -SqlInstance 'fixture.invalid' -Authentication $mode -UserId $hint -TrustServerCertificate
        } $Authentication $hint
        try {
            $builder = New-Object Microsoft.Data.SqlClient.SqlConnectionStringBuilder($connection.ConnectionString)
            $builder.UserID | Should -Be $hint
            $builder.Encrypt.ToString() | Should -Match 'True|Mandatory'
            $builder.TrustServerCertificate | Should -BeTrue
            $connection.Credential | Should -BeNullOrEmpty
        } finally { $connection.Dispose() }
    }
    It 'rejects invalid authentication combinations before loading SQL libraries' -ForEach @(
        @{Mode='Windows';WithCredential=$true;Hint='';Expected='*Credential cannot*'},
        @{Mode='EntraInteractive';WithCredential=$true;Hint='';Expected='*Credential cannot*'},
        @{Mode='EntraManagedIdentity';WithCredential=$true;Hint='';Expected='*Credential cannot*'},
        @{Mode='EntraDefault';WithCredential=$true;Hint='';Expected='*Credential cannot*'},
        @{Mode='Sql';WithCredential=$false;Hint='';Expected='*requires -Credential*'},
        @{Mode='EntraServicePrincipal';WithCredential=$false;Hint='';Expected='*requires -Credential*'},
        @{Mode='Auto';WithCredential=$false;Hint='fixture';Expected='*UserId is only supported*'},
        @{Mode='EntraServicePrincipal';WithCredential=$true;Hint='fixture';Expected='*UserId is only supported*'},
        @{Mode='EntraInteractive';WithCredential=$false;Hint=' ';Expected='*must not be whitespace*'},
        @{Mode='EntraPassword';WithCredential=$false;Hint='';Expected='*ValidateSet*'}
    ) {
        Mock Initialize-SsaSqlLibrary -ModuleName SimpleSqlAssessment { throw 'Must not load SQL libraries.' }
        $secret = New-Object Security.SecureString
        $secret.AppendChar('x')
        $credential = $null
        if ($WithCredential) { $credential = New-Object Management.Automation.PSCredential('fixture', $secret) }
        try {
            { & $script:module {
                param($mode, $credential, $hint)
                New-SsaSqlConnection -SqlInstance fixture -Authentication $mode -Credential $credential -UserId $hint
            } $Mode $credential $Hint } | Should -Throw $Expected
            Should -Invoke Initialize-SsaSqlLibrary -ModuleName SimpleSqlAssessment -Times 0 -Exactly
        } finally { $secret.Dispose() }
    }
    It 'closes a broken SQL session before reopening it through the configured authentication provider' {
        $table = New-Object Data.DataTable
        [void]$table.Columns.Add('Name',[string]); [void]$table.Rows.Add('reconnected')
        $command = [pscustomobject]@{CommandText='';CommandTimeout=0;Table=$table}
        $command | Add-Member ScriptMethod ExecuteReader { ,$this.Table.CreateDataReader() }
        $command | Add-Member ScriptMethod Dispose {}
        $connection = [pscustomobject]@{State='Broken';Command=$command;Closed=0;Opened=0}
        $connection | Add-Member ScriptMethod CreateCommand { $this.Command }
        $connection | Add-Member ScriptMethod Close { $this.Closed++; $this.State='Closed' }
        $connection | Add-Member ScriptMethod Open {
            if ($this.State -ne 'Closed') { throw 'Must close the broken connection before authenticating again.' }
            $this.Opened++; $this.State='Open'
        }
        $rows = @(& $script:module { param($c) Invoke-SsaQuery $c 'SELECT Name;' } $connection)
        $rows[0].Name | Should -Be reconnected
        $connection.Closed | Should -Be 1
        $connection.Opened | Should -Be 1
        $null = & $script:module { param($c) Invoke-SsaQuery $c 'SELECT Name;' } $connection
        $connection.Opened | Should -Be 1
    }
    It 'preserves a connection failure without executing a reader under Continue preference' {
        $command = [pscustomobject]@{ CommandText=''; CommandTimeout=0; Executed=$false; Disposed=$false }
        $command | Add-Member ScriptMethod ExecuteReader { $this.Executed = $true; throw 'Reader must not run.' }
        $command | Add-Member ScriptMethod Dispose { $this.Disposed = $true }
        $connection = [pscustomobject]@{ State='Closed'; Command=$command }
        $connection | Add-Member ScriptMethod CreateCommand { $this.Command }
        $connection | Add-Member ScriptMethod Open { throw 'Fixture certificate-chain failure.' }
        $failure = $null
        try { & $script:module { param($c) $ErrorActionPreference='Continue'; Invoke-SsaQuery $c 'SELECT 1;' } $connection }
        catch { $failure = $_ }
        $failure | Should -Not -BeNullOrEmpty
        $failure.ToString() | Should -Match 'certificate-chain failure'
        $command.Executed | Should -BeFalse
        $command.Disposed | Should -BeTrue
    }
    It 'resolves filesystem PSDrives and literal wildcard characters without changing process location' {
        $parent = Join-Path $TestDrive 'literal [name] (1)'
        $null = [IO.Directory]::CreateDirectory($parent)
        $processDirectory = [Environment]::CurrentDirectory
        $drive = 'SsaTest' + [guid]::NewGuid().ToString('N')
        $null = New-PSDrive -Name $drive -PSProvider FileSystem -Root $parent -Scope Global
        try {
            $resolved = & $script:module { param($path) Resolve-SsaFileSystemPath $path } ($drive + ':\new-folder')
            $resolved | Should -Be (Join-Path $parent 'new-folder')
            [Environment]::CurrentDirectory | Should -Be $processDirectory
        } finally { Remove-PSDrive -Name $drive -Scope Global }
    }
    It 'rejects non-filesystem output paths' {
        { & $script:module { Resolve-SsaFileSystemPath 'Registry::HKEY_CURRENT_USER\Software' } } | Should -Throw '*FileSystem provider*'
    }
    It 'returns SQL reader rows without nesting an extra array' {
        $table = New-Object Data.DataTable
        [void]$table.Columns.Add('Name',[string])
        [void]$table.Rows.Add('A'); [void]$table.Rows.Add('B')
        $command = [pscustomobject]@{CommandText='';CommandTimeout=0;Table=$table}
        $command | Add-Member ScriptMethod ExecuteReader { ,$this.Table.CreateDataReader() }
        $command | Add-Member ScriptMethod Dispose {}
        $connection = [pscustomobject]@{State='Open';Command=$command}
        $connection | Add-Member ScriptMethod CreateCommand { $this.Command }
        $rows = @(& $script:module {param($c) Invoke-SsaQuery $c 'SELECT Name FROM fixture;'} $connection)
        $rows.Count | Should -Be 2
        $rows[0].Name | Should -Be 'A'
        $rows[1].Name | Should -Be 'B'
    }
}

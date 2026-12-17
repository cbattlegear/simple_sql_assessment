# Permissions, capture, and recovery

## Source access

The collector uses read-only catalog/DMV queries and `DBCC TRACESTATUS`.
It does not enable trace flags, change server options, install services, create
monitoring objects, collect application query traffic, or execute stored source
definitions. It reads T-SQL Agent step text but does not execute job steps.

Have your DBA grant an appropriate read-only assessment identity. Exact
permissions vary by SQL version and enabled features; absence of visible rows
does not establish absence of a feature.

| Surface | Access/visibility needed |
| --- | --- |
| Database inventory | `VIEW ANY DATABASE`; connection access to each assessed user database |
| Definitions and dependency catalogs | `VIEW DEFINITION` on each database; server definition visibility for server objects |
| Server principal inventory | Visibility of all Windows logins/groups; the collector conservatively recognizes `ALTER ANY LOGIN` or sysadmin visibility |
| Database principals | Complete database metadata visibility |
| SQL performance observations | Generally `VIEW SERVER STATE` through SQL 2019; SQL 2022+ uses `VIEW SERVER PERFORMANCE STATE` for relevant DMVs |
| Inbound client inventory | `VIEW SERVER STATE` through SQL 2019; `VIEW SERVER PERFORMANCE STATE` on SQL 2022+, checked explicitly before collecting all user sessions |
| SQL Agent jobs | Read access to required msdb tables and complete job visibility; recognized roles include `SQLAgentReaderRole`, `SQLAgentOperatorRole`, or msdb `db_owner` |
| Mail/audits/providers/credentials/triggers | Read access and complete metadata visibility for the relevant feature |

This is not a request to grant `sysadmin`, `db_owner`, or `ALTER ANY LOGIN`
automatically. Those are broad privileges. If your security policy disallows a
particular visibility grant, retain the partial assessment and review its gaps.
The module never grants permissions.

Server permission checks use the documented
[`HAS_PERMS_BY_NAME(NULL, NULL, permission)`](https://learn.microsoft.com/en-us/sql/t-sql/functions/has-perms-by-name-transact-sql#examples)
form for the current server. Invalid or unavailable permission results are not
treated as proof of complete visibility.

Some evidence queries can succeed while hiding rows. The collection records
`Collected`, `Unavailable`, or `Error`; known positive evidence is retained even
when visibility is incomplete. Offline/inaccessible databases remain unassessed.
System databases and database snapshots are not collected as migration-unit
databases; instance job/trigger metadata and system-file performance remain relevant.

## Inbound client observations

Static collection saves a `ClientSnapshot` in `inventory.json`. Each successful
performance observation saves another in the checksummed segment's `Raw` model.
Snapshots query `sys.dm_exec_sessions` and `sys.dm_exec_connections` with a
five-second command timeout for each query, including the permission check.
The query excludes internal sessions and its own session, retains sleeping and
pooled user sessions, and joins only primary physical connections to avoid MARS
duplication. It does not read SQL text, install an event session, query client
machines, or change SQL configuration.

Client inventory is optional evidence: denied visibility and failed queries
produce a warning and an explicit snapshot status, not a failed performance
interval. Offline analysis aggregates saved snapshots without reconnecting.
Restart/baseline snapshots remain valid point observations even when no
performance rate can be calculated. Resume reads committed snapshots once and
does not persist a separate, double-counted summary.

`ClientDependencies.Status` is `Collected` when all included snapshots succeeded,
`Partial` when some evidence is missing, `Unavailable` when only failed/denied
snapshots exist, or `NotCollected` for older bundles with no client evidence.
None of these states asserts complete application discovery. Counts of
successful, unavailable, and legacy snapshots and grouped query diagnostics
appear in HTML/JSON; the CSV contains client rows and is header-only when none
are available. Consult coverage before interpreting an empty CSV.
`-SkipPerformance` reports the static snapshot only.

First/last sightings are collector UTC observation times, not login/logout
times. No duration or traffic is attributed between observations. IP-based
local/remote classification is best effort (shared memory, loopback and an exact
server-address match are local); other unidentifiable connections remain
`Unknown`. Alternate local interfaces and network intermediaries can obscure
the actual machine. Host/application names and original login names are
sensitive; these reports must not be added to the public repository.

## SQL-only performance collection

All performance observations use SQL DMVs through the existing SQL connection.
SQL authentication and integrated SQL authentication use the same collection
path. There is no Windows-counter collection, remote registry lookup, WMI call,
RPC requirement, or Windows-counter opt-in mode.

The collector reads CPU process times and uptime from `sys.dm_os_sys_info`,
committed memory from `sys.dm_os_performance_counters`, process physical memory
from `sys.dm_os_process_memory`, host memory from `sys.dm_os_sys_memory`, and
per-file I/O and volume capacity from `sys.dm_io_virtual_file_stats` and
`sys.dm_os_volume_stats`. Missing required CPU/memory/file measurements or
denied DMV access fail visibly; they never become zero demand.

Host-wide CPU, non-SQL disk traffic, and disk queues are not measured. Reports
identify these missing metrics explicitly; SQL file latency remains available.
This sizes the SQL workload, not every co-located service on the source host.
Existing saved host observations remain usable for offline legacy analysis.

`Test-SsaPrerequisite -SqlInstance ... -Credential $credential` checks SQL and
the actual performance DMV queries. Use `-SkipPerformance` for a static-only
check or assessment. No OS-level access to the source host is required.

## Durable capture

Capture runs in the PowerShell process; it does not create a scheduled task or
background service. Keep that process running for collection. Default sampling
is every 30 seconds for seven days of **usable paired SQL DMV observations**.
Collection work is deducted from the requested sampling cadence.
`-Duration '00:15:00'` requests 15 usable minutes; `'1.02:30:00'` requests one
day, two hours, and 30 minutes. Use `[days.]hours:minutes:seconds`, not
`days:hours:minutes`. Capture observes workload and does not generate load.

Each committed observation is an atomically published, sequential JSON segment
with a SHA-256 checksum. The checkpoint is also atomic; a single-writer file
lock prevents concurrent collectors for one bundle. Checksums detect accidental
corruption; they are not a signature or protection against a malicious editor.

First baselines, long gaps, SQL restarts, PID changes, changed files, and
decreasing cumulative counters do not count as usable rate intervals.
Transient failures retry twice after the initial attempt. A continuing failure
is visible and leaves a resumable checkpoint.

```powershell
Resume-SsaPerformanceCapture `
    -CollectionPath 'C:\Assessments\Server01\collection'

# Then update the report from committed evidence and the existing cache.
Invoke-SsaAssessment `
    -CollectionPath 'C:\Assessments\Server01\collection' `
    -OutputPath 'C:\Assessments\Server01' -Region eastus -Offline
```

Resume validates committed sequence/checksums, collection identity, and original
configuration, then starts a new baseline. It extends wall-clock collection
until the requested usable duration is reached. Never edit `capture.json` to
shorten or restart a run. Changed hosts/failover identity, database membership,
or database names require a fresh static collection. Corrupted or missing
committed observations are errors, not silently discarded data.
New checkpoints include `PerformanceSource=SqlDmv` in their configuration hash.
Legacy Windows/SQL captures remain readable offline and completed captures can
be reopened, but incomplete legacy captures cannot be extended by this
DMV-only collector. Create a fresh collection instead of mixing measurement
sources in one capture.

## Authentication and long captures

All SQL-connected commands accept `-Authentication Auto|Windows|Sql|EntraInteractive|
EntraManagedIdentity|EntraServicePrincipal|EntraDefault`, plus optional `-UserId`
where supported. `Auto` preserves existing behavior: Windows integrated authentication
without `-Credential`, SQL authentication with it. It never silently selects Entra.
`EntraInteractive` supports MFA and an optional account hint in `-UserId`.
`EntraManagedIdentity` uses the collector host's identity, not the SQL server's:
omit `-UserId` for system-assigned, or supply a user-assigned identity's client ID.
`EntraDefault` discovers an existing identity using the pinned driver's Azure Identity
chain; it does not initiate browser sign-in. Its optional `-UserId` selects a
user-assigned managed identity client ID, not an interactive user account.
The selected default identity can change when host configuration changes, so use
a specific mode for production automation.

`EntraServicePrincipal` requires `-Credential`: username is the application client
ID and password is its client secret. Retrieve it from a protected secret source
or `Get-Credential`; never put the secret in a script, CLI argument, or log.
SQL passwords and service principal secrets use `SqlCredential` with a read-only
`SecureString` copy, not a plaintext connection-string password.
Other Entra modes reject `-Credential`. `-UserId` is not accepted with Windows,
SQL, or service principal authentication. Deprecated Entra password authentication
and caller-supplied access tokens are not exposed.

The pinned SqlClient supplies these four Entra authentication providers on both
supported PowerShell editions. However, the Windows PowerShell assets in
`SqlServer` 22.4.5.1 bundle a .NET Standard MSAL assembly that lacks the
`WithParentActivityOrWindow(Func<IWin32Window>)` overload used by the framework
SqlClient interactive provider. This can fail **before any sign-in prompt**,
even in a clean process. The module uses the same MSAL version (4.65.0), but
preloads its official **net462** asset for Windows PowerShell Entra connections.
The installed `SqlServer` module is left unchanged. PowerShell 7.4+ continues
using the bundled Core runtime.

Source checkouts must run `build.ps1 -RestoreDependencies` or
`.\tools\Restore-EntraRuntime.ps1`; packaged ZIPs include the verified asset.
The restore accepts `-NuGetSource <HTTPS-v3-index>` or the `NUGET_SOURCE`
environment variable for a package proxy. Package and assembly SHA-256 hashes
are pinned in `Dependencies\entra-runtime.psd1`. Dependencies are never
downloaded during module import or assessment.

If an incompatible MSAL assembly was already loaded, the module fails with a
specific prerequisite error rather than attempting sign-in. `Remove-Module`
and `Import-Module -Force` cannot unload .NET Framework assemblies. After
restoring dependencies, close the old shell and launch `powershell.exe -NoProfile`;
import SimpleSqlAssessment and run it before other Azure/SQL modules.
`Test-SsaPrerequisite -Authentication EntraInteractive` checks runtime
compatibility locally without connecting or displaying a sign-in prompt when
`-SqlInstance` is omitted.

Entra connections keep encryption and
certificate validation enabled and use a 120-second connection/authentication
timeout. Certificate trust remains a separate explicit opt-out. Driver token
acquisition/caching is used for each connection; the module never stores a
fixed access token. An open authenticated SQL session is not deliberately
reopened when a token ages. A broken connection is closed before retrying,
so SqlClient can authenticate a new session. Failed samples rebaseline and
use the existing bounded retries; continuing errors leave a resumable checkpoint.

For multi-day unattended captures prefer managed identity, service principal, or
a suitably configured default chain. Interactive sign-in can require user
interaction again after policy changes or reconnects; it cannot guarantee an
unattended multi-day capture. Authentication failure never falls back to Windows
or SQL authentication.

Authentication mode, user hints, credentials, and tokens are not saved to bundles,
checkpoints, or reports. Repeat the options when starting a separate capture or
resuming after interruption, even if the original static collection used Entra:

```powershell
Resume-SsaPerformanceCapture -CollectionPath 'C:\Assessments\Server01\collection' `
    -Authentication EntraInteractive

# Or, for a capture using a user-assigned managed identity on this Azure host:
Resume-SsaPerformanceCapture -CollectionPath 'C:\Assessments\Server01\collection' `
    -Authentication EntraManagedIdentity -UserId '<managed-identity-client-id>'
```

Configure Entra on the source separately and grant the identity the read-only
assessment permissions above, including connection access to `master`, `msdb`,
and the user databases. Selecting Entra does not turn an Azure SQL/Fabric endpoint
into a supported SQL Server assessment source. No Copilot account connection is
required by this module; the collector's SQL/Entra host configuration is what matters.

References:
[SqlClient Entra authentication modes](https://learn.microsoft.com/en-us/sql/connect/ado-net/sql/azure-active-directory-authentication)
and [Entra authentication for SQL Server](https://learn.microsoft.com/en-us/sql/relational-databases/security/authentication-access/azure-ad-authentication-sql-server-overview).

Ctrl+C/interruption retains committed evidence. After a process crash, the OS
releases the lock; the lock file may remain harmlessly on disk. A staging `.tmp`
file is not a committed observation. Do not delete valid segments to repair
sequence gaps.

Use local storage with free space appropriate to database/file count. Seven days
at 30 seconds produces roughly 20,161 observations before additional baselines
or gaps. Segment size scales with source file count and concurrent client sessions.
Offline analysis loads rate
observations in memory; large instances and extended captures need memory and
disk-capacity planning. No automatic retention or source-data deletion is performed.

## Security and artifact handling

HTML exports use a plain report header with the source instance and generation
time. The initial view shows migration readiness, grouped blockers, outstanding
review requirements, and compact sizing/cost comparisons. Repeated warnings and
technical evidence are collapsed; links to findings, coverage, alternatives, or
itemized prices reveal the corresponding details. Printing excludes the technical
appendix rather than expanding every diagnostic. JSON/CSV remain complete, and
report-handling notes are in Assumptions.

Connections encrypt traffic and validate certificates by default. Only use
`-TrustServerCertificate` after evaluating the resulting loss of certificate
validation. Credentials are not persisted; SQL passwords and Entra service
principal secrets use `SqlCredential` and `SecureString`, not connection-string
password text.

Relative output and collection paths resolve against the current PowerShell
filesystem location (`Get-Location`), not the process working directory.

Collection directories must be new or empty. Their protected, inheritable DACL
grants access only to the collecting Windows identity. Setting this DACL does
not modify ownership or audit settings and does not require `SeSecurityPrivilege`
or elevation. If directory protection fails, collection stops before connecting
to SQL or writing evidence. Nonempty directories and their permissions are never
rewritten.
When moving a bundle to another operator, arrange approved secure transfer and
destination ACLs yourself.

An initial SQL login or source-identity failure stops the assessment rather than
producing a report from missing evidence. If a lab server uses an untrusted
certificate, explicitly pass `-TrustServerCertificate` only after accepting the
loss of certificate validation; traffic remains encrypted. This switch does not
affect local filesystem permissions. Use a fresh output directory for a new
assessment once a collection already exists.

Definitions and job text can contain embedded credentials. The local evidence
bundle is **not redacted**. Presentation exports omit those texts and escape
HTML/JSON and CSV formula prefixes, but they still expose infrastructure and
business metadata. Do not treat an HTML or JSON report as public by default.

Only the explicit online pricing stage calls Azure's public pricing service,
with public SKU/region/currency filters. `-Offline` requires `-CollectionPath`
and prevents both SQL access and pricing HTTP. The HTML viewer makes no
automatic remote requests. Its documentation links are user-initiated.

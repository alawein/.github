<#
.SYNOPSIS
Read-only audit of every archived repo: is it isolated and inert?

.DESCRIPTION
Uses GitHub API GETs only. The full audit of the dedicated archive organization
includes visible repositories with unexpected names. Other accounts are filtered
by -Prefix. Secret and variable checks read counts. The report distinguishes
PASS, FAIL (verified drift), EXCEPT (recorded decision), and UNKNOWN.

Checks per repo
  archived flag on, topics (archived, do-not-use, stats-only, origin-<year>),
  description starts with "[ARCHIVE] ", homepage empty, Pages off, Actions off,
  webhook count 0, deploy key count 0, secret name count 0, workflow file count (info),
  custom property status=archived (org repos only).

Checks per org (only when -Owner is an organization)
  Actions disabled for all repositories, no org webhooks, no org secrets or variables,
  installed app count, base permission none, repo creation off, private forking off.

What it cannot see: apps installed on a personal account have no per-repo API, so the app
count is UNKNOWN there (verify by hand: Settings, Applications, Installed GitHub Apps).

.PARAMETER Owner
Account or org to audit. Default alawein. Use alawein-archive after the transfer.
.PARAMETER MapPath
Optional map CSV. A set homepage for a repo with a keep decision is EXCEPT.
.PARAMETER Prefix
Name prefix to audit. Default ARCHIVE-. A longer value (a full repo name) audits one repo, for a spot check.
.PARAMETER PauseMs
Wait between repos, in milliseconds. Default 300.
.PARAMETER OutFile
Optional NDJSON file for the results.

Exit code: 0 for a complete result without drift, 4 for known drift, 2 when
required evidence is unavailable, and 1 on a setup error.

.EXAMPLE
.\audit-archive.ps1
.\audit-archive.ps1 -Owner alawein-archive
.\audit-archive.ps1 -MapPath .\archive-rename-map.csv
#>
[CmdletBinding()]
param(
    [string]$Owner = 'alawein',
    [string]$MapPath = '',
    [string]$Prefix = 'ARCHIVE-',
    [int]$PauseMs = 300,
    [string]$OutFile = ''
)

Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

# The env token can be stale; gh then uses its own keyring login.
Remove-Item Env:GITHUB_TOKEN, Env:GH_TOKEN -ErrorAction SilentlyContinue

$GhCmd = Get-Command gh.exe -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $GhCmd) { Write-Host 'STOP: gh.exe not found'; exit 1 }
$Gh = $GhCmd.Source

if ($Prefix -cnotmatch '^[A-Za-z0-9._-]+$') { Write-Host 'STOP: -Prefix has bad characters'; exit 1 }
if ($Owner -cnotmatch '^[A-Za-z0-9._-]+$' -or $Owner -cmatch '^\.+$') { Write-Host 'STOP: -Owner has bad characters'; exit 1 }

# The only API call path. GET by default, with no method flag or body.
$Script:RateLimited = $false
function Get-Api {
    param([string]$Path, [ValidateSet('Object','List','Count')][string]$Shape = 'Object')
    if ($Path -cnotmatch '^[A-Za-z0-9/_.?=&-]+$') { throw ('unsafe API path: ' + $Path) }
    if ($Script:RateLimited) { return [pscustomobject]@{ Ok = $false; Detail = 'not read after HTTP 429'; Data = $null } }
    $call = @('api', $Path)
    if ($Shape -eq 'Count') {
        $call += @('--jq', '.total_count | if type == "number" and . >= 0 and floor == . then . else error("invalid total_count") end')
    }
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $out = & $Gh @call 2>&1; $code = $LASTEXITCODE }
    finally { $ErrorActionPreference = $prev }
    $text = (($out | ForEach-Object { "$_" }) -join "`n")
    $http = ''
    if ($text -match 'HTTP (\d{3})') { $http = $Matches[1] }
    if ($text -match '(?i)secondary rate limit|rate limit exceeded') { $http = '429' }
    if ($code -eq 0) {
        try {
            $body = $text.Trim()
            if ($Shape -eq 'Count' -and $body -cmatch '^[0-9]+$') { $data = [long]$body }
            elseif ($Shape -eq 'List' -and $body.StartsWith('[')) {
                $parsed = ConvertFrom-Json -InputObject ('{"rows":' + $body + '}') -ErrorAction Stop
                $data = $parsed.rows
                if (@($data | Where-Object { $_ -isnot [pscustomobject] }).Count) { throw 'unexpected list entry' }
            }
            elseif ($Shape -eq 'Object' -and $body.StartsWith('{')) { $data = ConvertFrom-Json -InputObject $body -ErrorAction Stop }
            else { throw 'unexpected response shape' }
            return [pscustomobject]@{ Ok = $true; Detail = ''; Data = $data }
        } catch {
            return [pscustomobject]@{ Ok = $false; Detail = 'response body was unavailable or malformed'; Data = $null }
        }
    }
    if ($http -eq '429') { $Script:RateLimited = $true }
    $detail = if ($http) { "HTTP $http" } else { "read failed (exit $code)" }
    return [pscustomobject]@{ Ok = $false; Detail = $detail; Data = $null }
}

# An empty JSON array can arrive as null in Windows PowerShell, so count with care.
function Get-Count {
    param($Data)
    if ($null -eq $Data) { return 0 }
    return @($Data).Count
}

$st = & $Gh auth status 2>&1 | Out-String
if ($st -notmatch 'Logged in') { Write-Host 'STOP: gh is not logged in (gh auth login)'; exit 1 }

$keepNames = @{}
if ($MapPath) {
    if (-not (Test-Path -LiteralPath $MapPath)) { Write-Host ('STOP: map not found: ' + $MapPath); exit 1 }
    $mapDecisions = @{}
    foreach ($r in (Import-Csv -LiteralPath $MapPath -Encoding UTF8)) {
        if (-not $r.new_name) { continue }
        if ($mapDecisions.ContainsKey($r.new_name) -and $mapDecisions[$r.new_name] -cne $r.decision) {
            Write-Host ('UNKNOWN: conflicting map decisions for ' + $r.new_name)
            exit 2
        }
        $mapDecisions[$r.new_name] = $r.decision
        if ($r.decision -ceq 'keep') { $keepNames[$r.new_name] = $true }
    }
}

$Script:Results = New-Object System.Collections.Generic.List[object]
function Add-Check {
    param([string]$Scope, [string]$Check, [string]$Status, [string]$Detail)
    $Script:Results.Add([pscustomobject]@{ Scope = $Scope; Check = $Check; Status = $Status; Detail = $Detail })
}
function Get-ObservedValue($Data, [string]$Field) {
    if ($null -ne $Data -and $null -ne $Data.PSObject.Properties[$Field]) { return ,$Data.$Field }
}
function Add-ObservedCheck([string]$Scope, [string]$Name, $Response, [string]$Field, $Expected) {
    if (-not $Response.Ok) { Add-Check $Scope $Name 'UNKNOWN' $Response.Detail; return }
    $actual = Get-ObservedValue $Response.Data $Field
    if ($null -eq $actual -or $actual.GetType() -ne $Expected.GetType()) {
        Add-Check $Scope $Name 'UNKNOWN' 'expected field was unavailable'
    } elseif ($actual -ceq $Expected) {
        Add-Check $Scope $Name 'PASS' ''
    } else {
        Add-Check $Scope $Name 'FAIL' ("observed=" + $actual + ", expected=" + $Expected)
    }
}
function Add-EmptyCheck([string]$Scope, [string]$Name, [string]$Path, [string]$Shape) {
    $response = Get-Api $Path $Shape
    if (-not $response.Ok) { Add-Check $Scope $Name 'UNKNOWN' $response.Detail; return }
    $count = if ($Shape -eq 'Count') { $response.Data } else { Get-Count $response.Data }
    if ($count -eq 0) { Add-Check $Scope $Name 'PASS' '' }
    else { Add-Check $Scope $Name 'FAIL' "$count returned" }
}

function Write-AuditReport([array]$Targets) {
    if ($Script:RateLimited) { Add-Check "account:$Owner" 'API rate limit' 'UNKNOWN' 'HTTP 429 stopped further reads; wait, then rerun' }
    Write-Host ''
    $repoNames = @($targets | ForEach-Object { $_.name })
    $failRepos = 0; $unknownRepos = 0; $exceptRepos = 0; $passRepos = 0
    foreach ($n in $repoNames) {
        $rs = @($Script:Results | Where-Object { $_.Scope -ceq $n })
        $f = @($rs | Where-Object { $_.Status -ceq 'FAIL' })
        $u = @($rs | Where-Object { $_.Status -ceq 'UNKNOWN' })
        $e = @($rs | Where-Object { $_.Status -ceq 'EXCEPT' })
        if ($f.Count -gt 0) { $tag = 'FAIL'; $failRepos++ }
        elseif ($u.Count -gt 0) { $tag = 'UNKNOWN'; $unknownRepos++ }
        elseif ($e.Count -gt 0) { $tag = 'EXCEPT'; $exceptRepos++ }
        else { $tag = 'PASS'; $passRepos++ }
        Write-Host ('{0} {1}' -f $tag, $n)
        foreach ($x in ($f + $u + $e)) { Write-Host ('    {0} {1}: {2}' -f $x.Status, $x.Check, $x.Detail) }
    }
    $extra = @($Script:Results | Where-Object { $_.Scope -cnotin $repoNames })
    $orgFail = @($extra | Where-Object { $_.Status -ceq 'FAIL' }).Count
    $unknownChecks = @($Script:Results | Where-Object { $_.Status -ceq 'UNKNOWN' }).Count
    if ($extra.Count -gt 0) {
        Write-Host ''
        Write-Host 'Org and account checks'
        foreach ($x in $extra) { Write-Host ('  {0} {1} {2}: {3}' -f $x.Status, $x.Scope, $x.Check, $x.Detail) }
    }
    Write-Host ''
    Write-Host ('Summary: repos selected {0}, PASS {1}, EXCEPT {2}, FAIL {3}, UNKNOWN {4}. Org or account FAIL: {5}. Unknown checks: {6}.' -f $repoNames.Count, $passRepos, $exceptRepos, $failRepos, $unknownRepos, $orgFail, $unknownChecks)

    if ($OutFile) {
        $ts = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        foreach ($x in $Script:Results) {
            $o = [ordered]@{ ts = $ts; owner = $Owner; scope = $x.Scope; check = $x.Check; status = $x.Status; detail = $x.Detail }
            Add-Content -LiteralPath $OutFile -Value ($o | ConvertTo-Json -Compress) -Encoding UTF8
        }
        Write-Host ('Results written to ' + $OutFile)
    }
    if ($unknownChecks -gt 0) { return 2 }
    if ($failRepos -gt 0 -or $orgFail -gt 0) { return 4 }
    return 0
}

# ---------- who is the owner ----------
$who = Get-Api ('users/' + $Owner)
$ownerType = Get-ObservedValue $who.Data 'type'
if (-not $who.Ok -or $ownerType -cnotin @('Organization', 'User')) {
    Add-Check "account:$Owner" 'owner type' 'UNKNOWN' ('could not verify owner type. ' + $who.Detail)
    exit (Write-AuditReport @())
}
$isOrg = $ownerType -ceq 'Organization'
$fullArchiveOrg = $isOrg -and $Owner -ieq 'alawein-archive' -and $Prefix -ceq 'ARCHIVE-'
Write-Host ('Audit of ' + $Owner + ' (' + $ownerType + '). Read-only GETs.')
if ($fullArchiveOrg) {
    $viewer = Get-Api 'user'
    $login = Get-ObservedValue $viewer.Data 'login'
    $admin = $false
    if ($login -is [string] -and $login -cmatch '^[A-Za-z0-9-]+$') {
        $membership = Get-Api "orgs/$Owner/memberships/$login"
        $admin = (Get-ObservedValue $membership.Data 'state') -ceq 'active' -and (Get-ObservedValue $membership.Data 'role') -ceq 'admin'
    }
    if ($admin) { Add-Check "org:$Owner" 'inventory coverage' 'PASS' 'active organization admin verified' }
    else { Add-Check "org:$Owner" 'inventory coverage' 'UNKNOWN' 'active admin membership could not be verified' }
}

# ---------- org checks ----------
if ($isOrg) {
    $s = "org:$Owner"
    $o = Get-Api ('orgs/' + $Owner)
    Add-ObservedCheck $s 'base permission none' $o 'default_repository_permission' 'none'
    Add-ObservedCheck $s 'repo creation off' $o 'members_can_create_repositories' $false
    Add-ObservedCheck $s 'private forking off' $o 'members_can_fork_private_repositories' $false
    $ap = Get-Api ('orgs/' + $Owner + '/actions/permissions')
    Add-ObservedCheck $s 'Actions disabled for all repos' $ap 'enabled_repositories' 'none'
    Add-EmptyCheck $s 'org webhooks 0' "orgs/$Owner/hooks" 'List'
    Add-EmptyCheck $s 'org secrets 0' "orgs/$Owner/actions/secrets" 'Count'
    Add-EmptyCheck $s 'org variables 0' "orgs/$Owner/actions/variables" 'Count'
    Add-EmptyCheck $s 'installed apps 0' "orgs/$Owner/installations" 'Count'
    Add-EmptyCheck $s 'outside collaborators 0' "orgs/$Owner/outside_collaborators" 'List'
}

# ---------- list the repos ----------
$listing = "orgs/$Owner/repos?type=all&per_page=100"
if (-not $isOrg) {
    $viewer = Get-Api 'user'
    if ($viewer.Ok -and (Get-ObservedValue $viewer.Data 'login') -ieq $Owner) {
        $listing = 'user/repos?affiliation=owner&visibility=all&per_page=100'
    } else {
        $listing = "users/$Owner/repos?type=owner&per_page=100"
        Add-Check "account:$Owner" 'private inventory' 'UNKNOWN' 'only public repositories could be listed'
    }
}
$repos = @()
$listedNames = @{}
for ($page = 1; ; $page++) {
    $lr = Get-Api ($listing + '&page=' + $page) 'List'
    if (-not $lr.Ok) {
        Add-Check "account:$Owner" 'repository inventory' 'UNKNOWN' $lr.Detail
        exit (Write-AuditReport @())
    }
    foreach ($row in $lr.Data) {
        $name = Get-ObservedValue $row 'name'
        if ($name -isnot [string] -or $name -cnotmatch '^[A-Za-z0-9._-]+$' -or $listedNames.ContainsKey($name)) {
            Add-Check "account:$Owner" 'repository inventory' 'UNKNOWN' 'invalid or repeated name'
            exit (Write-AuditReport @())
        }
        $listedNames[$name] = $true
        $repos += $row
    }
    if ($lr.Data.Count -lt 100) { break }
}
$targets = @($repos | Where-Object { $fullArchiveOrg -or $_.name.StartsWith($Prefix, [StringComparison]::Ordinal) } | Sort-Object name)
$retiredLeft = @($repos | Where-Object { $_.name -cmatch '^RETIRED-' })
$archivedOther = @($repos | Where-Object { (Get-ObservedValue $_ 'archived') -eq $true -and $_.name -cnotmatch '^(ARCHIVE-|RETIRED-)' })
Write-Host ('Repos visible under ' + $Owner + ': ' + $repos.Count + ', selected: ' + $targets.Count)
if ($targets.Count -eq 0 -and $Prefix -cne 'ARCHIVE-') {
    Add-Check "account:$Owner" 'requested repo selection' 'UNKNOWN' ('no visible repository matched ' + $Prefix)
}

# ---------- per repo ----------
foreach ($t in $targets) {
    $n = $t.name
    $p = 'repos/' + $Owner + '/' + $n
    if (-not $n.StartsWith('ARCHIVE-', [StringComparison]::Ordinal)) {
        Add-Check $n 'name prefix' 'FAIL' 'archive organization requires ARCHIVE-'
    }
    $g = Get-Api $p
    if (-not $g.Ok) { Add-Check $n 'read repo' 'UNKNOWN' $g.Detail; continue }
    $d = $g.Data
    Add-ObservedCheck $n 'archived' $g 'archived' $true

    $top = Get-ObservedValue $d 'topics'
    if ($top -isnot [array] -or @($top | Where-Object { $_ -isnot [string] -or [string]::IsNullOrWhiteSpace($_) }).Count) {
        Add-Check $n 'topics' 'UNKNOWN' 'topics were unavailable or malformed'
    }
    else {
        $miss = @(@('archived', 'do-not-use', 'stats-only') | Where-Object { $top -cnotcontains $_ })
        if (@($top | Where-Object { $_ -cmatch '^origin-\d{4}$' }).Count -lt 1) { $miss += 'origin-<year>' }
        if ($miss.Count -eq 0) { Add-Check $n 'topics' 'PASS' '' } else { Add-Check $n 'topics' 'FAIL' ('missing: ' + ($miss -join ', ')) }
    }

    $description = Get-ObservedValue $d 'description'
    if ($null -eq $d.PSObject.Properties['description'] -or ($null -ne $description -and $description -isnot [string])) {
        Add-Check $n 'description prefix' 'UNKNOWN' 'description was unavailable or malformed'
    }
    elseif ($description -and $description.StartsWith('[ARCHIVE] ', [StringComparison]::Ordinal)) { Add-Check $n 'description prefix' 'PASS' '' }
    else { Add-Check $n 'description prefix' 'FAIL' 'no [ARCHIVE] prefix' }

    $homepage = Get-ObservedValue $d 'homepage'
    if ($null -eq $d.PSObject.Properties['homepage'] -or ($null -ne $homepage -and $homepage -isnot [string])) {
        Add-Check $n 'homepage empty' 'UNKNOWN' 'homepage was unavailable or malformed'
    }
    elseif (-not $homepage) { Add-Check $n 'homepage empty' 'PASS' '' }
    elseif ($keepNames.ContainsKey($n)) { Add-Check $n 'homepage empty' 'EXCEPT' 'homepage set; map says keep (owner decision)' }
    else { Add-Check $n 'homepage empty' 'FAIL' 'homepage is set' }

    Add-ObservedCheck $n 'Pages off' $g 'has_pages' $false
    $ac = Get-Api ($p + '/actions/permissions')
    Add-ObservedCheck $n 'Actions off' $ac 'enabled' $false
    Add-EmptyCheck $n 'webhooks 0' "$p/hooks" 'List'
    Add-EmptyCheck $n 'deploy keys 0' "$p/keys" 'List'
    Add-EmptyCheck $n 'secret names 0' "$p/actions/secrets" 'Count'
    Add-EmptyCheck $n 'variable names 0' "$p/actions/variables" 'Count'

    $wf = Get-Api ($p + '/actions/workflows') 'Count'
    if ($wf.Ok) { Add-Check $n 'workflow files' 'NOTE' ([string]$wf.Data + ' (info only; Actions is what matters)') }

    if ($isOrg) {
        $pv = Get-Api ($p + '/properties/values') 'List'
        if ($pv.Ok) {
            $ok = $false
            foreach ($x in $pv.Data) { if ((Get-ObservedValue $x 'property_name') -ceq 'status' -and (Get-ObservedValue $x 'value') -ceq 'archived') { $ok = $true } }
            if ($ok) { Add-Check $n 'property status=archived' 'PASS' '' } else { Add-Check $n 'property status=archived' 'NOTE' 'optional org property not set' }
        }
        else { Add-Check $n 'property status=archived' 'NOTE' ('optional org property could not be read: ' + $pv.Detail) }
    }
    if (-not $Script:RateLimited) { Start-Sleep -Milliseconds $PauseMs }
}

# ---------- account-level notes ----------
if (-not $isOrg) {
    Add-Check "account:$Owner" 'installed apps' 'UNKNOWN' 'no per-repo API on a personal account; verify by hand: Settings, Applications, Installed GitHub Apps, each app: Repository access'
}
if (-not $fullArchiveOrg) {
    if ($retiredLeft.Count -gt 0) { Add-Check "account:$Owner" 'old RETIRED- names left' 'NOTE' ([string]$retiredLeft.Count + ' repos still use the old prefix') }
    if ($archivedOther.Count -gt 0) { Add-Check "account:$Owner" 'archived without ARCHIVE- name' 'NOTE' ([string]$archivedOther.Count + ' archived repos have another name') }
}

exit (Write-AuditReport $targets)

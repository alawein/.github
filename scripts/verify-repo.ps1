<#
.SYNOPSIS
  Read-only audit of one repo against the alawein standard.

.DESCRIPTION
  Makes GET calls only. PASS and FAIL describe observed values. UNKNOWN reports
  unavailable evidence. NOTE marks optional or inapplicable checks. Exit 0 means
  no drift or unavailable evidence, 1 means observed drift, and 2 means an
  incomplete audit or setup error. Reads that fail with 403, 429, or other
  non-404 errors stop the audit before making further calls.
  Checks: default branch, merge settings, wiki and projects, Dependabot (alerts, security updates and version config all off),
  secret scanning and private vulnerability reporting (public only), Actions token, branch ruleset, tag ruleset,
  required check names, labels, topics, license file, community files.

.PARAMETER Repo
  owner/name, for example alawein/example-app.

.PARAMETER Class
  Repo class: profile, docs, tool, site, or lab (docs\system\repos.md). Omit it
  when unknown: the license, issue, and test-check lines then print NOTE
  instead of PASS or FAIL.

.PARAMETER Language
  typescript (default) or python. A tool uses it to pick its test check
  (node-ci or python-ci). A site uses node-ci and a lab uses python-ci.

.PARAMETER Strict
  Private repos: also expect pull request and linear history in the ruleset.
  Class site implies it.

.PARAMETER CheckProfile
  standard audits ci.yml and the class checks. hub-check audits the approved
  TypeScript hub's check.yml and its required check job.

.PARAMETER RequirePrPolicy
  Expect the opt-in pr-policy gate and required context. Private repos need
  -Strict unless Class site implies it. Incompatible with hub-check.

.PARAMETER ExceptionsFile
  Owner exceptions, default docs\system\repo-exceptions.json. A listed check
  that fails prints EXCEPT and does not count as FAIL; one that passes adds a
  NOTE that the exception is no longer needed, and a listed name no check
  printed adds a NOTE too. A missing or bad file, or a repo listed twice, stops, exit 2.
.EXAMPLE
  .\verify-repo.ps1 -Repo alawein/example-app -Class tool -Language python
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)][string]$Repo,
  [ValidateSet('', 'profile', 'docs', 'tool', 'site', 'lab')][string]$Class = '',
  [ValidateSet('typescript', 'python')][string]$Language = 'typescript',
  [ValidateSet('standard', 'hub-check')][string]$CheckProfile = 'standard',
  [switch]$Strict,
  [switch]$RequirePrPolicy,
  [string]$ExceptionsFile = ''
)

$ErrorActionPreference = 'Continue'
# The environment token can be stale and shadow the gh keyring login.
Remove-Item Env:GITHUB_TOKEN, Env:GH_TOKEN -ErrorAction SilentlyContinue

# Use gh.exe explicitly: an extensionless gh shim can sit earlier on PATH.
$GhCmd = Get-Command gh.exe -ErrorAction SilentlyContinue | Select-Object -First 1
$Gh = 'gh'
if ($GhCmd) { $Gh = $GhCmd.Source }

$KitRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'lib/check-policy.ps1')
$BaseChecks = @('markdown-lint', 'link-check', 'actionlint', 'pr-title')
if ($RequirePrPolicy) { $BaseChecks += 'pr-policy' }
try { $checkPolicy = Get-CheckPolicy -Repo $Repo -Class $Class -Language $Language -CheckProfile $CheckProfile -Strict:$Strict -RequirePrPolicy:$RequirePrPolicy }
catch { Write-Host ('STOP: ' + $_.Exception.Message); exit 2 }
$RequiredChecks = @($checkPolicy.RequiredChecks)
$workflowPath = $checkPolicy.WorkflowPath
if (-not $ExceptionsFile) { $ExceptionsFile = Join-Path $KitRoot 'docs/system/repo-exceptions.json' }
$Excused = @()
$ExcusedOn = ''
try {
  $excDoc = Get-Content -LiteralPath $ExceptionsFile -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
  if (-not ($excDoc.schema -is [long] -and $excDoc.schema -eq 1)) { throw 'schema is not the number 1' }
  $repos = @($excDoc.exceptions | ForEach-Object { ([string]$_.repo).ToLowerInvariant() })
  if (@($repos | Group-Object | Where-Object Count -gt 1).Count) { throw 'a repo is listed more than once' }
  foreach ($e in @($excDoc.exceptions)) {
    if ([string]$e.repo -ieq $Repo) { $Excused = @($e.checks | ForEach-Object { [string]$_ }); $ExcusedOn = [string]$e.decided }
  }
} catch { Write-Host ('STOP: exceptions file: {0}: {1}' -f $ExceptionsFile, $_.Exception.Message); exit 2 }
$script:Pass = 0
$script:Fail = 0
$script:Except = 0
$script:Unknown = 0

$script:Seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
function Add-Result([string]$Name, [bool]$Ok, [string]$Detail) {
  [void]$script:Seen.Add($Name)
  $isExcused = $Excused -ccontains $Name
  if ($Ok) { $script:Pass++; $tag = 'PASS' }
  elseif ($isExcused) { $script:Except++; Write-Host ('EXCEPT  {0}: {1} (owner decision {2})' -f $Name, $Detail, $ExcusedOn); return }
  else { $script:Fail++; $tag = 'FAIL' }
  Write-Host ('{0}  {1}: {2}' -f $tag, $Name, $Detail)
  if ($Ok -and $isExcused) { Write-Host ('NOTE  exception no longer needed: {0}' -f $Name) }
}
function Add-Note([string]$Name, [string]$Detail) { Write-Host ('NOTE  {0}: {1}' -f $Name, $Detail) }
function Add-Unknown([string]$Name, [string]$Detail) {
  [void]$script:Seen.Add($Name)
  $script:Unknown++
  Write-Host ('UNKNOWN  {0}: {1}' -f $Name, $Detail)
}
function Add-ObservedResult([string]$Name, $Value, $Expected) {
  if ($null -eq $Value -or $Value.GetType() -ne $Expected.GetType()) {
    Add-Unknown $Name 'expected value was not readable'
  } else {
    Add-Result $Name ($Value -ceq $Expected) ("observed=" + $Value + ", expected=" + $Expected)
  }
}

# A read may fail only with 404 (not there). Any other failure (403, 429, 5xx, network) stops
# the audit: a failed read is not evidence that something is missing.
function Stop-OnReadError([string]$Text, [int]$Code, [string]$Path) {
  if ($Code -eq 0) { return }
  $http = ''
  if ($Text -match 'HTTP (\d{3})') { $http = $Matches[1] }
  if ($http -eq '404') { return }
  if (-not $http) { $http = 'not reported' }
  Add-Unknown $Path ("read failed (exit $Code, HTTP $http); stopping")
  if ($Text -match 'Upgrade to GitHub Pro') { Write-Host 'See docs\system\repos.md, section "Private repo limits and fallback".' }
  exit 2
}

# GET only. Returns Code, Out, and Json when the body parses.
function Get-Api([string[]]$GhArgs) {
  $text = (& $Gh api @GhArgs 2>&1 | Out-String).Trim()
  $code = $LASTEXITCODE
  Stop-OnReadError $text $code $GhArgs[0]
  $json = $null
  if ($code -eq 0 -and ($text.StartsWith('{') -or $text.StartsWith('['))) {
    try { $json = $text | ConvertFrom-Json -ErrorAction Stop } catch { $json = $null }
  }
  return [pscustomobject]@{ Code = $code; Out = $text; Json = $json }
}

function Read-LabelNames([string]$Path) {
  $items = New-Object System.Collections.ArrayList
  $cur = $null
  foreach ($line in (Get-Content -LiteralPath $Path)) {
    if ($line -match '^\s*#' -or $line.Trim() -eq '') { continue }
    if ($line -match '^-\s+name:\s*"?([^"]+?)"?\s*$') {
      if ($cur) { [void]$items.Add($cur) }
      $cur = [pscustomobject]@{ Name = $Matches[1]; Color = ''; Description = ''; Aliases = @() }
    }
    elseif ($cur -and $line -match '^\s+color:\s*"?([0-9a-fA-F]{6})"?\s*$') { $cur.Color = $Matches[1].ToLower() }
    elseif ($cur -and $line -match '^\s+description:\s*"(.*)"\s*$') { $cur.Description = $Matches[1] }
    elseif ($cur -and $line -match '^\s+aliases:\s*\[(.*)\]\s*$') {
      $cur.Aliases = @($Matches[1] -split ',' | ForEach-Object { $_.Trim().Trim('"') } | Where-Object { $_ })
    }
  }
  if ($cur) { [void]$items.Add($cur) }
  return $items
}

function Test-Path-Api([string]$Path, [string]$Repository = $Repo) {
  $endpoint = "repos/$Repository/contents/$Path"
  $t = (& $Gh api $endpoint --jq '.name' 2>&1 | Out-String).Trim()
  $c = $LASTEXITCODE
  Stop-OnReadError $t $c $endpoint
  if ($c -ne 0) { return $false }
  if ($t -cne ($Path -split '/')[-1]) { return $null }
  return $true
}
function Add-PathResult([string]$Name, [string]$Path, [bool]$Expected, [string]$Detail) {
  $observed = Test-Path-Api $Path
  if ($null -eq $observed) { Add-Unknown $Name 'file metadata was unavailable' }
  else { Add-Result $Name ($observed -eq $Expected) $Detail }
}

# ---------- repo ----------

if ($Repo -notmatch '^[^/]+/[^/]+$') { Write-Host 'STOP: -Repo must look like alawein/name'; exit 2 }
if ($Repo -match '^(alawein-archive/|[^/]+/ARCHIVE-)') { Write-Host 'STOP: use scripts\audit-archive.ps1 for archive repositories.'; exit 2 }
$classText = $Class
if (-not $classText) { $classText = 'unknown' }
Write-Host "Audit of $Repo (class $classText), read-only"
Write-Host ''

$auth = (& $Gh auth status 2>&1 | Out-String)
if ($auth -notmatch 'Logged in') { Write-Host 'STOP: gh is not logged in (run gh auth login)'; exit 2 }

$r = Get-Api @("repos/$Repo")
if ($r.Code -ne 0 -or $r.Json.visibility -cnotin @('public', 'private', 'internal')) {
  Add-Unknown "$Repo repository metadata" 'repository visibility could not be verified'
  exit 2
}
$i = $r.Json
$isPublic = ($i.visibility -eq 'public')
if ($RequirePrPolicy -and -not $isPublic -and -not $checkPolicy.RequireChecks) { Write-Host 'STOP: RequirePrPolicy on a private repo requires -Strict (Class site implies it)'; exit 2 }
if ($CheckProfile -eq 'hub-check' -and $isPublic) { Write-Host 'STOP: hub-check is approved for the private hub only'; exit 2 }
$useStrict = $checkPolicy.RequireChecks

Add-ObservedResult 'repo not archived' $i.archived $false
Add-ObservedResult 'default branch' $i.default_branch 'main'
if ($null -eq $i.PSObject.Properties['description'] -or ($null -ne $i.description -and $i.description -isnot [string])) {
  Add-Unknown 'description' 'field was unavailable or malformed'
}
else { Add-Result 'description' ([bool]$i.description) ("length " + ([string]$i.description).Length) }
Add-ObservedResult 'squash merge on' $i.allow_squash_merge $true
Add-ObservedResult 'merge commits off' $i.allow_merge_commit $false
Add-ObservedResult 'rebase merge off' $i.allow_rebase_merge $false
Add-ObservedResult 'squash title is PR_TITLE' $i.squash_merge_commit_title 'PR_TITLE'
Add-ObservedResult 'squash message is blank' $i.squash_merge_commit_message 'BLANK'
Add-ObservedResult 'delete branch on merge' $i.delete_branch_on_merge $true
Add-ObservedResult 'auto-merge allowed' $i.allow_auto_merge $true
Add-ObservedResult 'wiki off' $i.has_wiki $false
Add-ObservedResult 'projects off' $i.has_projects $false
if ($Class -eq 'profile') {
  Add-ObservedResult 'issues off (profile)' $i.has_issues $false
  Add-ObservedResult 'discussions off (profile)' $i.has_discussions $false
} elseif (-not $Class) {
  Add-Note 'issues and discussions' ("has_issues=" + $i.has_issues + ", has_discussions=" + $i.has_discussions + " (pass -Class to judge)")
}

# ---------- security ----------

$va = Get-Api @("repos/$Repo/vulnerability-alerts")
if ($va.Code -eq 0) { Add-Result 'Dependabot alerts off' $false 'endpoint reports enabled' }
elseif ($i.permissions.admin -is [bool] -and $i.permissions.admin) { Add-Result 'Dependabot alerts off' $true 'HTTP 404 with repository admin access' }
else { Add-Unknown 'Dependabot alerts off' 'HTTP 404 and admin access was not verified' }
$sf = Get-Api @("repos/$Repo/automated-security-fixes")
Add-ObservedResult 'Dependabot security updates off' $sf.Json.enabled $false
if ($isPublic) {
  $sa = $i.security_and_analysis
  $ss = $null; $pp = $null
  if ($sa) { $ss = $sa.secret_scanning.status; $pp = $sa.secret_scanning_push_protection.status }
  Add-ObservedResult 'secret scanning on' $ss 'enabled'
  Add-ObservedResult 'push protection on' $pp 'enabled'
} else {
  Add-Note 'secret scanning, push protection, CodeQL' 'depend on the GitHub plan for private repos (check your plan); use the local scan in docs\system\repos.md'
}
if ($isPublic) {
  $pv = Get-Api @("repos/$Repo/private-vulnerability-reporting")
  Add-ObservedResult 'private vulnerability reporting on' $pv.Json.enabled $true
} else {
  Add-Note 'private vulnerability reporting' 'public repos only'
}

# ---------- Actions ----------

$aw = Get-Api @("repos/$Repo/actions/permissions/workflow")
Add-ObservedResult 'Actions token read only' $aw.Json.default_workflow_permissions 'read'
Add-ObservedResult 'Actions cannot approve PRs' $aw.Json.can_approve_pull_request_reviews $false
$ap = Get-Api @("repos/$Repo/actions/permissions")
Add-ObservedResult 'SHA pinning required (turn on after first green CI run)' $ap.Json.sha_pinning_required $true

# Read workflow readiness before judging private required checks. A missing
# workflow is a bootstrap state, while a ready workflow needs matching rules.
$workflow = Get-Api @("repos/$Repo/contents/$workflowPath", '-H', 'Accept: application/vnd.github.raw')
$ciText = $workflow.Out
$readiness = Get-CheckWorkflowReadiness $checkPolicy $ciText ''
if ($readiness.NeedsMetadata) {
  $metadata = Get-Api @("repos/$Repo/contents/$($checkPolicy.MetadataWorkflowPath)", '-H', 'Accept: application/vnd.github.raw')
  $readiness = Get-CheckWorkflowReadiness $checkPolicy $ciText $metadata.Out
}
$ciOk = ($workflow.Code -eq 0 -and $readiness.Missing.Count -eq 0)
if ($RequirePrPolicy -and $ciText -match '(?<![0-9a-fA-F])0{40}(?![0-9a-fA-F])') { $ciOk = $false }

# ---------- rulesets ----------

$rl = Get-Api @("repos/$Repo/rulesets", '--paginate', '--jq', '.[] | [.id,.name] | @tsv')
$ids = @{}
$rulesetsKnown = ($rl.Code -eq 0)
if ($rl.Code -eq 0 -and $rl.Out) {
  foreach ($row in ($rl.Out -split "`r?`n")) {
    $p = $row -split "`t"
    if ($p.Count -ne 2 -or $p[0] -notmatch '^[0-9]+$' -or -not $p[1] -or $ids.ContainsKey($p[1])) { $rulesetsKnown = $false; break }
    $ids[$p[1]] = $p[0]
  }
}
if (-not $rulesetsKnown) { Add-Unknown 'ruleset list readable' 'ruleset IDs and names could not be verified' }

function Get-RuleTypes($rs) { return @($rs.rules | ForEach-Object { $_.type }) }
function Test-RulesReadable($rs) {
  return ($rs.rules -is [array] -and -not @($rs.rules | Where-Object {
    $_ -isnot [pscustomobject] -or $_.type -isnot [string] -or [string]::IsNullOrWhiteSpace($_.type)
  }).Count)
}
function Test-RulesetCommon([string]$Name, $rs, [string]$Target, [string]$RefPattern) {
  Add-ObservedResult "$Name active" $rs.enforcement 'active'
  if ($rs.bypass_actors -isnot [array] -or @($rs.bypass_actors | Where-Object { $null -eq $_ }).Count) {
    Add-Unknown "$Name has no bypass actors" 'bypass actors were unavailable'
  } else {
    Add-Result "$Name has no bypass actors" ($rs.bypass_actors.Count -eq 0) ("bypass_actors=" + $rs.bypass_actors.Count)
  }
  Add-ObservedResult "$Name target" $rs.target $Target
  $inc = $rs.conditions.ref_name.include
  $exc = $rs.conditions.ref_name.exclude
  if ($inc -isnot [array] -or $exc -isnot [array] -or @($inc + $exc | Where-Object { $_ -isnot [string] }).Count) {
    Add-Unknown "$Name ref" 'ref include or exclude fields were unavailable'
  } else {
    Add-Result "$Name ref" ($inc -contains $RefPattern -and $exc.Count -eq 0) ("include=" + ($inc -join ',') + "; exclude=" + ($exc -join ','))
  }
}

$branchName = 'main-protection'
if (-not $isPublic) { $branchName = 'main-guard' }
if ($rulesetsKnown -and -not $ids.ContainsKey($branchName)) {
  Add-Result "ruleset $branchName exists" $false 'not found'
} elseif ($rulesetsKnown) {
  $d = Get-Api @("repos/$Repo/rulesets/" + $ids[$branchName])
  if (-not (Test-RulesReadable $d.Json)) { Add-Unknown "ruleset $branchName readable" 'rules were unavailable or malformed' }
  else {
    $rs = $d.Json
    Add-Result "ruleset $branchName exists" $true ("id " + $ids[$branchName])
    Test-RulesetCommon $branchName $rs 'branch' 'refs/heads/main'
    $types = Get-RuleTypes $rs
    $need = @('deletion', 'non_fast_forward')
    if ($isPublic -or ($useStrict -and $CheckProfile -ne 'hub-check')) { $need += @('required_linear_history', 'pull_request') }
    if ($isPublic) { $need += @('required_signatures', 'required_status_checks') }
    if ($CheckProfile -eq 'hub-check') { $need += 'required_status_checks' }
    $requirePrivateChecks = (-not $isPublic -and $useStrict -and $CheckProfile -eq 'standard' -and $ciOk)
    if ($requirePrivateChecks) { $need += 'required_status_checks' }
    foreach ($t in $need) { Add-Result "$branchName rule $t" ($types -contains $t) $(if ($types -contains $t) { 'present' } else { 'missing' }) }
    $pr = $rs.rules | Where-Object { $_.type -eq 'pull_request' } | Select-Object -First 1
    if ($pr) {
      Add-Result "$branchName approvals" ($pr.parameters.required_approving_review_count -eq 0) ("required_approving_review_count=" + $pr.parameters.required_approving_review_count + ", want 0 (solo owner)")
      $mm = @($pr.parameters.allowed_merge_methods)
      Add-Result "$branchName squash only" ($mm.Count -eq 1 -and $mm[0] -eq 'squash') ("allowed_merge_methods=" + ($mm -join ','))
    }
    $sc = $rs.rules | Where-Object { $_.type -eq 'required_status_checks' } | Select-Object -First 1
    if ($sc) {
      try { $observedChecks = @(Get-StatusCheckRequirements $rs) }
      catch { Add-Unknown "ruleset $branchName required checks" 'status check requirements were malformed'; exit 2 }
      $ctx = @($observedChecks | ForEach-Object { $_.context } | Sort-Object)
      $want = @($RequiredChecks | Sort-Object)
      $same = (@($RequiredChecks | Where-Object { -not (Test-StatusCheckRequirement ([pscustomobject]@{context=$_}) $observedChecks) }).Count -eq 0)
      # With no -Class the test check is unknown, so only require the base names.
      if (-not $Class) { $same = (@($BaseChecks | Where-Object { $ctx -cnotcontains $_ }).Count -eq 0) }
      $producers = @($observedChecks | Where-Object { $null -ne $_.integration_id } | ForEach-Object { "$($_.context)@$($_.integration_id)" })
      Add-Result "$branchName required checks" $same ("have: " + ($ctx -join ', ') + "; baseline: " + ($want -join ', ') + "; producers: " + ($producers -join ', '))
    } elseif ($CheckProfile -eq 'hub-check' -or $requirePrivateChecks) {
      Add-Result "$branchName required checks" $false ('missing required context: ' + ($RequiredChecks -join ', '))
    } elseif ($isPublic -or $useStrict) {
      if ($useStrict -and -not $isPublic) { Add-Note "$branchName required checks" 'none set; add them when ci.yml exists (setup-repo.ps1 -Strict adds them)' }
    }
  }
}

if ($rulesetsKnown -and -not $ids.ContainsKey('release-tags')) {
  Add-Result 'ruleset release-tags exists' $false 'not found'
} elseif ($rulesetsKnown) {
  $d = Get-Api @("repos/$Repo/rulesets/" + $ids['release-tags'])
  if (-not (Test-RulesReadable $d.Json)) { Add-Unknown 'ruleset release-tags readable' 'rules were unavailable or malformed' }
  else {
    Add-Result 'ruleset release-tags exists' $true ("id " + $ids['release-tags'])
    Test-RulesetCommon 'release-tags' $d.Json 'tag' 'refs/tags/v*'
    $types = Get-RuleTypes $d.Json
    foreach ($t in @('deletion', 'non_fast_forward')) { Add-Result "release-tags rule $t" ($types -contains $t) $(if ($types -contains $t) { 'present' } else { 'missing' }) }
  }
}

# ---------- labels ----------

$labelsPath = Join-Path $KitRoot 'templates\labels.yml'
if (-not (Test-Path -LiteralPath $labelsPath)) {
  Add-Unknown 'labels.yml readable' 'local baseline was unavailable'
} else {
  $want = Read-LabelNames $labelsPath
  $lr = Get-Api @("repos/$Repo/labels?per_page=100", '--paginate', '--jq', '.[] | [.name,.color,(.description // "")] | @tsv')
  $have = @{}
  $labelsKnown = $lr.Code -eq 0
  foreach ($row in ($lr.Out -split "`r?`n" | Where-Object { $_ })) {
    $p = $row -split "`t"
    if ($p.Count -lt 2 -or -not $p[0] -or $p[1] -notmatch '^[0-9a-fA-F]{6}$' -or $have.ContainsKey($p[0])) { $labelsKnown = $false; break }
    $dsc = ''
    if ($p.Count -ge 3) { $dsc = $p[2] }
    $have[$p[0]] = [pscustomobject]@{ Color = $p[1].ToLower(); Description = $dsc }
  }
  if (-not $labelsKnown) { Add-Unknown 'labels readable' 'label metadata could not be verified' }
  else {
    foreach ($l in $want) {
      $h = $have[$l.Name]
      if (-not $h) { Add-Result "label $($l.Name)" $false 'missing'; continue }
      $ok = ($h.Color -eq $l.Color -and $h.Description -ceq $l.Description)
      Add-Result "label $($l.Name)" $ok $(if ($ok) { 'color and description match' } else { "color=$($h.Color) want $($l.Color); description differs" })
    }
    $names = @($want | ForEach-Object { $_.Name })
    $extra = @($have.Keys | Where-Object { $names -notcontains $_ })
    if ($extra.Count -gt 0) { Add-Note 'additional labels' ($extra -join ', ') }
    else { Add-Result 'no extra labels' $true 'canonical labels only' }
  }
}

# ---------- topics ----------

$tp = Get-Api @("repos/$Repo/topics")
if ($isPublic) {
  $names = $tp.Json.names
  if ($names -is [array] -and -not @($names | Where-Object { $_ -isnot [string] -or [string]::IsNullOrWhiteSpace($_) }).Count) {
    Add-Result 'topics set' ($names.Count -gt 0) ("count " + $names.Count)
  } else { Add-Unknown 'topics set' 'topic list was unavailable or malformed' }
} else { Add-Note 'topics' 'optional on private repos' }

# ---------- files ----------

Add-PathResult 'README.md' 'README.md' $true 'root README'
Add-Result "$workflowPath with the required jobs" $ciOk ("$workflowPath defines " + ($RequiredChecks -join ', '))
Add-PathResult 'no dependabot.yml' '.github/dependabot.yml' $false 'Dependabot version updates are off'
if ($isPublic) {
  Add-PathResult 'CODEOWNERS' '.github/CODEOWNERS' $true '.github/CODEOWNERS'
  $sec = $false
  $securityUnknown = $false
  foreach ($path in @('SECURITY.md', '.github/SECURITY.md', 'docs/SECURITY.md')) {
    $observed = Test-Path-Api $path
    if ($observed -eq $true) { $sec = $true; break }
    if ($null -eq $observed) { $securityUnknown = $true }
  }
  if (-not $sec) {
    $observed = Test-Path-Api 'SECURITY.md' 'alawein/.github'
    if ($observed -eq $true) { $sec = $true }
    if ($null -eq $observed) { $securityUnknown = $true }
  }
  $check = 'SECURITY.md (repo or central alawein/.github)'
  if (-not $sec -and $securityUnknown) { Add-Unknown $check 'file metadata was unavailable' }
  else {
    Add-Result $check $sec 'security policy reachable'
  }
}
$cp = Get-Api @("repos/$Repo/community/profile")
if ($cp.Json.files -and $null -ne $cp.Json.files.PSObject.Properties['pull_request_template']) {
  $hasPr = ($null -ne $cp.Json.files.pull_request_template)
  Add-Result 'PR template (repo or central)' $hasPr 'community profile'
} else {
  Add-Unknown 'community profile readable' 'pull request template evidence was unavailable'
}

# ---------- license ----------

$lic = Get-Api @("repos/$Repo/license")
$spdx = 'none'
if ($lic.Code -eq 0 -and $lic.Json -and $lic.Json.license) { $spdx = $lic.Json.license.spdx_id }
$wantLicense = $null   # $true required, $false none expected, $null unknown
switch ($Class) {
  'profile' { $wantLicense = $false }
  'site'    { $wantLicense = $false }
  'docs'    { $wantLicense = $isPublic }
  'tool'    { $wantLicense = $isPublic }
  'lab'     { $wantLicense = $isPublic }
}
if ($null -eq $wantLicense) { Add-Note 'license file' 'pass -Class to judge' }
elseif ($lic.Code -eq 0 -and ($lic.Json.license.spdx_id -isnot [string] -or -not $lic.Json.license.spdx_id)) {
  $licenseCheck = if ($wantLicense) { 'license file present' } else { 'no license (class default)' }
  Add-Unknown $licenseCheck 'license metadata was incomplete'
}
elseif ($wantLicense) { Add-Result 'license file present' ($spdx -ne 'none') ("spdx=" + $spdx) }
else { Add-Result 'no license (class default)' ($spdx -eq 'none') ("spdx=" + $spdx) }
if ($spdx -eq 'NOASSERTION') { Add-Note 'license file' 'GitHub could not match the text to an SPDX id' }

# ---------- result ----------

foreach ($n in $Excused) { if (-not $script:Seen.Contains($n)) { Write-Host ('NOTE  exception matches no check this audit ran: {0}' -f $n) } }
Write-Host ''
Write-Host ('Result: {0} pass, {1} fail, {2} excepted, {3} unknown' -f $script:Pass, $script:Fail, $script:Except, $script:Unknown)
if ($script:Unknown -gt 0) { exit 2 }
if ($script:Fail -gt 0) { exit 1 }
exit 0

<#
.SYNOPSIS
    Two-stage leaver deprovisioning plus stale-account sweep (leaver automation).

.DESCRIPTION
    Stage 1 (termination date): SUSPEND the user. Kills sessions, blocks auth, reversible.
    Stage 2 (termination date + 7 days): DEACTIVATE. SCIM pushes deactivation to apps,
    group memberships removed, account fully offboarded.
    Also flags ACTIVE users with no login in 90+ days for review.

    Run with -WhatIf first. Always.

    Part of the okta-lifecycle-management lab by Abner Pena.

.EXAMPLE
    ./deprovision-users.ps1 -TerminationsCsv ./sample-data/terminations.csv -OktaDomain "dev-12345678.okta.com" -WhatIf

.EXAMPLE
    ./deprovision-users.ps1 -TerminationsCsv ./sample-data/terminations.csv -OktaDomain "dev-12345678.okta.com"
#>

[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$TerminationsCsv,
    [Parameter(Mandatory)][string]$OktaDomain,
    [int]$DeactivationGraceDays = 7,
    [int]$StaleThresholdDays = 90,
    [string]$ReportPath = "./deprovisioning-report.csv"
)

$ErrorActionPreference = "Stop"
if (-not $env:OKTA_API_TOKEN) { throw "OKTA_API_TOKEN environment variable not set. See SETUP.md." }

$baseUrl = "https://$OktaDomain/api/v1"
$headers = @{
    "Authorization" = "SSWS $($env:OKTA_API_TOKEN)"
    "Accept"        = "application/json"
    "Content-Type"  = "application/json"
}

$report = New-Object System.Collections.Generic.List[object]

function Invoke-OktaApi {
    param([string]$Method, [string]$Uri)
    Start-Sleep -Milliseconds 500
    try {
        return Invoke-RestMethod -Method $Method -Uri $Uri -Headers $headers
    }
    catch {
        if ($_.Exception.Response.StatusCode.value__ -eq 429) {
            Write-Warning "Rate limited. Sleeping 30s."
            Start-Sleep -Seconds 30
            return Invoke-OktaApi -Method $Method -Uri $Uri
        }
        throw
    }
}

function Add-Report {
    param([string]$Login, [string]$Stage, [string]$Action, [string]$Detail)
    $script:report.Add([pscustomobject]@{
        Timestamp = (Get-Date -Format "o")
        Login     = $Login
        Stage     = $Stage
        Action    = $Action
        Detail    = $Detail
    })
}

$today = (Get-Date).Date
$terms = Import-Csv -Path $TerminationsCsv

Write-Host "Processing $($terms.Count) termination records..." -ForegroundColor Cyan

foreach ($t in $terms) {
    $login    = $t.email.ToLower()
    $termDate = ([datetime]$t.terminationDate).Date
    $found    = Invoke-OktaApi -Method GET -Uri "$baseUrl/users?q=$login&limit=1"

    if (-not $found) {
        Add-Report -Login $login -Stage "n/a" -Action "not-found" -Detail "no matching Okta user"
        continue
    }
    $user = $found[0]

    # ---- Stage 1: suspend on termination date ----
    if ($today -ge $termDate -and $user.status -eq "ACTIVE") {
        if ($PSCmdlet.ShouldProcess($login, "SUSPEND (stage 1)")) {
            Invoke-OktaApi -Method POST -Uri "$baseUrl/users/$($user.id)/lifecycle/suspend" | Out-Null
            # Kill all active sessions immediately; suspension alone does not clear them
            Invoke-OktaApi -Method DELETE -Uri "$baseUrl/users/$($user.id)/sessions" | Out-Null
            Add-Report -Login $login -Stage "1-suspend" -Action "suspended" -Detail "sessions revoked, term date $($t.terminationDate)"
            Write-Host "  SUSPENDED   $login" -ForegroundColor Yellow
        } else {
            Add-Report -Login $login -Stage "1-suspend" -Action "would-suspend" -Detail "WhatIf"
        }
        continue
    }

    # ---- Stage 2: deactivate after grace period ----
    if ($today -ge $termDate.AddDays($DeactivationGraceDays) -and $user.status -eq "SUSPENDED") {
        if ($PSCmdlet.ShouldProcess($login, "DEACTIVATE (stage 2)")) {
            # Record group memberships before removal, for the audit trail
            $groups = Invoke-OktaApi -Method GET -Uri "$baseUrl/users/$($user.id)/groups"
            $groupNames = ($groups | Where-Object { $_.type -eq "OKTA_GROUP" } | ForEach-Object { $_.profile.name }) -join ";"

            Invoke-OktaApi -Method POST -Uri "$baseUrl/users/$($user.id)/lifecycle/deactivate" | Out-Null
            Add-Report -Login $login -Stage "2-deactivate" -Action "deactivated" -Detail "groups removed: $groupNames"
            Write-Host "  DEACTIVATED $login" -ForegroundColor Red
        } else {
            Add-Report -Login $login -Stage "2-deactivate" -Action "would-deactivate" -Detail "WhatIf"
        }
        continue
    }

    Add-Report -Login $login -Stage "pending" -Action "no-action" -Detail "status=$($user.status), grace period not elapsed"
}

# ---- Stale account sweep: ACTIVE users, no login in N days ----
Write-Host "Running stale-account sweep (>$StaleThresholdDays days since last login)..." -ForegroundColor Cyan
$cutoff = $today.AddDays(-$StaleThresholdDays)
$active = Invoke-OktaApi -Method GET -Uri "$baseUrl/users?filter=status eq `"ACTIVE`"&limit=200"

foreach ($u in $active) {
    $lastLogin = if ($u.lastLogin) { ([datetime]$u.lastLogin).Date } else { $null }
    if (-not $lastLogin -or $lastLogin -lt $cutoff) {
        $detail = if ($lastLogin) { "last login $lastLogin" } else { "never logged in" }
        Add-Report -Login $u.profile.login -Stage "sweep" -Action "flag-stale" -Detail $detail
        Write-Host "  STALE       $($u.profile.login) ($detail)" -ForegroundColor Magenta
    }
}

$report | Export-Csv -Path $ReportPath -NoTypeInformation
Write-Host "Done. Report: $ReportPath ($($report.Count) rows)"

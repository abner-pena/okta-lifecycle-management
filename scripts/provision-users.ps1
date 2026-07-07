<#
.SYNOPSIS
    Bulk user provisioning into Okta from an HR CSV feed (joiner automation).

.DESCRIPTION
    Creates users in STAGED status with profile attributes mapped from the CSV,
    then optionally activates users whose start date is today.
    Logs every operation to provisioning-log.csv.

    Part of the okta-lifecycle-management lab by Abner Pena.

.EXAMPLE
    ./provision-users.ps1 -CsvPath ./sample-data/new-hires.csv -OktaDomain "dev-12345678.okta.com"

.EXAMPLE
    ./provision-users.ps1 -ActivateDueToday -OktaDomain "dev-12345678.okta.com"
#>

[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$CsvPath,
    [Parameter(Mandatory)][string]$OktaDomain,
    [switch]$ActivateDueToday,
    [string]$LogPath = "./provisioning-log.csv"
)

$ErrorActionPreference = "Stop"

if (-not $env:OKTA_API_TOKEN) {
    throw "OKTA_API_TOKEN environment variable not set. See SETUP.md."
}

$baseUrl = "https://$OktaDomain/api/v1"
$headers = @{
    "Authorization" = "SSWS $($env:OKTA_API_TOKEN)"
    "Accept"        = "application/json"
    "Content-Type"  = "application/json"
}

function Invoke-OktaApi {
    param([string]$Method, [string]$Uri, [object]$Body)
    Start-Sleep -Milliseconds 500  # throttle: dev tenant rate limits
    try {
        $params = @{ Method = $Method; Uri = $Uri; Headers = $headers }
        if ($Body) { $params.Body = ($Body | ConvertTo-Json -Depth 6) }
        return Invoke-RestMethod @params
    }
    catch {
        $status = $_.Exception.Response.StatusCode.value__
        if ($status -eq 429) {
            Write-Warning "Rate limited. Sleeping 30s."
            Start-Sleep -Seconds 30
            return Invoke-OktaApi -Method $Method -Uri $Uri -Body $Body
        }
        throw
    }
}

function Write-Log {
    param([string]$Login, [string]$Action, [string]$Result, [string]$Detail)
    [pscustomobject]@{
        Timestamp = (Get-Date -Format "o")
        Login     = $Login
        Action    = $Action
        Result    = $Result
        Detail    = $Detail
    } | Export-Csv -Path $LogPath -Append -NoTypeInformation
}

# ---- Mode 1: create users from CSV as STAGED ----
if ($CsvPath) {
    $hires = Import-Csv -Path $CsvPath
    Write-Host "Provisioning $($hires.Count) users from $CsvPath as STAGED..." -ForegroundColor Cyan

    foreach ($h in $hires) {
        $login = $h.email.ToLower()

        # Idempotency: skip if the user already exists
        $existing = Invoke-OktaApi -Method GET -Uri "$baseUrl/users?q=$login&limit=1"
        if ($existing -and $existing[0].profile.login -eq $login) {
            Write-Log -Login $login -Action "create" -Result "skipped" -Detail "already exists ($($existing[0].status))"
            Write-Host "  SKIP  $login (exists)" -ForegroundColor Yellow
            continue
        }

        $body = @{
            profile = @{
                firstName         = $h.firstName
                lastName          = $h.lastName
                email             = $login
                login             = $login
                department        = $h.department
                title             = $h.title
                manager           = $h.manager
                employeeStartDate = $h.startDate
            }
        }

        if ($PSCmdlet.ShouldProcess($login, "Create STAGED Okta user")) {
            # activate=false creates the user in STAGED status: provisioned, no live access
            $user = Invoke-OktaApi -Method POST -Uri "$baseUrl/users?activate=false" -Body $body
            Write-Log -Login $login -Action "create" -Result "success" -Detail "id=$($user.id) status=$($user.status)"
            Write-Host "  OK    $login staged" -ForegroundColor Green
        }
    }
}

# ---- Mode 2: activate users whose start date is today ----
if ($ActivateDueToday) {
    $today = Get-Date -Format "yyyy-MM-dd"
    Write-Host "Activating STAGED users with employeeStartDate = $today..." -ForegroundColor Cyan

    $staged = Invoke-OktaApi -Method GET -Uri "$baseUrl/users?filter=status eq `"STAGED`"&limit=200"
    $due = $staged | Where-Object { $_.profile.employeeStartDate -eq $today }

    if (-not $due) { Write-Host "  No users due for activation today."; return }

    foreach ($u in $due) {
        if ($PSCmdlet.ShouldProcess($u.profile.login, "Activate user")) {
            Invoke-OktaApi -Method POST -Uri "$baseUrl/users/$($u.id)/lifecycle/activate?sendEmail=true" | Out-Null
            Write-Log -Login $u.profile.login -Action "activate" -Result "success" -Detail "start date reached"
            Write-Host "  OK    $($u.profile.login) activated" -ForegroundColor Green
        }
    }
}

Write-Host "Done. Log: $LogPath"

<#
.SYNOPSIS
    Creates and activates Okta group rules from a JSON definition file (mover automation).

.DESCRIPTION
    Reads config/group-rules.json, resolves group names to IDs, creates each rule
    via the Group Rules API, and activates it. Idempotent: existing rules with the
    same name are skipped. Use -CreateMissingGroups to auto-create target groups.

    Part of the okta-lifecycle-management lab by Abner Pena.

.EXAMPLE
    ./apply-group-rules.ps1 -RulesPath ./config/group-rules.json -OktaDomain "dev-12345678.okta.com" -CreateMissingGroups
#>

[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$RulesPath,
    [Parameter(Mandatory)][string]$OktaDomain,
    [switch]$CreateMissingGroups
)

$ErrorActionPreference = "Stop"
if (-not $env:OKTA_API_TOKEN) { throw "OKTA_API_TOKEN environment variable not set. See SETUP.md." }

$baseUrl = "https://$OktaDomain/api/v1"
$headers = @{
    "Authorization" = "SSWS $($env:OKTA_API_TOKEN)"
    "Accept"        = "application/json"
    "Content-Type"  = "application/json"
}

function Invoke-OktaApi {
    param([string]$Method, [string]$Uri, [object]$Body)
    Start-Sleep -Milliseconds 500
    $params = @{ Method = $Method; Uri = $Uri; Headers = $headers }
    if ($Body) { $params.Body = ($Body | ConvertTo-Json -Depth 8) }
    return Invoke-RestMethod @params
}

function Get-OrCreateGroup {
    param([string]$Name)
    $match = Invoke-OktaApi -Method GET -Uri "$baseUrl/groups?q=$Name&limit=10" |
        Where-Object { $_.profile.name -eq $Name } | Select-Object -First 1
    if ($match) { return $match.id }
    if (-not $CreateMissingGroups) { throw "Group '$Name' not found. Create it or pass -CreateMissingGroups." }
    Write-Host "  Creating group $Name" -ForegroundColor Cyan
    $g = Invoke-OktaApi -Method POST -Uri "$baseUrl/groups" -Body @{
        profile = @{ name = $Name; description = "Managed by group rule (lifecycle lab)" }
    }
    return $g.id
}

$rules = (Get-Content -Path $RulesPath -Raw | ConvertFrom-Json).rules
$existingRules = Invoke-OktaApi -Method GET -Uri "$baseUrl/groups/rules?limit=200"

foreach ($r in $rules) {
    if ($existingRules | Where-Object { $_.name -eq $r.name }) {
        Write-Host "SKIP  rule '$($r.name)' already exists" -ForegroundColor Yellow
        continue
    }

    $groupIds = @($r.assignGroups | ForEach-Object { Get-OrCreateGroup -Name $_ })

    $body = @{
        type       = "group_rule"
        name       = $r.name
        conditions = @{
            expression = @{
                type  = "urn:okta:expression:1.0"
                value = $r.expression
            }
        }
        actions    = @{
            assignUserToGroups = @{ groupIds = $groupIds }
        }
    }

    if ($PSCmdlet.ShouldProcess($r.name, "Create and activate group rule")) {
        $created = Invoke-OktaApi -Method POST -Uri "$baseUrl/groups/rules" -Body $body
        Invoke-OktaApi -Method POST -Uri "$baseUrl/groups/rules/$($created.id)/lifecycle/activate" | Out-Null
        Write-Host "OK    rule '$($r.name)' created and activated -> $($r.assignGroups -join ', ')" -ForegroundColor Green
    }
}

Write-Host "Done."

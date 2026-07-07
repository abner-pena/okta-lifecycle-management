# Setup: Okta Lifecycle Management Lab

## 1. Okta Developer Tenant

1. Sign up free at https://developer.okta.com/signup/
2. Note your Okta domain, format: `dev-XXXXXXXX.okta.com`
3. This lab uses the Admin Console (Classic Engine and Identity Engine both work; instructions assume Identity Engine)

## 2. API Authentication

Option A, quick (API token):

1. Admin Console > Security > API > Tokens > Create Token
2. Name it `lifecycle-lab`, copy the value once, store it securely
3. Set it in your shell before running any script:

```powershell
$env:OKTA_API_TOKEN = "00abc...xyz"
```

Option B, production pattern (OAuth 2.0 service app):

1. Applications > Create App Integration > API Services
2. Grant scopes: `okta.users.manage`, `okta.groups.manage`, `okta.apps.manage`
3. Use client credentials flow; the scripts accept a bearer token via the same `OKTA_API_TOKEN` variable

Use Option B for anything beyond a lab. API tokens inherit the full permissions of the admin who created them, which violates least privilege.

## 3. PowerShell

- PowerShell 7+ required (`pwsh --version`)
- No external modules needed; scripts use `Invoke-RestMethod` directly

## 4. Test Groups

Create these groups before applying group rules (Directory > Groups > Add group):

- `grp-eng-all`
- `grp-sales-all`
- `grp-it-admins`

Or let `apply-group-rules.ps1` create them with `-CreateMissingGroups`.

## 5. Custom Profile Attributes

Directory > Profile Editor > User (default) > Add Attribute:

| Attribute | Type | Variable name |
|---|---|---|
| Employee Start Date | string | employeeStartDate |

`department`, `title`, and `manager` already exist in the default schema.

## 6. SCIM Test App

1. Applications > Browse App Catalog > search "SCIM 2.0 Test App (Header Auth)"
2. You need a SCIM endpoint to receive pushes. Free options:
   - Okta's SCIM test server examples at https://github.com/oktadev (run locally)
   - A Runscope bucket to inspect raw SCIM requests
3. Enter the SCIM base URL and auth header under Provisioning > Integration

## 7. Rate Limits

Developer tenants have low API rate limits. The scripts throttle to 2 requests/second and honor `X-Rate-Limit-Reset` headers on 429 responses. Do not remove the throttling for bulk runs.

## Cost

Everything in this lab runs on the free Okta developer tier. $0.

# Okta Lifecycle Management Lab

End-to-end identity lifecycle automation in Okta: user provisioning, SCIM-based app provisioning, group rules for dynamic access, and automated deprovisioning. Built to mirror the joiner-mover-leaver (JML) process an IAM engineer runs in production.

**Author:** Abner Peña, IAM & Cloud Security Engineer
**Focus:** Identity lifecycle, SCIM, provisioning automation, least-privilege group management

---

## Overview

Every account that exists longer than it should is attack surface. This lab builds the full lifecycle pipeline in an Okta tenant:

1. **Joiner:** bulk user provisioning from a CSV feed (simulating an HR source) via the Okta Users API
2. **Mover:** attribute-driven group rules that re-map access automatically when department or title changes
3. **Leaver:** scheduled deprovisioning that suspends, then deactivates, then reports on stale and terminated accounts
4. **App provisioning:** SCIM 2.0 pushed from Okta to a downstream app with attribute mappings

Everything is automated with PowerShell against the Okta API. No manual console clicking for anything that runs more than once.

## Why This Matters

Manual lifecycle management fails at scale. In production environments I have automated 1,000+ user accounts; the same failure modes show up everywhere: orphaned accounts after termination, over-provisioned movers who keep old access, and inconsistent attributes that break downstream SSO. This lab demonstrates the controls that close those gaps.

## Prerequisites

See [SETUP.md](SETUP.md) for full environment setup. Short version:

- Okta Developer tenant (free at developer.okta.com)
- API token with User and Group management scopes (or an OAuth 2.0 service app with `okta.users.manage`, `okta.groups.manage`)
- PowerShell 7+
- A SCIM-capable test app (this lab uses the Okta SCIM test app; Runscope/BambooHR sandbox also works)

## Lab Architecture

```
HR CSV feed ──► provision-users.ps1 ──► Okta Universal Directory
                                              │
                              group rules (attribute-driven)
                                              │
                              ┌───────────────┼───────────────┐
                              ▼               ▼               ▼
                        Sales groups     Eng groups      IT-Admins
                              │               │               │
                              └──────── SCIM 2.0 push ────────┘
                                              │
                                              ▼
                                       Downstream app
                                              │
                     deprovision-users.ps1 (scheduled): suspend ► deactivate ► report
```

## Step-by-Step Walkthrough

### Part 1: Bulk User Provisioning (Joiner)

1. Prepare the HR feed. `sample-data/new-hires.csv` contains 10 test users with firstName, lastName, email, department, title, manager, startDate.
2. Run the provisioning script:

```powershell
./scripts/provision-users.ps1 -CsvPath ./sample-data/new-hires.csv -OktaDomain "dev-XXXX.okta.com"
```

3. The script creates each user in STAGED status (no activation email until start date), sets custom profile attributes (department, title, employeeStartDate), and logs every API response to `provisioning-log.csv`.
4. Verify in Admin Console: Directory > People. All 10 users show STAGED with correct attributes.
5. Activate users whose start date is today:

```powershell
./scripts/provision-users.ps1 -ActivateDueToday -OktaDomain "dev-XXXX.okta.com"
```

**Key decision:** users are created STAGED, not ACTIVE. Pre-provisioning before day one without granting live access is standard JML hygiene.

### Part 2: Group Rules (Mover)

1. Import the group rules from `config/group-rules.json` using:

```powershell
./scripts/apply-group-rules.ps1 -RulesPath ./config/group-rules.json -OktaDomain "dev-XXXX.okta.com"
```

2. The rules assign groups from profile attributes:
   - `user.department == "Engineering"` → grp-eng-all
   - `user.department == "Sales"` → grp-sales-all
   - `user.title contains "Admin" AND user.department == "IT"` → grp-it-admins
3. Test the mover flow: change a test user's department from Sales to Engineering in Universal Directory. Within a minute, Okta removes grp-sales-all and adds grp-eng-all automatically. No ticket, no manual step, no leftover access.
4. Check System Log (Reports > System Log) for `group.user_membership.add` and `group.user_membership.remove` events to confirm rule-driven changes are audited.

**Key decision:** access is never assigned to individuals directly. Groups are the only assignment unit, and group membership is rule-driven. That makes access reviews and offboarding deterministic.

### Part 3: SCIM Provisioning to a Downstream App

1. In Admin Console: Applications > Browse App Catalog > add the SCIM 2.0 Test App (Header Auth).
2. Configure the SCIM connection with the base URL and auth header from your SCIM test service.
3. Enable To App provisioning: Create Users, Update User Attributes, Deactivate Users.
4. Map attributes using `config/scim-attribute-mappings.json` as the reference: Okta `user.email` → SCIM `userName`, `user.department` → `urn:ietf:params:scim:schemas:extension:enterprise:2.0:User:department`, etc.
5. Assign grp-eng-all to the app. Okta pushes every member via SCIM POST /Users.
6. Test the full chain: change a user's department → group rule fires → app assignment added or removed → SCIM provisions or deprovisions the downstream account. This is the whole point: one attribute change in the directory correctly re-provisions every connected system.

### Part 4: Automated Deprovisioning (Leaver)

1. Run the deprovisioning script in report-only mode first:

```powershell
./scripts/deprovision-users.ps1 -TerminationsCsv ./sample-data/terminations.csv -OktaDomain "dev-XXXX.okta.com" -WhatIf
```

2. Review `deprovisioning-report.csv`: what would be suspended, what would be deactivated, which app assignments get removed.
3. Run live. The script follows a two-stage pattern:
   - Day 0 (termination date): SUSPEND the user. Sessions are killed, credentials stop working, but the account is recoverable if HR made an error.
   - Day 7: DEACTIVATE. SCIM pushes deactivation to all assigned apps, group memberships are removed, account is fully offboarded.
4. The script also runs a stale-account sweep: any ACTIVE user with no login in 90 days gets flagged in the report for review.
5. Full detail in [runbooks/leaver-runbook.md](runbooks/leaver-runbook.md).

**Key decision:** suspend-then-deactivate with a 7-day gap. Immediate hard deactivation looks decisive but causes real incidents when a termination record is wrong. Suspension gets the same security result (no access) while staying reversible.

## Key Takeaways

- Lifecycle automation is a security control, not an IT convenience. Orphaned accounts and stale access are consistently among the top findings in real breach post-mortems.
- Attribute-driven group rules turn the directory into the single source of truth. If the HR attribute is right, access is right.
- SCIM closes the loop: directory changes propagate to every connected app without per-app scripts.
- Report-only mode and staged deprovisioning are what make automation safe enough to actually run in production.

## Technologies Used

Okta Universal Directory, Okta Users/Groups/Apps APIs, SCIM 2.0, Okta Group Rules, Okta Expression Language, PowerShell 7, CSV-driven automation, Okta System Log

## Repo Contents

| Path | Purpose |
|---|---|
| `scripts/provision-users.ps1` | Bulk joiner provisioning from CSV, staged activation |
| `scripts/deprovision-users.ps1` | Two-stage leaver automation plus stale-account sweep |
| `scripts/apply-group-rules.ps1` | Creates and activates group rules from JSON config |
| `config/group-rules.json` | Attribute-driven group rule definitions |
| `config/scim-attribute-mappings.json` | Okta-to-SCIM attribute mapping reference |
| `sample-data/new-hires.csv` | Test HR feed for provisioning |
| `sample-data/terminations.csv` | Test termination feed for deprovisioning |
| `runbooks/leaver-runbook.md` | Step-by-step offboarding runbook with rollback |
| `SETUP.md` | Tenant and API token setup |

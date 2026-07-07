# Leaver Runbook: Identity Offboarding

Operational runbook for offboarding a user from Okta and all connected apps. Pairs with `scripts/deprovision-users.ps1`. Written for repeatable, auditable execution: any IAM engineer on the team should be able to run this cold.

## Triggers

- HR termination record lands in the terminations feed (automated path)
- Emergency offboarding request from Security or HR (manual path, skip straight to Stage 1 plus session kill)

## Stage 0: Pre-checks (before termination date)

1. Confirm the identity: match the HR record to exactly one Okta user by login. If zero or multiple matches, stop and escalate to HR. Never guess.
2. Check for privileged access: is the user in `grp-it-admins` or any app admin role? If yes, notify Security before the termination date so privileged credentials (shared secrets, API tokens the user created) can be rotated.
3. Check ownership: does the user own groups, app instances, or scheduled workflows? Reassign ownership before deactivation, not after.

## Stage 1: Suspend (termination date, day 0)

Executed by `deprovision-users.ps1`:

1. `POST /users/{id}/lifecycle/suspend`: blocks all authentication immediately.
2. `DELETE /users/{id}/sessions`: revokes every active Okta session. Suspension alone does not terminate existing sessions, so this step is mandatory.
3. Manual follow-ups for privileged users:
   - Revoke OAuth refresh tokens: `DELETE /users/{id}/oauth2/refreshTokens` (or per-app in the console)
   - Rotate any shared credentials the user had access to
   - Check O365/Google Workspace for mailbox delegation and forwarding rules

Why suspend and not deactivate on day 0: suspension produces the same security outcome (no access, no sessions) but is fully reversible. HR data is wrong more often than anyone admits. A wrong deactivation destroys app assignments and takes hours to rebuild; a wrong suspension takes one API call to undo.

## Stage 2: Deactivate (day 7)

Executed by `deprovision-users.ps1` on its next scheduled run:

1. Record group memberships to the report (audit trail of what access existed at offboarding).
2. `POST /users/{id}/lifecycle/deactivate`:
   - SCIM-connected apps receive `active=false` and deprovision the downstream account
   - All group memberships and app assignments are removed
3. Verify SCIM propagation: spot-check the downstream app to confirm the account is disabled. SCIM pushes can fail silently; trust but verify.
4. Mailbox and file handling per data retention policy (convert to shared mailbox, transfer drive ownership to manager).

## Stage 3: Post-offboarding review (day 30)

1. Confirm the account is still DEPROVISIONED in Okta (nothing reactivated it).
2. Search System Log for any auth attempts by the deactivated login: `eventType eq "user.session.start"` filtered on the actor. Attempts against a dead account are a signal worth investigating.
3. If clear, the record can be deleted per retention policy: `DELETE /users/{id}` (only valid on deprovisioned users).

## Rollback

| Situation | Action |
|---|---|
| Wrong user suspended (HR error) | `POST /users/{id}/lifecycle/unsuspend`. Access restored in seconds, nothing lost. |
| Wrong user deactivated | `POST /users/{id}/lifecycle/activate?sendEmail=false`, then manually re-add group memberships from the report CSV, then verify SCIM re-provisioned downstream accounts. Budget 1 to 2 hours. |
| Termination rescinded during grace period | Unsuspend, remove the row from the terminations feed, note the rescission in the ticket. |

## Audit Evidence

Every run of the script produces `deprovisioning-report.csv` with timestamp, login, stage, action, and detail. Retain these reports: they are the evidence trail for SOC 2 / ISO 27001 offboarding controls (access removed within SLA of termination).

## SLAs

| Control | Target |
|---|---|
| Auth blocked after termination | Same day (Stage 1) |
| Sessions revoked | Same day (Stage 1) |
| Downstream app deprovisioning | Day 7 (Stage 2) |
| Stale account review | Every run, 90-day threshold |

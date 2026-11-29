# Standalone closed-lid design

Alpha.3 replaces the Amphetamine automation bridge with VibesomniaPowerGuard.
Normal sessions still use native idle/display assertions; they alone do not
suppress lid-close sleep. Closed-lid mode uses macOS's `pmset -a disablesleep`
system-wide override, not the deprecated PreventSystemSleep assertion.

## Consent and scope

Each closed-lid start requests administrator authorization through macOS. The
bundled helper is ad-hoc signed for local development. Production signing,
notarization, OS compatibility, and Mac App Store eligibility remain separate
release work. No persistent daemon, privileged login item, sudoers change,
network listener, script execution, or remote-input service is installed.

The helper accepts only `--check`, a validated launch/worker request, and explicit
recovery. It invokes only `/usr/bin/pmset` with fixed arguments. User add-ons run
under a separate unprivileged runner and cannot supply commands to this worker.

## Acquisition

1. Refuse acquisition if system sleep is already disabled or another guard's
   state directory exists. Never "adopt" an unknown override.
2. Validate the requesting UID, PID, and process start identity.
3. Exclusively create a root-owned lock/state directory in `/private/var/run`.
4. Validate a small regular, single-link, non-symlink lease file owned by that UID.
   Its path is derived from the UID's account home and a validated UUID.
5. Persist a recovery record before changing power state.
6. Set and verify `SleepDisabled=1`; confirm readiness to the app.
7. The detached worker monitors process identity and a monotonically increasing
   heartbeat sequence. Replayed data cannot extend the eight-second lease.

The worker's runtime is tied to the session. Opening/reclosing the lid does not
end the session; display sleep is independently controlled by native assertions.
While active, system sleep requests are suppressed, not just idle sleep.

## Live status and mode switching (alpha.6)

The dashboard switch reflects verified protection, not the saved new-session
preference. The app reads the helper's unprivileged `--check` before renewing
its lease and requires the matching active, live worker. The worker independently
checks the macOS flag once per second. If the flag becomes zero, it relinquishes
ownership without reapplying the setting; the app ends the session and reports
lost protection. A failed state read also stops claiming protection and ends the
session. Checks are periodic observations, not proof of remote connectivity.

Enabling the switch starts a session or adds protection to the current native
session after authorization. Disabling it stops only the guard and retains native
assertions. The timer's original deadline, app condition and display policy are
preserved. Stale asynchronous checks cannot renew a stopped lease or overwrite a
newer session transition. CLI status exposes `closedLidActive` and the optional
`closedLidVerifiedAt`; older snapshots without these fields remain unverified.

## Restoration

Stop writes an explicit lease stop request. The worker also restores on app PID
exit/reuse, missing/frozen heartbeat, and handled termination signals. It sets
and verifies `SleepDisabled=0` before deleting its known state file and empty
lock directory. If restoration fails, it retains recovery evidence. It does not
recursively delete directories or restore unrelated profile settings.

If the worker itself is forcibly killed, automatic restoration cannot be
promised. The app offers explicit authorized recovery only for its root-owned
record and refuses recovery while the recorded worker still exists. Reboot clears
`/var/run`; OS behavior after abrupt power loss/reboot is a hardware acceptance
item, not a proven cleanup guarantee. Avoid concurrent power-manager sessions:
macOS's global flag cannot distinguish another tool writing the same value while
Vibesomnia owns it.

## Start refusals and unowned overrides (issue #3)

macOS stores `SleepDisabled` with its system power settings and applies it again
at startup, while `/private/var/run` (and the guard record in it) is cleared at
boot. A closed-lid session cut off by a restart, crash or power loss can
therefore leave `SleepDisabled=1` with no Vibesomnia record, which looks the same
as an override set by another utility or by hand.

Before acquiring, the app writes a user-owned marker
(`lid-session.json` in its Control directory) holding the session nonce and the
boot session UUID (`kern.bootsessionuuid`). The marker is written only after the
app has verified normal state, and removed once a stop is confirmed with normal
sleep and no guard state. A refused start is classified from read-only evidence:

- Guard lock with this user's record and no live worker: use Recover session.
- Guard lock with a live worker: another Vibesomnia session or app copy is active.
- Guard lock owned by another user, or a lock without a readable record.
- `SleepDisabled=1`, no lock, and a marker from an earlier boot: most likely left
  over from Vibesomnia's interrupted session.
- `SleepDisabled=1` and no such evidence: owner unknown (another utility, a manual
  `pmset` setting, or an interrupted session from a build without the marker).

Other running copies of Vibesomnia are mentioned as context only; their presence
does not establish that they own the override. In every case Vibesomnia leaves
the flag unchanged: no adoption, automatic reset or interference with another
power utility. Messages for unowned flags name the manual step (open the lid, run
`sudo pmset -a disablesleep 0`). An in-app, consented reset for the
interrupted-session case is a separate decision.

Limits: a marker can outlive a session that ended without a confirmed stop (for
example a force-quit app whose worker restored sleep). If another tool later sets
the flag and the Mac restarts, the message would point at Vibesomnia; the wording
says "most likely" for this reason. Starting any new session from normal state
replaces the marker.

## Evidence

Local elevated tests: successful activation, normal stop and state cleanup, and
restoration after simulated app exit, and frozen-app heartbeat expiry in about
8.4 seconds, with Amphetamine's session ended. Native
assertions, script runner, lease expiry/replay policy, and control validation have
automated checks. Physical lid/charger behavior, external remote reconnection,
rare root-worker failure recovery, and cross-version behavior need manual tests.

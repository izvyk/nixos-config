# Before merging: Hermes' note in Telegram alerts

For the agent that checks this branch on tortila before the owner merges it
(see CLAUDE.md). When the checks pass, drop this file's commit (it is a commit
of its own) and force-push the branch, so that it doesn't reach master.

## What changes

Only `monitoring.nix`. After `alert@` has sent an alert, it waits a minute,
runs a one-shot Hermes in the box that sees the host's journal, and edits the
answer into the same Telegram message. The bot token stays on the host. If any
step after the alert fails, the message stays as it was.

## Rules

- **Don't push to master, and don't merge.** tortila deploys within 5
  minutes what the owner signed or merged (auto-deploy.nix); the merge is his.
- The repo is public. No journal lines, alert texts, chat ids, tokens,
  addresses or names in the PR, commits or comments. Report results as
  pass/fail with the exit code.
- Never print the token file or run the alert scripts with `bash -x`.

## Already tested, in the box

- The `alert@` unit builds, which includes shellcheck on both scripts.
- The built scripts, with stubs for `curl` and `systemd-run` but the real
  Hermes and journal: alert, note, edit; repeats stay quiet; Hermes failing or
  answering nothing leaves the alert alone; a failed send leaves no stamp;
  an overlong note is cut to fit.
- Hermes started with an empty environment through `bash -lc`: only the answer
  on stdout, the session id on stderr, errors on stdout with exit code 1.

Not tested, because it needs root on the host: `systemd-run -M` into this box,
and Telegram's real answers. That is what the checks below are for.

## Checks, on tortila, in bash, from a checkout of this branch

Stop at the first one that fails.

### 1. The host can run a command in the box

```bash
box=$(grep -oP 'systemd-run -M \K\S+' hosts/tortila/monitoring.nix)
in_box() {
  doas systemd-run -M "$box" --uid=hermes --pipe --wait --quiet \
    --working-directory=/var/lib/hermes -p RuntimeMaxSec=10min \
    /run/current-system/sw/bin/bash -lc "$1"
}
echo ping | in_box 'cat; id -un; echo "$HERMES_HOME"; echo err >&2' 2>/dev/null
in_box 'exit 3'; echo "exit code $?"
```

Expect `ping`, `hermes`, `/var/lib/hermes/.hermes`, no `err`, then
`exit code 3`. The exit code matters: Hermes prints its errors as if they were
answers, and only the code tells them apart.

If this can't work with the box's private users or no-new-privileges, stop and
tell the owner. Don't loosen the box for it.

### 2. Hermes answers, with the skill

```bash
echo 'Reply with the word ok.' | in_box 'exec hermes chat -Q --source tool -t terminal -s homelab-alert-triage --run-budget 300 --query-file -' 2>/dev/null
echo "exit code $?"
```

Expect a short answer and `exit code 0`. The skill `homelab-alert-triage` lives
in the box's state, not in this repo. If it is missing, Hermes exits 1 with
`unknown_skill`, and no alert would ever get a note.

### 3. Telegram: send and edit

```bash
unit=$(nix build --no-link --print-out-paths \
  '.#nixosConfigurations.tortila.config.systemd.units."alert@.service".unit')
script=$(sed -n 's/^ExecStart=\([^ ]*\).*/\1/p' "$unit/alert@.service")
alert=$(grep -o '/nix/store/[^ ]*/bin/tortila-alert' "$script" | head -1)
id=$(doas "$alert" "edit test"); echo "$id"
doas "$alert" --edit "$id" "edit test, edited"
```

Expect the same number twice. Ask the owner whether there is one message and it
says "edited".

### 4. All of it

```bash
doas systemd-run --unit=alert-test false      # the deployed alert@ reports this one
sleep 15
doas rm /var/lib/alert/alert-test.service     # or the next line stays quiet
time doas "$script" alert-test.service; echo "exit code $?"   # this branch; 1.5 to 6 minutes
```

Expect exit code 0, and a second message that arrives at once and gets a
`🔎` note in Russian later. Clean up:

```bash
doas rm -f /var/lib/alert/alert-test.service
doas systemctl reset-failed alert-test.service
```

## Review by eye

- In `alert@`, `touch "$stamp"` comes before the triage. Otherwise a triage that
  is cut off would repeat the alert.
- Nothing after the stamp can fail the unit, except `TimeoutStartSec`.
- The prompt has the unit's name and the time in it, no log lines.
- smartd's script still prints nothing: smartd logs any output as unexpected.

## Known limits, accepted

- The same unit failing again while its triage runs doesn't alert.
- A reboot during the triage loses the note, not the alert.
- A log line written by a stranger could talk Hermes into a wrong verdict. The
  alert above the note stays, cut to 2600 bytes if it is longer.
- Every alert that is sent costs one model run on the box's subscription.
- smartd and firmware messages don't go through `alert@` and get no note.

## After the deploy

At the next real alert, read `journalctl -u 'alert@*'`: a triage that worked
leaves Hermes' session id there, one that failed leaves the error of
`systemd-run`, or nothing but the missing note if Hermes itself failed.

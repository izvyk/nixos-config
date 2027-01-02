# NixOS config: buratino (laptop) and tortila (home server)

This repo is public. No secrets, no personal data of others, no tokens in
code, comments, commit messages or branch names. Secrets are agenix files
(`secrets/*.age`, recipients in `secrets/secrets.nix`); only the hosts can
decrypt them.

## How a change goes live

tortila deploys the tip of `master` by itself within 5 minutes
(`hosts/tortila/auto-deploy.nix`), but only if Philipp approved it: a commit
signed with his FIDO key, or a pull request he merged on GitHub. Nothing else
is deployed, so don't push to `master` and don't try to get around this.

If you are an agent working on a branch:

1. Start from a fresh `origin/master`, one topic per branch
   (`agent/<topic>`), no unrelated clean-ups. Push the branch to the fork of
   the agents' own GitHub account, `ne-tak-li/nixos-config` (remote `fork`).
   That account has no rights in this repo, and must not get any.
2. Before pushing, build what you changed:
   `nix build --no-link .#nixosConfigurations.tortila.config.system.build.toplevel`
   (or `buratino`). If that can't be done, say so.
3. Open a pull request:
   `gh pr create --repo izvyk/nixos-config --base master --head ne-tak-li:agent/<topic>`.
   Put into it and into your reply, in a few plain sentences: what changes,
   what could break, what you did not check. Philipp often decides from this
   text alone, on a phone. Name changes to SSH, network, firewall, Tailscale,
   secrets, auto-deploy or the agent boxes first.
4. He merges with "Create a merge commit". Squash and rebase merges are
   refused by tortila.

To undo something, commit a revert: tortila refuses a tip older than what it
runs. buratino is updated by hand with `upd`, which accepts only a tip signed
with the FIDO key.

## The casting bot

`github.com/izvyk/telegram-acting-filter-bot`, an input of this flake. A new
version reaches tortila by `nix flake update casting-filter` here, a change to
`flake.lock` only. Put the bot's old and new commit into the description: the
lock file doesn't show what comes with it.

## Style

- Comments say why, including what was tried and didn't work. Keep them true
  when you change the code next to them.
- No clean-up hacks (one-off migrations, scripts that delete stale files):
  say what to remove by hand instead.
- Commit subjects: `tortila: …`, `buratino: …`.

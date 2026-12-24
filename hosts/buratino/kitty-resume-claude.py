# Runs before the kitty service starts, on the state kitty saved at logout
# (restore_session_after_logout). kitty restores windows with a shell in each;
# this adds `claude --resume` where Claude Code was running. Its hooks
# (settings.json, chezmoi) keep the hook input of each running session in
# RECORDS, in <kitty pid>-<window id>.json; the saved state has both numbers.
# The format is kitty's own and undocumented. If it changes, nothing matches or
# this fails, and kitty restores plain shells.
import json
import os
import re
import shlex
from pathlib import Path

from kitty.logout_session import SESSION_FILE, snapshots_dir

RECORDS = Path.home() / '.local/state/claude-kitty'
LAUNCH = re.compile(r"""^launch 'kitty-unserialize-data=\{"id": (\d+)\}'""", re.M)


def resume_commands() -> dict[tuple[str, str], str]:
    """(kitty pid, window id) -> fish code. Newest record first: a session is
    resumed in one window only."""
    ans, seen = {}, set()
    for f in sorted(RECORDS.glob('*-*.json'), key=lambda f: -f.stat().st_mtime):
        try:
            d = json.loads(f.read_text())
            sid, cwd, transcript = d['session_id'], d['cwd'], d['transcript_path']
        except (ValueError, KeyError, TypeError):
            continue
        # No transcript: nothing was said yet, so there is nothing to resume.
        if sid in seen or not os.path.exists(transcript):
            continue
        seen.add(sid)
        pid, window = f.stem.split('-')
        # At the first prompt, not at once: kitty runs this before config.fish
        # (umask, PATH) and direnv. When claude exits or fails, its shell is there.
        ans[pid, window] = (
            'function __claude_resume --on-event fish_prompt; functions --erase __claude_resume; '
            f'cd {shlex.quote(cwd)}; and claude --resume {shlex.quote(sid)}; end'
        )
    return ans


def edit(session: str, pid: str, commands: dict[tuple[str, str], str]) -> str:
    def launch(m: re.Match[str]) -> str:
        if cmd := commands.get((pid, m[1])):
            data = json.dumps({'id': int(m[1]), 'cmd_at_shell_startup': cmd})
            return 'launch ' + shlex.quote('kitty-unserialize-data=' + data)
        return m[0]

    return LAUNCH.sub(launch, session)


def main() -> None:
    commands = resume_commands()
    for f in Path(snapshots_dir()).glob('*/' + SESSION_FILE):
        old = f.read_text()
        # The directory is <pid>, or <pid>.claimed-by-<pid> after a failed start.
        new = edit(old, f.parent.name.partition('.')[0], commands)
        if new != old:
            tmp = f.with_suffix('.new')
            tmp.touch(0o600)
            tmp.write_text(new)
            tmp.replace(f)
    # Used up, or left by a kitty that is gone.
    for f in RECORDS.glob('*-*.json'):
        if not os.path.exists('/proc/' + f.stem.split('-')[0]):
            f.unlink()


main()

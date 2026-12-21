# Installing the skills

## Claude Code

Install as a plugin (updates with `/plugin update`):

```text
/plugin marketplace add datsabk/sre-agent-skills
/plugin install sre-agent-skills@sre-agent-skills
```

Or link the skills into `~/.claude/skills` with `install.sh` (below).

## Other Agent Skills clients

Clone the repository and run `install.sh`:

```bash
git clone https://github.com/datsabk/sre-agent-skills.git
cd sre-agent-skills
./install.sh --list                     # what is available
./install.sh --all                      # every skill, linked into ~/.agents/skills and ~/.claude/skills
./install.sh --skill k8s-oom-forensics  # just one
```

`~/.agents/skills` is the cross-client directory from the Agent Skills
[client implementation guide](https://agentskills.io); clients that follow it (see the
[client showcase](https://agentskills.io)) find the skills there. If your client reads a different
directory, link or copy `skills/<name>` into it.

| Option | Effect |
|---|---|
| `--target agents` / `claude` / `both` | Which directories to install into (default: both) |
| `--scope project --project-dir DIR` | Install into `DIR/.agents/skills` and `DIR/.claude/skills` for one project |
| `--copy` | Copy instead of symlinking (copies do not update on `git pull`) |
| `--force` | Replace an existing directory with the same name |
| `--uninstall` | Remove only what `install.sh` installed (symlinks into this repo, or marked copies) |

Symlinked installs update when you `git pull`.

## Requirements

- bash 3.2 or newer (the macOS default works), on macOS or Linux (WSL on Windows)
- jq 1.6 or newer
- kubectl configured for the cluster; a read-only context is recommended ([safety model](safety-model.md))
- optional: metrics-server in the cluster for memory usage data

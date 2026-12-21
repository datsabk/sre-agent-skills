# Opt-in Claude Code hook: deny mutating kubectl

`deny-mutating-kubectl.sh` is a Claude Code `PreToolUse` hook. It blocks Bash tool
calls that would change cluster state: `kubectl apply/create/delete/patch/edit/scale/exec/...`,
`kubectl rollout restart/undo`, and `helm install/upgrade/uninstall/rollback`. The agent is
told to propose the command to you as a `# HUMAN-RUN` block instead.

The hook is **not** enabled by the plugin. It applies to every Bash tool call in every
session, so enable it only if you want that everywhere (or in a project's settings).

## Enable

Add this to `~/.claude/settings.json` (all projects) or `.claude/settings.json` (one project),
using the absolute path of your clone:

```json
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          { "type": "command", "command": "/path/to/sre-agent-skills/extras/claude-code-hook/deny-mutating-kubectl.sh" }
        ]
      }
    ]
  }
}
```

Requires `jq`. Without `jq` the hook reports that it is inactive and allows the call.

## Limits

The hook matches command text, so it cannot stop every possible mutation (for example, a
script that calls kubectl internally). Pair it with the read-only credentials described in
[docs/safety-model.md](../../docs/safety-model.md), which are the layer that cannot be talked around.

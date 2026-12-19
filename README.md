# GupPy-PRISM

A starter repository for building Python software with AI coding agents.
Separate sessions propose plans, implement the chosen plan, and review the
result. Every commit must pass the tests and security gates.

PRISM means **Programmable Repository Intelligence and Security Mesh**.

## Quick start

Use a regular account on Ubuntu 26.04 x86_64 with Claude Code or Codex installed
and signed in. Install the system packages once:

```sh
sudo apt-get update
sudo apt-get install -y git make python3 nodejs npm curl ca-certificates ripgrep strace bubblewrap openssh-client
```

Clone into a folder named for your project and open your coding agent:

```sh
git clone https://github.com/justinbodnar/GupPy-PRISM.git my-project
cd my-project
claude
```

Use `codex` instead of `claude` if that is your installed agent. Tell it:

> Run INSTALL.md.

Answer its questions. It installs the pinned development tools, configures the
project, and checks the result. Hosting, signing keys and a roadmap are optional.
Local projects need no GitHub account or external Git remote.

When installation finishes, exit the agent and start `claude` or `codex` again
in the same folder. Tell it:

> Read ORCHESTRATOR.md and do X.

Describe your task in place of X. Request autonomous execution explicitly when
you want it; otherwise you approve the plan before implementation.

The complete guided setup is in [INSTALL.md](INSTALL.md); agent rules are in
[AGENTS.md](AGENTS.md).

## License

License: MIT. See [`LICENSE`](LICENSE).

Created by Justin Bodnar.

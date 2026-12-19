# GupPy-PRISM

A starter repository for building Python software with AI coding agents.
Separate sessions propose plans, implement the chosen plan, and review the
result. Every commit must pass the tests and security gates.

PRISM means **Programmable Repository Intelligence and Security Mesh**.

## Quick start

Use a regular account on Ubuntu 26.04 x86_64 with Claude Code or Codex installed
and signed in. Install the system packages:

```sh
sudo apt-get update &&
sudo apt-get install -y \
  git make python3 nodejs npm curl ca-certificates ripgrep strace bubblewrap openssh-client \
  coreutils util-linux findutils diffutils procps tar gzip sed grep mawk bash dash
```

Clone into a folder named for your project and open your coding agent:

```sh
git clone https://github.com/justinbodnar/GupPy-PRISM.git my-project
cd my-project
claude
```

Use `codex` instead of `claude` if that is your installed agent. Tell it:

> Run INSTALL.md.

Answer its questions. It installs the pinned development tools and project
dependencies, configures the project, and checks the result. Hosting, signing keys
and a roadmap are optional.
Local projects need no GitHub account or external Git remote.

When installation finishes, exit the agent and start `claude` or `codex` again
in the same folder. Tell it:

> Read ORCHESTRATOR.md and do X.

Describe your task in place of X. Request autonomous execution explicitly when
you want it; otherwise you approve the plan before implementation.

The complete guided setup is in [INSTALL.md](INSTALL.md); agent rules are in
[AGENTS.md](AGENTS.md).

## Why GupPy?

![PRISM development workflow](docs/PRISM-Workflow.png)

Give your next Python project an AI development team. GupPy coordinates independent planners, a developer and a separate reviewer, backed by automated tests and enforceable project rules. Make one change at a time or request an autonomous roadmap run, with usage limits and recorded results.

### How it works

You describe a change. The orchestrator asks multiple independent AI sessions to plan it, compares their proposals, and selects or combines an approach. After approval, a fresh developer session implements the plan within its approved scope.

Automated gates and a separate AI reviewer check the result, sending blocking problems back for fixes within set limits. You receive the changes and supporting evidence. Recorded plan scores help choose planners, models and effort for future tasks.

### Automated checks

Every commit runs:

- Secret scanning
- Repository structure checks
- Markdown linting
- README, architecture decision and ledger integrity checks
- Code formatting and linting
- Module boundary enforcement
- Strict type checking
- Tests with an enforced coverage floor
- Dependency vulnerability audits
- Security and architecture scans
- Browser end-to-end checks when applicable

The workflow also runs:

- Framework self-tests selected by changed files
- Full Git history secret scanning
- Deployment and health checks when configured
- CI verification for the published commit on GitHub

## License

License: MIT. See [`LICENSE`](LICENSE).

Created by Justin Bodnar.

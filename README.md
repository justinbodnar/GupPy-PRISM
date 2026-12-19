# GupPy-PRISM

![GupPy-PRISM](docs/guppy-prism-logo.png)

A template for Python projects built with AI coding agents. Every commit passes gates for secrets, structure, style, module boundaries, types, tests, dependency audit and security scanning. A runner plans, implements and reviews each change in a sandbox, and the human approves the plan and accepts the result.

This is a base repo, not a product. A project copies it once, `make init` renames the copy, and the project builds its own modules in place of the sample package. AI agents: start at [`AGENTS.md`](AGENTS.md).

## Before you start

- **Ubuntu 26.04 on x86_64,** on a host or in a container. It is the one platform every command here was measured on.
- **Root once, for the system packages:** `docs/SETUP.md` Step 1. On a host where you log in as a regular user, that is one `sudo apt-get` line. In a fresh container you are root: run the line without `sudo`, then make a regular user and switch to it.
- **A regular user for everything else.** Every step after Step 1 runs as that user, never as root, and `make doctor` fails under root.
- **An agent CLI, installed and logged in** as that user: Claude Code, Codex or OpenCode (`docs/SETUP.md` "The agent").
- **A sandbox the runner can use:** bubblewrap that can create user namespaces. A container's default settings may not allow that. `docs/SETUP.md` Step 1 gives the Docker settings that worked with the previous release, still to be verified with this one, and `make agents-check` says where you stand before anything paid runs.
- **A spending limit at your model vendor.** The runner caps every agent run, each cycle and each day (`INSTALL.md` step 8), but only the vendor's limit bounds the session you talk to.
- **A GitHub account, only for a hosted project.** A local-only project needs none.

The agent installs the pinned per-user tools (uv, gitleaks, markdownlint-cli2) with your OK, and `make doctor` checks all of the above.

## Quick start

As the regular user:

```sh
git clone <this repository's URL> <your-project>
cd <your-project>
claude
```

Name the folder for your project: letters, digits, `.`, `_` and `-`. Start your own agent in place of `claude` if you use another. Then tell it:

```text
read INSTALL.md
```

It checks the host, asks you a few questions, local-only or hosted among them, runs `make init`, and gives you the steps that are yours to run in your own terminal.

For a hosted project, you can instead click **Use this template** on GitHub, then **Create a new repository**, and clone that copy the same way. The button appears only while the maintainer has ticked **Template repository** under the repository's Settings, General.

## Learn more

| To learn | Read |
|---|---|
| How a change goes from request to commit | [`PRISM.md`](PRISM.md), [`ORCHESTRATOR.md`](ORCHESTRATOR.md) |
| What a host needs, and how to fix one | [`docs/SETUP.md`](docs/SETUP.md) |
| What each gate checks | [`docs/GATES.md`](docs/GATES.md) |
| How modules are laid out and kept apart | [`src/MODULES-README.md`](src/MODULES-README.md) |
| The runner's commands and exit codes | [`docs/AGENT-REFERENCE.md`](docs/AGENT-REFERENCE.md) |
| Renaming a copy, and taking template updates | [`docs/DOWNSTREAM.md`](docs/DOWNSTREAM.md) |
| Why each rule is there | [`docs/adr/`](docs/adr/README.md) |

![PRISM dev workflow, from the PHP project it was first built for](docs/llm-dev-workflow.png)

## Language

Python, at the version `requires-python` in `pyproject.toml` names. No framework is mandated: a project picks its own and records the choice in an ADR.

## Security Baseline

The base repo mandates the automated gates only: gitleaks for secrets, pip-audit for dependency CVEs, and bandit and semgrep for the code. A project sets its own application security standard, such as OWASP ASVS, and cites it in its ADRs.

## License

License: MIT. See [`LICENSE`](LICENSE).

Created by Justin Bodnar.

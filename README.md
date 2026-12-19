# GupPy-PRISM

A starter repository for building Python software with AI coding agents.
Separate sessions propose plans, implement the chosen plan, and review the
result. Every commit must pass the tests and security gates.

PRISM means **Programmable Repository Intelligence and Security Mesh**.

## Quick start

Use a regular account on Ubuntu 26.04 x86_64 with Claude Code or Codex installed
and signed in. Install all shared prerequisites before opening the agent:

```sh
sudo apt-get update &&
sudo apt-get install -y \
  git make python3 nodejs npm curl ca-certificates ripgrep strace bubblewrap openssh-client \
  coreutils util-linux findutils diffutils procps tar gzip sed grep mawk bash dash &&
(
  setup_tmp="$(mktemp -d)" &&
  trap 'rm -rf -- "$setup_tmp"' EXIT &&
  cd "$setup_tmp" &&

  curl -sSfLO https://github.com/gitleaks/gitleaks/releases/download/v8.30.1/gitleaks_8.30.1_linux_x64.tar.gz &&
  echo "551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb  gitleaks_8.30.1_linux_x64.tar.gz" | sha256sum -c - &&
  tar -xzf gitleaks_8.30.1_linux_x64.tar.gz gitleaks &&
  echo "88f91962aa2f93ac6ab281d553b9e125f5197bbbce38f9f2437f7299c32e5509  gitleaks" | sha256sum -c - &&

  curl -sSfLO https://github.com/astral-sh/uv/releases/download/0.13.1/uv-x86_64-unknown-linux-gnu.tar.gz &&
  echo "eadd9d27c134ab5ac1ffd4473b97a741407f3ea238288f03121fc4deddf90220  uv-x86_64-unknown-linux-gnu.tar.gz" | sha256sum -c - &&
  tar -xzf uv-x86_64-unknown-linux-gnu.tar.gz --strip-components=1 uv-x86_64-unknown-linux-gnu/uv &&
  mkdir -p "$HOME/.local/bin" &&
  install -m 0755 gitleaks uv "$HOME/.local/bin/" &&

  curl -sSfLO https://registry.npmjs.org/markdownlint-cli2/-/markdownlint-cli2-0.23.3.tgz &&
  echo "c40af9a3f4c6a42defea513a70a216e1be5e38546b457e6eed5b6369ef62c774402eff2734e77de173240ffd4e5d706da4c709e2e4066e94a8de1bf952a4b8b9  markdownlint-cli2-0.23.3.tgz" | sha512sum -c - &&
  npm install --global --prefix "$HOME/.npm-global" --ignore-scripts --no-audit --no-fund ./markdownlint-cli2-0.23.3.tgz
) &&
export PATH="$HOME/.local/bin:$HOME/.npm-global/bin:$PATH"
```

Clone into a folder named for your project and open your coding agent:

```sh
git clone https://github.com/justinbodnar/GupPy-PRISM.git my-project
cd my-project
claude
```

Use `codex` instead of `claude` if that is your installed agent. Tell it:

> Run INSTALL.md.

Answer its questions. It configures the project, installs its locked project
dependencies, and checks the result. Hosting, signing keys and a roadmap are optional.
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

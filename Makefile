# PRISM gate runner. `make verify` runs eleven stages in order; the
# pre-commit hook (.githooks/pre-commit) and CI (.github/workflows/verify.yml)
# both call it. Every stage is wired (ROADMAP Block 1); a stage exits non-zero
# on failure, which stops the chain and blocks the commit.
# Session 1.25 (ADR-0012): the hook runs `make -f Makefile verify` with make's
# own environment variables cleared; the guard at the end of this file refuses
# make's knobs (flags, --eval, VAR=value, extra makefiles) for verify,
# secrets-history and deploy before any recipe runs; and verify prints its green
# line only when every stage's recipe actually ran.
.PHONY: verify secrets structure markdown readme-sections cs imports types test audit security-gate e2e
.PHONY: secrets-history push-check security deploy hooks cs-fix dev graph-install graph-refresh doctor context-stats agents-check init

# Run stages one at a time, in the order listed, even under `make -j`.
.NOTPARALLEL:

# Session 1.25 (ADR-0012): every recipe, for every goal, runs under /bin/sh -c
# whatever the command line, MAKEFLAGS or the environment say (make imports
# .SHELLFLAGS from the environment, and SHELL from the command line), and no
# prerequisite can be injected through .EXTRA_PREREQS (it reads that from the
# environment too). The security targets keep their own target-specific pins.
override SHELL := /bin/sh
override .SHELLFLAGS := -c
override .EXTRA_PREREQS :=

# The stage counter. Each stage's first recipe line is @$(VERIFY_MARK): it
# expands to nothing (no shell runs) and appends the stage's name to
# VERIFY_RAN when make expands that recipe, which it does only when it is about
# to run it. verify checks that every prerequisite did, so the flags that skip
# a recipe without showing in MAKEFLAGS (-o/--old-file/--assume-old and
# -W/--what-if/--new-file/--assume-new, measured to print the green line over a
# stage that never ran) fail the chain. A new stage needs this line too, or
# verify fails naming it.
override VERIFY_RAN :=
override VERIFY_MARK = $(eval override VERIFY_RAN += $@)

# The green line prints only if every prerequisite's recipe ran (VERIFY_MARK),
# the chain still has the 11 stages the line names, and make read no makefile
# but this one (a later -f file could ignore errors or replace recipes).
verify: secrets structure markdown readme-sections cs imports types test audit security-gate e2e
	@skipped="$(filter-out $(VERIFY_RAN),$^)"; \
	if [ -n "$$skipped" ]; then echo "verify: FAIL - make skipped these stages without running them: $$skipped (-o, -W and their long forms are not allowed; ADR-0012)" >&2; exit 1; fi; \
	if [ "$(words $^)" != 11 ]; then echo "verify: FAIL - the chain has $(words $^) stages but the green line says 11; update both" >&2; exit 1; fi; \
	if [ "$(words $(MAKEFILE_LIST))" != 1 ]; then echo "verify: FAIL - make read more than this Makefile: $(MAKEFILE_LIST) (ADR-0012)" >&2; exit 1; fi; \
	echo "verify: OK - all 11 stages exited 0"

# --- verify stages, in chain order; each session fills in exactly one -------

# Session 1.10: gitleaks secret scan (config: tools/prism/gitleaks.toml;
# ADR-0009). This stage scans the STAGED diff, the lines the commit adds
# (gitleaks git --staged runs git diff --staged, honoring the GIT_INDEX_FILE
# git sets for the hook); `make secrets-history` (on demand, and in CI) scans
# every commit on every ref. FAIL-CLOSED: no gitleaks (looked up at
# $(HOME)/.local/bin/gitleaks, then on PATH), any version but the pin, a
# missing config, a directory outside a git work tree, a .gitleaksignore
# file, a non-empty .git/info/attributes, any non-zero gitleaks exit, or an
# error gitleaks logs while still exiting 0 (it does that when git fails)
# fails the scan. Nothing silences a finding outside the
# approval-gated config: there is no baseline (no --baseline-path),
# gitleaks:allow comments are ignored (--ignore-gitleaks-allow), and gitleaks
# always loads a .gitleaksignore it finds, so one fails the scan. REDACTED:
# --redact, and the only per-finding output is GITLEAKS_TEMPLATE (rule,
# file:line, commit), so no matched line reaches a terminal; no report is
# written to disk. gitleaks parses git's patch text, which measured decoys
# blind: color output (color.ui/color.diff=always, in any config or git -c)
# and diff-hiding attributes (.gitattributes -diff/binary, core.attributesFile,
# .git/info/attributes). So GIT_CONFIG_PARAMETERS is unset, color and
# core.attributesFile are overridden, attributes are read from the empty tree
# (GIT_ATTR_SOURCE), and .git/info/attributes, which nothing overrides, must
# be empty. GITLEAKS_CONFIG and GITLEAKS_CONFIG_TOML are unset (--config wins
# anyway). Keep GITLEAKS_VERSION in step with .github/workflows/verify.yml.
# Self-test: tools/prism/secrets-gate-test.sh
GITLEAKS_VERSION := 8.30.1
GITLEAKS_CONFIG := tools/prism/gitleaks.toml
# gitleaks exits with this on findings, and with 1 when it cannot finish.
GITLEAKS_FOUND := 3
GITLEAKS_TEMPLATE := {{range .}}  finding: {{.RuleID}}  {{.File}}:{{.StartLine}}{{if .Commit}}  commit {{printf "%.12s" .Commit}}{{end}}  secret {{if eq .Secret "REDACTED"}}redacted{{else}}NOT REDACTED{{end}}{{"\n"}}{{end}}
GITLEAKS_SCAN = \
	unset GITLEAKS_CONFIG GITLEAKS_CONFIG_TOML GIT_CONFIG_PARAMETERS; \
	export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=color.ui GIT_CONFIG_VALUE_0=never \
		GIT_CONFIG_KEY_1=color.diff GIT_CONFIG_VALUE_1=never \
		GIT_CONFIG_KEY_2=core.attributesFile GIT_CONFIG_VALUE_2=/dev/null; \
	gl=""; \
	if [ -x "$(HOME)/.local/bin/gitleaks" ]; then gl="$(HOME)/.local/bin/gitleaks"; else gl="$$(command -v gitleaks || true)"; fi; \
	if [ -z "$$gl" ]; then \
		echo "$@: FAIL - gitleaks not found in $(HOME)/.local/bin or on PATH" >&2; \
		echo "$@: install the pinned, sha256-verified $(GITLEAKS_VERSION) into $(HOME)/.local/bin (commands: docs/adr/0009-gitleaks-secret-scanning-gate.md)" >&2; \
		exit 1; \
	fi; \
	ver="$$("$$gl" version 2>/dev/null)"; \
	if [ "$$ver" != "$(GITLEAKS_VERSION)" ]; then \
		echo "$@: FAIL - $$gl reports version '$$ver'; the pinned version is $(GITLEAKS_VERSION)" >&2; exit 1; \
	fi; \
	if [ ! -f "$(GITLEAKS_CONFIG)" ]; then echo "$@: FAIL - $(GITLEAKS_CONFIG) not found" >&2; exit 1; fi; \
	if [ "$$(git rev-parse --is-inside-work-tree 2>/dev/null)" != true ]; then \
		echo "$@: FAIL - $(CURDIR) is not inside a git work tree (outside one, gitleaks logs the git error and still exits 0)" >&2; exit 1; \
	fi; \
	if [ -e .gitleaksignore ] || [ -L .gitleaksignore ]; then \
		echo "$@: FAIL - .gitleaksignore exists; gitleaks always loads it, and it silences findings by fingerprint. Remove it: the only exemption channel is a reviewed edit of $(GITLEAKS_CONFIG) (ADR-0009)" >&2; exit 1; \
	fi; \
	attrs="$$(git rev-parse --git-path info/attributes 2>/dev/null || true)"; \
	if [ -n "$$attrs" ] && [ -s "$$attrs" ]; then \
		echo "$@: FAIL - $$attrs is not empty; its diff attributes can hide file content from the scan and nothing can override them. Empty or remove it (ADR-0009)" >&2; exit 1; \
	fi; \
	empty="$$(git hash-object -t tree /dev/null 2>/dev/null || true)"; \
	[ -z "$$empty" ] || export GIT_ATTR_SOURCE="$$empty"; \
	rc=0; \
	out="$$(printf '%s' '$(GITLEAKS_TEMPLATE)' | "$$gl" git $(GITLEAKS_MODE) --config "$(GITLEAKS_CONFIG)" --no-banner --no-color --redact --ignore-gitleaks-allow --max-decode-depth 5 --log-level warn --exit-code $(GITLEAKS_FOUND) --report-format template --report-template /dev/stdin --report-path - . 2>&1)" || rc=$$?; \
	[ -z "$$out" ] || printf '%s\n' "$$out"; \
	if [ "$$rc" -eq 0 ] && printf '%s\n' "$$out" | grep -v '^  finding: ' | grep -Eq '(^|[^A-Za-z])(ERR|FTL)([^A-Za-z]|$$)'; then rc=logged; fi; \
	case "$$rc" in \
		0) echo "$@: OK - gitleaks $(GITLEAKS_VERSION), $(GITLEAKS_WHAT) clean (redacted, no baseline)" ;; \
		logged) echo "$@: FAIL - gitleaks logged an error (above) but exited 0; it does not fail on a git error, so the scan cannot be trusted" >&2; exit 1 ;; \
		$(GITLEAKS_FOUND)) \
			echo "$@: FAIL - gitleaks $(GITLEAKS_VERSION) found potential secrets in the $(GITLEAKS_WHAT) (listed above; values redacted)" >&2; \
			echo "$@: $(GITLEAKS_HINT)" >&2; exit 1 ;; \
		*) echo "$@: FAIL - gitleaks exited $$rc and did not finish the scan (see its error above); a scan that does not finish never passes" >&2; exit 1 ;; \
	esac

secrets: GITLEAKS_MODE := --staged
secrets: GITLEAKS_WHAT := staged diff
secrets: GITLEAKS_HINT := remove the secret from the staged file and re-stage (rotate it first if it is real). Nothing can allowlist it inline; an exemption is a reviewed edit of tools/prism/gitleaks.toml (ADR-0009)
secrets:
	@$(VERIFY_MARK)
	@$(GITLEAKS_SCAN)

# Session 1.20: repo-layout check (tools/prism/check-structure.sh; ADR-0003).
# Session 1.16: it also checks names against tools/prism/project.toml (ADR-0016).
# Fails if the script is missing; self-test: tools/prism/structure-gate-test.sh
structure:
	@$(VERIFY_MARK)
	@bash tools/prism/check-structure.sh

# Session 1.20: markdownlint-cli2 over every Markdown file in the worktree
# (rules and ignores: tools/prism/.markdownlint-cli2.jsonc; ADR-0003).
# FAIL-CLOSED: no binary (looked up on PATH, then in $(HOME)/.npm-global/bin)
# or any version but the pin fails the stage. Keep MARKDOWNLINT_VERSION in
# step with .github/workflows/verify.yml; a mismatch fails CI.
MARKDOWNLINT_VERSION := 0.23.3
MARKDOWNLINT_CONFIG := tools/prism/.markdownlint-cli2.jsonc

markdown:
	@$(VERIFY_MARK)
	@mdl="$$(command -v markdownlint-cli2 || true)"; \
	if [ -z "$$mdl" ] && [ -x "$(HOME)/.npm-global/bin/markdownlint-cli2" ]; then \
		mdl="$(HOME)/.npm-global/bin/markdownlint-cli2"; \
	fi; \
	if [ -z "$$mdl" ]; then \
		echo "markdown: FAIL - markdownlint-cli2 not found on PATH or in $(HOME)/.npm-global/bin" >&2; \
		echo "markdown: install the pin: npm install --global --prefix \"\$$HOME/.npm-global\" markdownlint-cli2@$(MARKDOWNLINT_VERSION)" >&2; \
		exit 1; \
	fi; \
	ver="$$("$$mdl" --help 2>/dev/null | sed -n '1s/^markdownlint-cli2 v\([^ ]*\) .*/\1/p')"; \
	if [ "$$ver" != "$(MARKDOWNLINT_VERSION)" ]; then \
		echo "markdown: FAIL - $$mdl reports version '$$ver'; the pinned version is $(MARKDOWNLINT_VERSION)" >&2; \
		exit 1; \
	fi; \
	"$$mdl" --config $(MARKDOWNLINT_CONFIG) "**/*.md" && \
		echo "markdown: OK - markdownlint-cli2 $(MARKDOWNLINT_VERSION), no issues"

# Session 1.13: doc-structure check (tools/prism/readme-sections-check.py;
# ADR-0006). Fails if any src/<module>/README.md has a forbidden H2 (AGENTS.md
# "Module README discipline"), or if docs/adr/ is inconsistent: an ADR's
# front-matter status, body Status line and docs/adr/README.md Index row
# disagree or leave the Status vocabulary; an ADR file has no Index row, or
# more than one, or a row points to no ADR file; the numbers are not 0001..N
# with no gap or reuse. Stdlib-only Python, run by the locked interpreter in
# isolated mode (-I: no cwd, PYTHONPATH or user site on sys.path; -B: no
# bytecode), so the stage never writes. FAIL-CLOSED: a missing
# .venv/bin/python (installed by `make dev`) or a missing checker fails the
# stage, and the checker's exit status is the stage's.
# Self-test: tools/prism/readme-sections-gate-test.sh
READMESECTIONS_PYTHON := .venv/bin/python
READMESECTIONS_CHECK := tools/prism/readme-sections-check.py

readme-sections:
	@$(VERIFY_MARK)
	@if [ ! -x "$(READMESECTIONS_PYTHON)" ]; then \
		echo "$@: FAIL - $(READMESECTIONS_PYTHON) not found; install the locked dev tools: make dev" >&2; exit 1; \
	fi; \
	if [ ! -f "$(READMESECTIONS_CHECK)" ]; then \
		echo "$@: FAIL - $(READMESECTIONS_CHECK) not found" >&2; exit 1; \
	fi; \
	"$(READMESECTIONS_PYTHON)" -I -B "$(READMESECTIONS_CHECK)"

# Session 1.06: ruff format check + lint over the whole worktree
# (config: tools/prism/ruff.toml; ADR-0004). FAIL-CLOSED: runs only
# .venv/bin/ruff (installed by `make dev` from uv.lock); a missing binary or
# any version but the pin fails the stage. Both legs always run, so one pass
# reports every finding. Never writes (--check/--diff, --no-fix). `# noqa`
# comments are ignored; exemptions live in ruff.toml (approval-gated).
# --no-cache on every call: ruff keys a cache entry on mtime alone, so a cache
# is a trust input, and the runner's sandbox binds it read-only (ADR-0029).
# Keep RUFF_VERSION in step with the ruff pin in pyproject.toml / uv.lock.
# Self-test: tools/prism/cs-gate-test.sh
RUFF_VERSION := 0.17.1
RUFF := .venv/bin/ruff
RUFF_CONFIG := tools/prism/ruff.toml
RUFF_PIN_CHECK = \
	if [ ! -x "$(RUFF)" ]; then \
		echo "$@: FAIL - $(RUFF) not found; install the locked dev tools: make dev" >&2; \
		exit 1; \
	fi; \
	ver="$$("$(RUFF)" --version 2>/dev/null | sed -n '1s/^ruff \([^ ]*\).*/\1/p')"; \
	if [ "$$ver" != "$(RUFF_VERSION)" ]; then \
		echo "$@: FAIL - $(RUFF) reports version '$$ver'; the pinned version is $(RUFF_VERSION) (run: make dev)" >&2; \
		exit 1; \
	fi

cs:
	@$(VERIFY_MARK)
	@$(RUFF_PIN_CHECK); \
	rc=0; \
	"$(RUFF)" format --check --diff --no-cache --config $(RUFF_CONFIG) . || rc=1; \
	"$(RUFF)" check --no-fix --ignore-noqa --no-cache --config $(RUFF_CONFIG) . || rc=1; \
	if [ "$$rc" -ne 0 ]; then \
		echo "cs: FAIL - ruff $(RUFF_VERSION) found format or lint issues (fix: make cs-fix)" >&2; \
		exit 1; \
	fi; \
	echo "cs: OK - ruff $(RUFF_VERSION), format + lint, no issues"

# Session 1.07: import-linter module-boundary contracts (config:
# tools/prism/importlinter.ini; ADR-0005). FAIL-CLOSED: runs only
# .venv/bin/lint-imports (installed by `make dev` from uv.lock); a missing
# binary or any version but the pin fails the stage. First, every module
# under src/ (a directory holding __init__.py) must be declared in the
# config - root_packages, a no-cycles layer, its own protected contract -
# since import-linter never analyses an unlisted package. The config is read
# with configparser, as import-linter reads it. lint-imports, a Python script,
# runs through .venv/bin/python -I -B, never its own shebang: no PYTHON*
# variable steers it and it writes no bytecode, and src/ goes on its path by
# argv (the project is not installed into .venv); --no-cache: never writes. A
# lint-imports whose shebang names no python is no Python script and runs as it
# is, with PYTHONPATH (ADR-0045 D12).
# Keep IMPORTLINTER_VERSION in step with pyproject.toml / uv.lock.
# Self-test: tools/prism/imports-gate-test.sh
IMPORTLINTER_VERSION := 2.15
LINT_IMPORTS := .venv/bin/lint-imports
IMPORTS_PYTHON := .venv/bin/python
IMPORTLINTER_CONFIG := tools/prism/importlinter.ini
# Runs the script argv[2] as __main__ with argv[1] first on sys.path.
IMPORTS_RUNPY = import runpy, sys; sys.path.insert(0, sys.argv[1]); sys.argv = sys.argv[2:]; runpy.run_path(sys.argv[0], run_name="__main__")
# Prints one "<section> <key> <item>" line per value item.
IMPORTLINTER_ITEMS = $(IMPORTS_PYTHON) -I -B -c 'import configparser, sys; c = configparser.ConfigParser(); c.read_string(open(sys.argv[1], encoding="utf-8").read()); print("\n".join(f"{s} {k} {i}" for s in c.sections() for k, v in c[s].items() for i in v.strip().split("\n")))'

imports:
	@$(VERIFY_MARK)
	@if [ ! -x "$(LINT_IMPORTS)" ]; then \
		echo "$@: FAIL - $(LINT_IMPORTS) not found; install the locked dev tools: make dev" >&2; exit 1; \
	fi; \
	if [ ! -x "$(IMPORTS_PYTHON)" ]; then \
		echo "$@: FAIL - $(IMPORTS_PYTHON) not found; install the locked dev tools: make dev" >&2; exit 1; \
	fi; \
	lint() { case "$$(head -n 1 -- "$(LINT_IMPORTS)" 2>/dev/null)" in \
		'#!'*python*) "$(IMPORTS_PYTHON)" -I -B -c '$(IMPORTS_RUNPY)' "$(CURDIR)/src" "$(LINT_IMPORTS)" "$$@" ;; \
		*) PYTHONPATH="$(CURDIR)/src" "$(LINT_IMPORTS)" "$$@" ;; \
	esac; }; \
	ver="$$(lint --version 2>/dev/null | sed -n '1s/^import-linter \([^ ]*\).*/\1/p')"; \
	if [ "$$ver" != "$(IMPORTLINTER_VERSION)" ]; then \
		echo "$@: FAIL - $(LINT_IMPORTS) reports version '$$ver'; the pinned version is $(IMPORTLINTER_VERSION) (run: make dev)" >&2; exit 1; \
	fi; \
	if [ ! -f "$(IMPORTLINTER_CONFIG)" ]; then echo "$@: FAIL - $(IMPORTLINTER_CONFIG) not found" >&2; exit 1; fi; \
	items="$$($(IMPORTLINTER_ITEMS) "$(IMPORTLINTER_CONFIG)")" || { echo "$@: FAIL - cannot parse $(IMPORTLINTER_CONFIG)" >&2; exit 1; }; \
	has() { printf '%s\n' "$$items" | grep -qxF -- "$$1"; }; \
	rc=0; n=0; \
	for init in src/*/__init__.py; do \
		[ -f "$$init" ] || continue; \
		m="$${init#src/}"; m="$${m%/__init__.py}"; n=$$((n + 1)); \
		has "importlinter root_packages $$m" || { echo "$@: FAIL - src/$$m/ is not in root_packages of $(IMPORTLINTER_CONFIG) (import-linter would not analyse it)" >&2; rc=1; }; \
		has "importlinter:contract:no-cycles layers $$m" || { echo "$@: FAIL - src/$$m/ is not a layer of [importlinter:contract:no-cycles]" >&2; rc=1; }; \
		{ has "importlinter:contract:$$m type protected" && has "importlinter:contract:$$m protected_modules $$m"; } || { echo "$@: FAIL - src/$$m/ has no [importlinter:contract:$$m] with type = protected and protected_modules = $$m" >&2; rc=1; }; \
	done; \
	[ "$$rc" -eq 0 ] || exit 1; \
	lint --config "$(IMPORTLINTER_CONFIG)" --no-cache --no-logo && \
		echo "imports: OK - import-linter $(IMPORTLINTER_VERSION), $$n module(s) declared, every contract kept"

# Session 1.08: mypy static type check (config: tools/prism/mypy.ini;
# ADR-0007). FAIL-CLOSED: runs only .venv/bin/mypy (installed by `make dev`
# from uv.lock); a missing binary, any version but the pin, or a missing
# .venv/bin/python, config or checker fails the stage. There is no baseline:
# any finding fails. Both legs always run, so one pass reports everything:
#   1. tools/prism/types-suppressions-check.py (stdlib-only, run by the locked
#      interpreter in isolated mode, -I -B, like the readme-sections checker)
#      fails on every way to hide a finding from mypy without editing
#      mypy.ini: type-ignore comments, inline mypy configuration,
#      no_type_check, a .pyi beside its .py, code mypy skips silently, and a
#      committed Python file mypy never checks;
#   2. mypy over the whole worktree (scope and strictness: mypy.ini). mypy
#      ignores an unrecognized or invalid option and runs on without it, so
#      any line it prints about mypy.ini fails the stage too.
# MYPYPATH, PYTHONPATH, MYPY_CACHE_DIR and MYPY_NUM_WORKERS are unset first,
# so the caller's environment can add no search path, fake no version and
# re-enable no cache: with cache_dir = /dev/null the stage never writes.
# mypy, a Python script, runs through .venv/bin/python -I -B for its version
# and its check, never its own shebang, so no PYTHON* variable steers it and it
# writes no bytecode; a mypy whose shebang names no python is no Python script
# and runs as it is (ADR-0045 D12).
# Keep MYPY_VERSION in step with the mypy pin in pyproject.toml / uv.lock.
# Self-test: tools/prism/types-gate-test.sh
MYPY_VERSION := 2.4.0
MYPY := .venv/bin/mypy
MYPY_CONFIG := tools/prism/mypy.ini
TYPES_PYTHON := .venv/bin/python
TYPES_SUPPRESSIONS_CHECK := tools/prism/types-suppressions-check.py

types:
	@$(VERIFY_MARK)
	@unset MYPYPATH PYTHONPATH MYPY_CACHE_DIR MYPY_NUM_WORKERS; \
	if [ ! -x "$(MYPY)" ]; then \
		echo "$@: FAIL - $(MYPY) not found; install the locked dev tools: make dev" >&2; exit 1; \
	fi; \
	if [ ! -x "$(TYPES_PYTHON)" ]; then \
		echo "$@: FAIL - $(TYPES_PYTHON) not found; install the locked dev tools: make dev" >&2; exit 1; \
	fi; \
	run_mypy() { case "$$(head -n 1 -- "$(MYPY)" 2>/dev/null)" in \
		'#!'*python*) "$(TYPES_PYTHON)" -I -B "$(MYPY)" "$$@" ;; \
		*) "$(MYPY)" "$$@" ;; \
	esac; }; \
	ver="$$(run_mypy --version 2>/dev/null | sed -n '1s/^mypy \([^ ]*\).*/\1/p')"; \
	if [ "$$ver" != "$(MYPY_VERSION)" ]; then \
		echo "$@: FAIL - $(MYPY) reports version '$$ver'; the pinned version is $(MYPY_VERSION) (run: make dev)" >&2; exit 1; \
	fi; \
	for f in "$(MYPY_CONFIG)" "$(TYPES_SUPPRESSIONS_CHECK)"; do \
		[ -f "$$f" ] || { echo "$@: FAIL - $$f not found" >&2; exit 1; }; \
	done; \
	rc=0; \
	"$(TYPES_PYTHON)" -I -B "$(TYPES_SUPPRESSIONS_CHECK)" || rc=1; \
	out="$$(run_mypy --config-file "$(MYPY_CONFIG)" 2>&1)" || rc=1; \
	printf '%s\n' "$$out"; \
	if printf '%s\n' "$$out" | grep -q '^$(subst .,\.,$(MYPY_CONFIG)):'; then \
		echo "$@: FAIL - mypy reported a problem with $(MYPY_CONFIG) (it ignores an unrecognized or invalid option and runs on without it)" >&2; rc=1; \
	fi; \
	if [ "$$rc" -ne 0 ]; then \
		echo "$@: FAIL - mypy $(MYPY_VERSION): a type error, a suppression or skipped code, or a config problem (there is no baseline: fix the cause)" >&2; exit 1; \
	fi; \
	echo "types: OK - mypy $(MYPY_VERSION) strict, no findings, no inline suppressions"

# Session 1.09: pytest + coverage floor (configs: tools/prism/pytest.ini,
# tools/prism/coverage.ini; floor: tools/prism/coverage-floor; ADR-0008).
# FAIL-CLOSED: runs only .venv/bin/pytest and .venv/bin/coverage (installed
# by `make dev` from uv.lock); a missing binary, any version but the pins, or
# a missing .venv/bin/python, config, checker or floor fails the stage. The
# steps, each of which stops the stage on failure:
#   1. tools/prism/coverage-floor-check.py floor (stdlib-only, run by the
#      locked interpreter in isolated mode, -I -B), BEFORE the suite: the
#      floor must parse, and neither it nor its staged copy may be below any
#      floor committed in HEAD's history - the floor only rises;
#   2. the suite, once, under coverage.py (statements + branches over src/).
#      Any pytest failure fails the stage here, before any floor math;
#   3. coverage.py's JSON report. Anything it prints on stderr fails the
#      stage (coverage.py ignores an unrecognized option and runs on without
#      it);
#   4. coverage-floor-check.py verdict: coverage must be at least the floor
#      (on failure the per-file table follows). Once coverage clears the floor
#      by 1.0 point it prints the floor to set; raising it is a human decision
#      and nothing here writes the floor file.
# PYTHON*, PYTEST_* and COVERAGE_* are scrubbed first, so the caller's
# environment can add no option, plugin, search path or data file; the hash
# seed and the plugin set are pinned, so every run measures the same. Never
# writes to the worktree: the data file, the report and pytest's temp dirs
# live in one mktemp dir that an EXIT trap removes; pytest's cache provider
# is disabled and PYTHONDONTWRITEBYTECODE=1 stops bytecode.
# Keep PYTEST_VERSION and COVERAGE_VERSION in step with pyproject.toml / uv.lock.
# Self-test: tools/prism/test-gate-test.sh
PYTEST_VERSION := 9.1.1
COVERAGE_VERSION := 7.16.2
PYTEST := .venv/bin/pytest
COVERAGE := .venv/bin/coverage
TEST_PYTHON := .venv/bin/python
PYTEST_CONFIG := tools/prism/pytest.ini
COVERAGE_CONFIG := tools/prism/coverage.ini
COVERAGE_FLOOR := tools/prism/coverage-floor
COVERAGE_FLOOR_CHECK := tools/prism/coverage-floor-check.py

test:
	@$(VERIFY_MARK)
	@for v in $$(env | sed -n 's/^\(PYTHON[A-Za-z0-9_]*\|PYTEST_[A-Za-z0-9_]*\|COVERAGE_[A-Za-z0-9_]*\)=.*/\1/p'); do unset "$$v"; done; \
	export PYTHONHASHSEED=0 PYTHONDONTWRITEBYTECODE=1 PYTHONSAFEPATH=1 PYTEST_DISABLE_PLUGIN_AUTOLOAD=1; \
	if [ ! -x "$(PYTEST)" ]; then \
		echo "$@: FAIL - $(PYTEST) not found; install the locked dev tools: make dev" >&2; exit 1; \
	fi; \
	ver="$$("$(PYTEST)" --version 2>/dev/null | sed -n '1s/^pytest \([^ ]*\).*/\1/p')"; \
	if [ "$$ver" != "$(PYTEST_VERSION)" ]; then \
		echo "$@: FAIL - $(PYTEST) reports version '$$ver'; the pinned version is $(PYTEST_VERSION) (run: make dev)" >&2; exit 1; \
	fi; \
	if [ ! -x "$(COVERAGE)" ]; then \
		echo "$@: FAIL - $(COVERAGE) not found; install the locked dev tools: make dev" >&2; exit 1; \
	fi; \
	ver="$$("$(COVERAGE)" --version 2>/dev/null | sed -n '1s/^Coverage\.py, version \([^ ]*\) .*/\1/p')"; \
	if [ "$$ver" != "$(COVERAGE_VERSION)" ]; then \
		echo "$@: FAIL - $(COVERAGE) reports version '$$ver'; the pinned version is $(COVERAGE_VERSION) (run: make dev)" >&2; exit 1; \
	fi; \
	if [ ! -x "$(TEST_PYTHON)" ]; then \
		echo "$@: FAIL - $(TEST_PYTHON) not found; install the locked dev tools: make dev" >&2; exit 1; \
	fi; \
	for f in "$(PYTEST_CONFIG)" "$(COVERAGE_CONFIG)" "$(COVERAGE_FLOOR_CHECK)"; do \
		[ -f "$$f" ] || { echo "$@: FAIL - $$f not found" >&2; exit 1; }; \
	done; \
	"$(TEST_PYTHON)" -I -B "$(COVERAGE_FLOOR_CHECK)" floor || { \
		echo "$@: FAIL - $(COVERAGE_FLOOR) is missing, garbled or lower than a committed floor (checked before the suite runs)" >&2; exit 1; }; \
	tmp="$$(mktemp -d "$${TMPDIR:-/tmp}/prism-test.XXXXXX")" || { echo "$@: FAIL - cannot create a temp dir" >&2; exit 1; }; \
	trap 'rm -rf -- "$$tmp"' EXIT; trap 'exit 1' INT TERM HUP; \
	export COVERAGE_FILE="$$tmp/coverage.data"; \
	rc=0; "$(COVERAGE)" run --rcfile="$(COVERAGE_CONFIG)" -m pytest -c "$(PYTEST_CONFIG)" --rootdir="$(CURDIR)" -p no:cacheprovider --basetemp="$$tmp/pytest" || rc=$$?; \
	if [ "$$rc" -ne 0 ]; then \
		hint=""; if [ "$$rc" -eq 5 ]; then hint=": no tests were collected"; fi; \
		echo "$@: FAIL - tests failed (pytest exit $$rc$$hint); no coverage verdict over a failed run" >&2; exit 1; \
	fi; \
	"$(COVERAGE)" json -q --rcfile="$(COVERAGE_CONFIG)" -o "$$tmp/coverage.json" 2>"$$tmp/coverage.err" || rc=1; \
	if [ "$$rc" -ne 0 ] || [ -s "$$tmp/coverage.err" ]; then \
		cat "$$tmp/coverage.err" >&2; \
		echo "$@: FAIL - coverage.py reported a problem with $(COVERAGE_CONFIG) or the measurement (it ignores an unrecognized option and runs on without it)" >&2; exit 1; \
	fi; \
	"$(TEST_PYTHON)" -I -B "$(COVERAGE_FLOOR_CHECK)" verdict "$$tmp/coverage.json" || { \
		"$(COVERAGE)" report --rcfile="$(COVERAGE_CONFIG)" --skip-covered >&2; \
		echo "$@: FAIL - coverage is below the floor in $(COVERAGE_FLOOR), or the coverage report cannot be trusted (the floor only rises: fix the coverage, never the floor)" >&2; exit 1; }; \
	echo "test: OK - pytest $(PYTEST_VERSION) + coverage.py $(COVERAGE_VERSION), every test passed, coverage at or above the floor"

# Session 1.11: dependency audit, pip-audit against OSV, plus PEP 792 project
# status (checker: tools/prism/audit-check.py; ADR-0010). It audits EXACTLY
# the locked set: every package in uv.lock, all extras and groups, every
# platform marker. The steps, each of which fails the stage on its own:
#   1. uv lock --check (the pinned uv, offline, no cache): uv.lock must exist
#      and be fresh against pyproject.toml, or the audit reads a stale set;
#   2. uv export --frozen --no-config of uv.lock to pylock.toml in a temp dir
#      (a requirements.txt export would drop marker-false packages unaudited);
#   3. pip-audit --locked --strict on that export against OSV (PyPA and
#      GitHub advisories), service and URL fixed on the command line;
#   4. audit-check.py report: the report covers exactly the locked set; each
#      advisory is listed and fails the stage;
#   5. audit-check.py status: every locked project is PEP 792 "active" on the
#      PyPI Simple API; archived, deprecated, quarantined or unknown fails.
# Steps 4 and 5 always both run. There is no ignore list (--ignore-vuln is
# never passed and pip-audit reads no config file) and no baseline: upgrade
# or replace the package. FAIL-CLOSED: a missing or wrong-version uv or
# pip-audit, a missing .venv/bin/python or checker, a missing or stale lock,
# a non-PyPI source, an unreachable, rate-limited or failing service, or a
# report that does not match the lock fails the stage. Needs the network
# (api.osv.dev, pypi.org). PIP_*, UV_*, PYTHON* and the CA-bundle variables
# are unset first: each was measured able to redirect or fake the audit.
# Proxies are kept; with the CA variables unset they can only block. Never
# writes to the worktree: the export, the report and a fresh pip-audit cache
# (a reused cache can be poisoned) live in one mktemp dir that an EXIT trap
# removes, uv runs with --no-cache, and PYTHONDONTWRITEBYTECODE=1.
# Keep PIP_AUDIT_VERSION in step with the pip-audit pin in pyproject.toml / uv.lock.
# Self-test: tools/prism/audit-gate-test.sh
PIP_AUDIT_VERSION := 2.10.1
PIP_AUDIT := .venv/bin/pip-audit
AUDIT_PYTHON := .venv/bin/python
AUDIT_CHECK := tools/prism/audit-check.py
AUDIT_OSV_URL := https://api.osv.dev/v1/query
AUDIT_INDEX_URL := https://pypi.org/simple/
AUDIT_TIMEOUT := 15

audit:
	@$(VERIFY_MARK)
	@for v in $$(env | sed -n 's/^\(PIP_[A-Za-z0-9_]*\|UV_[A-Za-z0-9_]*\|PYTHON[A-Za-z0-9_]*\)=.*/\1/p'); do unset "$$v"; done; \
	unset REQUESTS_CA_BUNDLE CURL_CA_BUNDLE SSL_CERT_FILE SSL_CERT_DIR; \
	export PYTHONDONTWRITEBYTECODE=1; \
	$(UV_PIN_CHECK); \
	if [ ! -x "$(PIP_AUDIT)" ]; then \
		echo "$@: FAIL - $(PIP_AUDIT) not found; install the locked dev tools: make dev" >&2; exit 1; \
	fi; \
	ver="$$("$(PIP_AUDIT)" --version 2>/dev/null | sed -n '1s/^pip-audit \([^ ]*\).*/\1/p')"; \
	if [ "$$ver" != "$(PIP_AUDIT_VERSION)" ]; then \
		echo "$@: FAIL - $(PIP_AUDIT) reports version '$$ver'; the pinned version is $(PIP_AUDIT_VERSION) (run: make dev)" >&2; exit 1; \
	fi; \
	if [ ! -x "$(AUDIT_PYTHON)" ]; then \
		echo "$@: FAIL - $(AUDIT_PYTHON) not found; install the locked dev tools: make dev" >&2; exit 1; \
	fi; \
	if [ ! -f "$(AUDIT_CHECK)" ]; then echo "$@: FAIL - $(AUDIT_CHECK) not found" >&2; exit 1; fi; \
	"$$uv" lock --check --offline --no-cache --no-python-downloads --quiet || { \
		echo "$@: FAIL - uv.lock is missing or stale against pyproject.toml (uv lock --check, offline); re-lock with uv $(UV_VERSION): uv lock" >&2; exit 1; }; \
	tmp="$$(mktemp -d "$${TMPDIR:-/tmp}/prism-audit.XXXXXX")" || { echo "$@: FAIL - cannot create a temp dir" >&2; exit 1; }; \
	trap 'rm -rf -- "$$tmp"' EXIT; trap 'exit 1' INT TERM HUP; \
	{ mkdir "$$tmp/lock" && "$$uv" export --format pylock.toml --frozen --all-extras --all-groups --no-emit-project --no-config --offline --no-cache --no-python-downloads --quiet -o "$$tmp/lock/pylock.toml"; } || { \
		echo "$@: FAIL - uv export of uv.lock to pylock.toml failed (see above)" >&2; exit 1; }; \
	rc=0; "$(PIP_AUDIT)" --locked --strict --vulnerability-service osv --osv-url "$(AUDIT_OSV_URL)" --format json --output "$$tmp/report.json" --desc off --aliases on --progress-spinner off --timeout $(AUDIT_TIMEOUT) --cache-dir "$$tmp/cache" "$$tmp/lock" || rc=$$?; \
	fail=0; \
	"$(AUDIT_PYTHON)" -I -B "$(AUDIT_CHECK)" report uv.lock "$$tmp/report.json" "$$rc" || fail=1; \
	"$(AUDIT_PYTHON)" -I -B "$(AUDIT_CHECK)" status uv.lock "$(AUDIT_INDEX_URL)" || fail=1; \
	if [ "$$fail" -ne 0 ]; then \
		echo "$@: FAIL - pip-audit $(PIP_AUDIT_VERSION) (OSV) or the PEP 792 status check failed (listed above). There is no ignore list: upgrade or replace the package (ADR-0010)" >&2; exit 1; \
	fi; \
	echo "audit: OK - pip-audit $(PIP_AUDIT_VERSION) (OSV) + PEP 792: uv.lock fresh, every locked package audited, no known advisories, every project active (no ignore list)"

# Session 1.12: bandit + semgrep security scan (ADR-0011). One recipe,
# SECURITY_SCAN, serves two targets, with the mode as a literal argument:
#   security-gate (chain position 10 of 11) BLOCKS: any finding fails it;
#   security (on demand, ORCHESTRATOR.md m.1; below) is ADVISORY: it reports
#   findings and exits 0, and still fails when the scan cannot be trusted.
# tools/prism/security-check.py (stdlib-only, run by the locked interpreter in
# isolated mode, -I -B) lists every Python file in the worktree (git ls-files:
# tracked and untracked, not ignored, with the hook's GIT_INDEX_FILE) and runs
# both scanners on exactly that list, as explicit files:
#   - bandit 1.9.4, once per scope: every test at every severity and
#     confidence, # nosec inert, no default excludes, with the path-scoped
#     profiles tools/prism/bandit.toml (code scope; `security` uses
#     bandit-advisory.toml) and bandit-tools.toml (tools/prism/*.py);
#   - semgrep 1.181.0, OCaml engine only (scan --experimental: the lock gives
#     semgrep no Python dependencies, so its Python CLI cannot run), with only
#     tools/prism/semgrep-security.yaml and semgrep-boundaries.yaml: no
#     registry, no metrics, no version check, # nosemgrep inert, no size limit,
#     --strict, rule paths matched from the repository root.
# FAIL-CLOSED: no git; a missing or wrong-version bandit or semgrep; a missing
# .venv/bin/python or checker; a config or rule-file problem; a bandit test set
# other than the pinned 75; any error a scanner reports (a parse error, a rule
# error, a timeout); a file a scanner did not scan; a listed .py missing from
# the worktree; a .pyw, .ipynb or extensionless python script; any stderr
# output. There is no baseline and no inline exemption: the only exemption
# channel is a reviewed, path-scoped edit of those tools/prism/ files. Nothing
# reaches the network. Every tool runs under env -i (no SEMGREP_*, PYTHON*,
# proxy or CA variable reaches it) with HOME, XDG_CACHE_HOME and TMPDIR in one
# mktemp dir that an EXIT trap removes, so the stage never writes outside it.
# Every variable below is `override` and both targets pin SHELL and
# .SHELLFLAGS, so neither the command line, MAKEFLAGS nor `make -e` can swap a
# tool, the checker, the mode or the shell. Keep BANDIT_VERSION and
# SEMGREP_VERSION in step with pyproject.toml / uv.lock (and the semgrep
# dependency-metadata entry); the checker pins bandit's test set.
# Self-test: tools/prism/security-gate-test.sh
override BANDIT_VERSION := 1.9.4
override SEMGREP_VERSION := 1.181.0
override BANDIT := .venv/bin/bandit
override SEMGREP := .venv/bin/semgrep
override SECURITY_PYTHON := .venv/bin/python
override SECURITY_CHECK := tools/prism/security-check.py
# $(call SECURITY_SCAN,gate) or $(call SECURITY_SCAN,advisory)
override SECURITY_SCAN = \
	git="$$(command -v git || true)"; \
	if [ -z "$$git" ]; then echo "$@: FAIL - git not found on PATH" >&2; exit 1; fi; \
	tmp="$$(mktemp -d "$${TMPDIR:-/tmp}/prism-security.XXXXXX")" || { echo "$@: FAIL - cannot create a temp dir" >&2; exit 1; }; \
	trap 'rm -rf -- "$$tmp"' EXIT; trap 'exit 1' INT TERM HUP; \
	mkdir "$$tmp/home" "$$tmp/tmp" || { echo "$@: FAIL - cannot create a temp dir" >&2; exit 1; }; \
	scrubbed() { env -i PATH=/usr/bin:/bin HOME="$$tmp/home" XDG_CACHE_HOME="$$tmp/home/.cache" TMPDIR="$$tmp/tmp" LANG=C.UTF-8 LC_ALL=C.UTF-8 PYTHONDONTWRITEBYTECODE=1 "$$@"; }; \
	if [ ! -x "$(BANDIT)" ]; then echo "$@: FAIL - $(BANDIT) not found; install the locked dev tools: make dev" >&2; exit 1; fi; \
	ver="$$(scrubbed "$(BANDIT)" --version 2>/dev/null | sed -n '1s/^bandit \([^ ]*\).*/\1/p')"; \
	if [ "$$ver" != "$(BANDIT_VERSION)" ]; then echo "$@: FAIL - $(BANDIT) reports version '$$ver'; the pinned version is $(BANDIT_VERSION) (run: make dev)" >&2; exit 1; fi; \
	if [ ! -x "$(SEMGREP)" ]; then echo "$@: FAIL - $(SEMGREP) not found; install the locked dev tools: make dev" >&2; exit 1; fi; \
	ver="$$(scrubbed "$(SEMGREP)" --version --experimental 2>/dev/null | sed -n '1p')"; \
	if [ "$$ver" != "$(SEMGREP_VERSION)" ]; then echo "$@: FAIL - $(SEMGREP) --version --experimental reports '$$ver'; the pinned version is $(SEMGREP_VERSION), from its OCaml engine (run: make dev)" >&2; exit 1; fi; \
	if [ ! -x "$(SECURITY_PYTHON)" ]; then echo "$@: FAIL - $(SECURITY_PYTHON) not found; install the locked dev tools: make dev" >&2; exit 1; fi; \
	if [ ! -f "$(SECURITY_CHECK)" ]; then echo "$@: FAIL - $(SECURITY_CHECK) not found" >&2; exit 1; fi; \
	set -- "$(SECURITY_PYTHON)" -I -B "$(SECURITY_CHECK)" $(1) "$$tmp" "$$git" "$(BANDIT)" "$(SEMGREP)" "$(BANDIT_VERSION)" "$(SEMGREP_VERSION)"; \
	if [ -n "$${GIT_INDEX_FILE:-}" ]; then set -- "GIT_INDEX_FILE=$$GIT_INDEX_FILE" "$$@"; fi; \
	rc=0; scrubbed "$$@" || rc=$$?; \
	case "$(1):$$rc" in \
		gate:0) echo "$@: OK - bandit $(BANDIT_VERSION) + semgrep $(SEMGREP_VERSION) (OCaml engine): every Python file in the worktree scanned by both, no findings (nosec and nosemgrep comments inert, no baseline, no network)" ;; \
		advisory:0) echo "$@ (on-demand, advisory): OK - bandit $(BANDIT_VERSION) + semgrep $(SEMGREP_VERSION) (OCaml engine): scan complete; any finding above is advisory (ORCHESTRATOR.md m.1)" ;; \
		gate:*) echo "$@: FAIL - bandit $(BANDIT_VERSION) + semgrep $(SEMGREP_VERSION): a finding, or a scan that cannot be trusted (listed above). Nothing inline silences a finding: fix the code, or make a reviewed, path-scoped edit of tools/prism/bandit*.toml or a semgrep rule file (ADR-0011)" >&2; exit 1 ;; \
		*) echo "$@ (on-demand, advisory): FAIL - the scan cannot be trusted (listed above); findings alone never fail this target (ADR-0011)" >&2; exit 1 ;; \
	esac

security-gate: override SHELL := /bin/sh
security-gate: override .SHELLFLAGS := -c
security-gate:
	@$(VERIFY_MARK)
	@$(call SECURITY_SCAN,gate)

# Session 1.14: browser end-to-end gate, playwright-python (ADR-0013). The
# committed declaration tools/prism/e2e.toml says whether the project serves a
# browser UI, and tools/prism/e2e-check.py (stdlib-only, run by the locked
# interpreter in isolated mode, -I -B) checks it against the tree:
#   - ui = false (the base repo): the tree must show no UI - no path under
#     tests/e2e/, no file under src/ that a browser renders or runs (.html .css
#     .js .ts ...) and no web-serving import under src/ (flask, django,
#     fastapi, http.server ...). No spec runs and no browser is launched, and
#     the checker says so;
#   - ui = true (a downstream with a UI): the pinned chromium-headless-shell
#     build (its revision from the locked playwright wheel, its sha256 recorded
#     in the declaration) must be installed in .venv/ms-playwright; the
#     declared server must answer on 127.0.0.1; tests/e2e/e2e_*.py (at least
#     e2e_golden_path.py and e2e_error_path.py) run under pytest with
#     tools/prism/e2e-pytest.ini, no conftest.py, a JUnit report and a time
#     limit, and every spec must run and pass: none failed, errored, skipped,
#     xfailed or left unrun.
# FAIL-CLOSED: no git; a missing or wrong-version playwright (checked on both
# paths) or pytest; a missing interpreter, checker, declaration or ini; a
# malformed declaration; a UI the declaration denies; a missing, partial,
# wrong or tampered browser build; a server that never answers; a timeout.
# Every tool runs under env -i, and the checker gives each child only the
# variables ADR-0013 names, so no PWDEBUG, PLAYWRIGHT_*, npm_config_*,
# SELENIUM_*, NODE_OPTIONS, PYTEST_*, PYTHON*, proxy or display variable
# reaches it. HOME, XDG_CACHE_HOME and TMPDIR live in one mktemp dir that an
# EXIT trap removes, and nothing reaches the network. Every variable below is
# `override` and the target pins SHELL and .SHELLFLAGS, so neither the command
# line, MAKEFLAGS nor `make -e` can swap a tool, the checker or the shell.
# Keep PLAYWRIGHT_VERSION in step with pyproject.toml / uv.lock.
# Self-test: tools/prism/e2e-gate-test.sh
override PLAYWRIGHT_VERSION := 1.64.0
override PLAYWRIGHT := .venv/bin/playwright
override E2E_PYTHON := .venv/bin/python
override E2E_PYTEST := .venv/bin/pytest
override E2E_CHECK := tools/prism/e2e-check.py
override E2E_BROWSERS := .venv/ms-playwright

e2e: override SHELL := /bin/sh
e2e: override .SHELLFLAGS := -c
e2e:
	@$(VERIFY_MARK)
	@git="$$(command -v git || true)"; \
	if [ -z "$$git" ]; then echo "$@: FAIL - git not found on PATH" >&2; exit 1; fi; \
	tmp="$$(mktemp -d "$${TMPDIR:-/tmp}/prism-e2e.XXXXXX")" || { echo "$@: FAIL - cannot create a temp dir" >&2; exit 1; }; \
	trap 'rm -rf -- "$$tmp"' EXIT; trap 'exit 1' INT TERM HUP; \
	mkdir "$$tmp/home" "$$tmp/tmp" || { echo "$@: FAIL - cannot create a temp dir" >&2; exit 1; }; \
	scrubbed() { env -i PATH=/usr/bin:/bin HOME="$$tmp/home" XDG_CACHE_HOME="$$tmp/home/.cache" TMPDIR="$$tmp/tmp" LANG=C.UTF-8 LC_ALL=C.UTF-8 PYTHONDONTWRITEBYTECODE=1 "$$@"; }; \
	if [ ! -x "$(PLAYWRIGHT)" ]; then echo "$@: FAIL - $(PLAYWRIGHT) not found; install the locked dev tools: make dev" >&2; exit 1; fi; \
	ver="$$(scrubbed "$(PLAYWRIGHT)" --version 2>/dev/null | sed -n '1s/^Version \([^ ]*\)$$/\1/p')"; \
	if [ "$$ver" != "$(PLAYWRIGHT_VERSION)" ]; then echo "$@: FAIL - $(PLAYWRIGHT) reports version '$$ver'; the pinned version is $(PLAYWRIGHT_VERSION) (run: make dev)" >&2; exit 1; fi; \
	if [ ! -x "$(E2E_PYTHON)" ]; then echo "$@: FAIL - $(E2E_PYTHON) not found; install the locked dev tools: make dev" >&2; exit 1; fi; \
	if [ ! -f "$(E2E_CHECK)" ]; then echo "$@: FAIL - $(E2E_CHECK) not found" >&2; exit 1; fi; \
	set -- "$(E2E_PYTHON)" -I -B "$(E2E_CHECK)" gate "$$tmp" "$$git" "$(PLAYWRIGHT)" "$(PLAYWRIGHT_VERSION)" "$(E2E_PYTEST)" "$(PYTEST_VERSION)" "$(CURDIR)/$(E2E_BROWSERS)"; \
	if [ -n "$${GIT_INDEX_FILE:-}" ]; then set -- "GIT_INDEX_FILE=$$GIT_INDEX_FILE" "$$@"; fi; \
	if scrubbed "$$@"; then echo "$@: OK - playwright $(PLAYWRIGHT_VERSION): tools/prism/e2e.toml holds (ADR-0013)"; else \
		echo "$@: FAIL - the declaration in tools/prism/e2e.toml does not hold, or the specs did not all pass (listed above; ADR-0013)" >&2; exit 1; fi

# --- on-demand / utility targets (not in the chain) --------------------------

# ForgeKit prism:secrets:history: the same gitleaks scan as `secrets`, over
# every commit on every ref (git log -p --all), not the staged diff. Run it
# before handing work to the human for a push and after any commit that
# skipped the hook; CI runs it on every push and pull request. FAIL-CLOSED as
# `secrets`, and a shallow clone fails too: it would scan only part of the
# history (CI checks out with fetch-depth: 0). The log options are gitleaks'
# own default plus -m, so a merge is diffed against each parent: git log -p
# shows no diff for a merge, and a copy takes template updates by merge
# (ADR-0047), so content a merge's resolution adds is scanned too (ADR-0048).
SECRETS_HISTORY_MODE := --log-opts="--full-history --all --diff-filter=tuxdb -m"
SECRETS_HISTORY_WHAT := full history (every commit on every ref)
SECRETS_HISTORY_HINT := a secret is in a commit. Rotate it first if it is real, then ask the human (history rewrite, or a superseding ADR); never add a baseline
SECRETS_HISTORY_SCAN = \
	if [ "$$(git rev-parse --is-shallow-repository 2>/dev/null)" = true ]; then \
		echo "$@: FAIL - this clone is shallow, so the scan would miss earlier commits; fetch the whole history (CI: actions/checkout fetch-depth: 0)" >&2; exit 1; \
	fi; \
	$(GITLEAKS_SCAN)

secrets-history: GITLEAKS_MODE := $(SECRETS_HISTORY_MODE)
secrets-history: GITLEAKS_WHAT := $(SECRETS_HISTORY_WHAT)
secrets-history: GITLEAKS_HINT := $(SECRETS_HISTORY_HINT)
secrets-history:
	@$(SECRETS_HISTORY_SCAN)

# Pre-push leak check (ADR-0061). Invoked by .githooks/pre-push on every plain
# `git push`, and by hand as `make push-check`. Stays out of GATE_GOALS and
# verify, and refuses make's environment/flag channels via DOCTOR_REFUSED plus
# -k. Runs the exact hardened full-history scan shared with secrets-history,
# then tools/prism/push-check.py (stdlib-only, system python3 -I -B under
# env -i) for pushed commit/tag messages (gitleaks stdin) and private terms
# (~/.config/prism/private-terms plus the derived home directory path).
# Self-test: tools/prism/push-gate-test.sh
override PUSH_CHECK := tools/prism/push-check.py
override PUSH_CHECK_REFUSED = $(strip \
	$(DOCTOR_REFUSED) \
	$(if $(findstring k,$(firstword -$(MAKEFLAGS))),-k))

push-check: override SHELL := /bin/sh
push-check: override .SHELLFLAGS := -c
push-check: GITLEAKS_MODE := $(SECRETS_HISTORY_MODE)
push-check: GITLEAKS_WHAT := $(SECRETS_HISTORY_WHAT)
push-check: GITLEAKS_HINT := $(SECRETS_HISTORY_HINT)
push-check:
	+@$(if $(PUSH_CHECK_REFUSED),$(error push-check: FAIL - refused: $(PUSH_CHECK_REFUSED). Run make push-check exactly as written: no -n/-i/-k/-q/-t/-e, no --eval, no VAR=value on the command line or in MAKEFLAGS, no MAKEFILES, no extra makefile (ADR-0061)))
	@if ! command -v env >/dev/null 2>&1; then \
		echo "$@: FAIL - env not found - fix: sudo apt-get install -y coreutils" >&2; exit 1; \
	fi; \
	py="$$(command -v python3 || true)"; \
	if [ -z "$$py" ]; then \
		echo "$@: FAIL - python3 not found - fix: sudo apt-get install -y python3" >&2; exit 1; \
	fi; \
	if [ ! -f "$(PUSH_CHECK)" ]; then echo "$@: FAIL - $(PUSH_CHECK) not found" >&2; exit 1; fi; \
	hist_rc=0; \
	hist_out="$$( ( $(SECRETS_HISTORY_SCAN) ) </dev/null 2>&1 )" || hist_rc=$$?; \
	if ! printf '%s\n' "$$hist_out" | env -i PATH="$$PATH" HOME=/dev/null XDG_CACHE_HOME=/dev/null TMPDIR=/dev/null LANG=C.UTF-8 LC_ALL=C.UTF-8 PYTHONDONTWRITEBYTECODE=1 GIT_OPTIONAL_LOCKS=0 "$$py" -I -B "$(PUSH_CHECK)" --filter-history "$(HOME)" "$$hist_rc"; then exit 1; fi; \
	env -i PATH="$$PATH" HOME=/dev/null XDG_CACHE_HOME=/dev/null TMPDIR=/dev/null LANG=C.UTF-8 LC_ALL=C.UTF-8 PYTHONDONTWRITEBYTECODE=1 GIT_OPTIONAL_LOCKS=0 PRISM_PUSH_REMOTE="$${PRISM_PUSH_REMOTE:-}" PRISM_PUSH_URL="$${PRISM_PUSH_URL:-}" "$$py" -I -B "$(PUSH_CHECK)" "$(HOME)" "$(GITLEAKS_VERSION)" "$(GITLEAKS_CONFIG)"

# On-demand bandit + semgrep scan (ORCHESTRATOR.md m.1), Session 1.12: the
# security-gate recipe in advisory mode (ADR-0011). Same tools, rules, scope
# and checks, with tools/prism/bandit-advisory.toml for the code scope, so
# B404, B603 and B607 are reported too. It prints each scan's
# "Ran N rules on M files: K findings." line. ADVISORY: a finding never fails
# this target; a scan that cannot be trusted does.
security: override SHELL := /bin/sh
security: override .SHELLFLAGS := -c
security:
	@$(call SECURITY_SCAN,advisory)

# Session 1.15: the deploy hook, ORCHESTRATOR.md step n (ADR-0014). The committed
# declaration tools/prism/deploy.toml says whether the project has a deploy
# target, and tools/prism/deploy-check.py (stdlib-only, run by the locked
# interpreter in isolated mode, -I -B) acts on it:
#   - target = false (the base repo): no step runs and nothing is deployed, and
#     the checker says so. This is the only way the target succeeds without
#     deploying;
#   - target = true (a downstream): the tree must be clean and committed, then
#     the declared preflight, step and postflight entries run in that order,
#     each in its own session with a time limit, stdin /dev/null and an
#     environment built from nothing. The first one that fails, hangs or cannot
#     start stops the chain, and the rest are named as not run.
# FAIL-CLOSED: no git; a missing interpreter, checker or declaration; a malformed
# declaration; HEAD saying target = true while the worktree says false; a dirty
# tree; an unset pass_env variable; any step that does not pass. The checker runs
# under env -i. The caller's environment reaches it only on stdin (env -0), so a
# value is never on an argv, and it keeps only the names pass_env lists and masks
# their values in step output. Every variable below is `override` and the target
# pins SHELL and .SHELLFLAGS. deploy is a gate goal (the guard at the end of this
# file), so make's flags, --eval and VAR=value are refused. -o and -W exit 0 with
# nothing run and make hides them, so only the "deploy: OK" line proves a run. It
# is not a chain stage, so it has no VERIFY_MARK.
# Self-test: tools/prism/deploy-gate-test.sh
override DEPLOY_PYTHON := .venv/bin/python
override DEPLOY_CHECK := tools/prism/deploy-check.py

deploy: override SHELL := /bin/sh
deploy: override .SHELLFLAGS := -c
deploy:
	@if [ "$(words $(MAKEFILE_LIST))" != 1 ]; then echo "$@: FAIL - make read more than this Makefile: $(MAKEFILE_LIST) (ADR-0012)" >&2; exit 1; fi; \
	git="$$(command -v git || true)"; \
	if [ -z "$$git" ]; then echo "$@: FAIL - git not found on PATH" >&2; exit 1; fi; \
	tmp="$$(mktemp -d "$${TMPDIR:-/tmp}/prism-deploy.XXXXXX")" || { echo "$@: FAIL - cannot create a temp dir" >&2; exit 1; }; \
	trap 'rm -rf -- "$$tmp"' EXIT; trap 'exit 1' INT TERM HUP; \
	mkdir "$$tmp/home" "$$tmp/tmp" || { echo "$@: FAIL - cannot create a temp dir" >&2; exit 1; }; \
	if [ ! -x "$(DEPLOY_PYTHON)" ]; then echo "$@: FAIL - $(DEPLOY_PYTHON) not found; install the locked dev tools: make dev" >&2; exit 1; fi; \
	if [ ! -f "$(DEPLOY_CHECK)" ]; then echo "$@: FAIL - $(DEPLOY_CHECK) not found" >&2; exit 1; fi; \
	if env -0 | env -i PATH=/usr/bin:/bin HOME="$$tmp/home" XDG_CACHE_HOME="$$tmp/home/.cache" TMPDIR="$$tmp/tmp" LANG=C.UTF-8 LC_ALL=C.UTF-8 PYTHONDONTWRITEBYTECODE=1 "$(DEPLOY_PYTHON)" -I -B "$(DEPLOY_CHECK)" run "$$tmp" "$$git"; then \
		echo "$@: OK - tools/prism/deploy.toml holds (ADR-0014)"; \
	else \
		echo "$@: FAIL - tools/prism/deploy.toml does not hold, or a deploy step did not pass (listed above; ADR-0014)" >&2; exit 1; \
	fi

# Session 1.01: the code graph (ADR-0015). Neither target is a verify stage or a
# gate goal: the index is derived data, and nothing on the commit path reads it.
#   graph-install: npm ci from tools/prism/graph-tool/package-lock.json, whose
#     sha512 it enforces, into the gitignored node_modules/ beside it, then a
#     version check. Reaches registry.npmjs.org. HOME and npm's cache and configs
#     are one mktemp dir that an EXIT trap removes, so nothing lands in ~/.npm and
#     no user or project setting reaches npm except the lock;
#   graph-refresh: tools/prism/graph-query.py refresh (stdlib-only, run by the
#     locked interpreter in isolated mode, -I -B) syncs or builds the gitignored
#     .codegraph/ under its lock, re-checks it and only then writes its stamp.
# FAIL-CLOSED: a missing npm, interpreter, wrapper, pin file or lock; a hash that
# does not verify; a wrong installed version; an index that is not usable after
# the refresh. Both targets clear the environment and pin the shell. Queries run
# the wrapper directly (AGENTS.md "How to navigate the codebase"), so no argument
# has make's quoting to survive.
# Self-test: tools/prism/graph-gate-test.sh
override GRAPH_PYTHON := .venv/bin/python
override GRAPH_QUERY := tools/prism/graph-query.py
override GRAPH_TOOL_DIR := tools/prism/graph-tool

graph-install: override SHELL := /bin/sh
graph-install: override .SHELLFLAGS := -c
graph-install:
	@npm="$$(command -v npm || true)"; \
	if [ -z "$$npm" ]; then echo "$@: FAIL - npm not found on PATH (Node.js 22 or later; ADR-0003)" >&2; exit 1; fi; \
	if [ ! -x "$(GRAPH_PYTHON)" ]; then echo "$@: FAIL - $(GRAPH_PYTHON) not found; install the locked dev tools: make dev" >&2; exit 1; fi; \
	for f in "$(GRAPH_QUERY)" "$(GRAPH_TOOL_DIR)/package.json" "$(GRAPH_TOOL_DIR)/package-lock.json"; do \
		[ -f "$$f" ] || { echo "$@: FAIL - $$f not found" >&2; exit 1; }; \
	done; \
	tmp="$$(mktemp -d "$${TMPDIR:-/tmp}/prism-graph-install.XXXXXX")" || { echo "$@: FAIL - cannot create a temp dir" >&2; exit 1; }; \
	trap 'rm -rf -- "$$tmp"' EXIT; trap 'exit 1' INT TERM HUP; \
	env -i PATH="$$(dirname "$$npm"):/usr/bin:/bin" HOME="$$tmp" TMPDIR="$$tmp" LANG=C.UTF-8 npm_config_cache="$$tmp/cache" npm_config_userconfig="$$tmp/npmrc" npm_config_globalconfig="$$tmp/npmrc-global" npm_config_update_notifier=false "$$npm" ci --prefix "$(GRAPH_TOOL_DIR)" --ignore-scripts --no-audit --no-fund --no-progress || { \
		echo "$@: FAIL - npm ci failed (see above): the lock's sha512 did not verify, this is not linux-x64, or the registry could not be reached" >&2; exit 1; }; \
	env -i PATH=/usr/bin:/bin LANG=C.UTF-8 PYTHONDONTWRITEBYTECODE=1 TMPDIR="$$tmp" "$(GRAPH_PYTHON)" -I -B "$(GRAPH_QUERY)" install-check

graph-refresh: override SHELL := /bin/sh
graph-refresh: override .SHELLFLAGS := -c
graph-refresh:
	@if [ ! -x "$(GRAPH_PYTHON)" ]; then echo "$@: FAIL - $(GRAPH_PYTHON) not found; install the locked dev tools: make dev" >&2; exit 1; fi; \
	if [ ! -f "$(GRAPH_QUERY)" ]; then echo "$@: FAIL - $(GRAPH_QUERY) not found" >&2; exit 1; fi; \
	env -i PATH=/usr/bin:/bin LANG=C.UTF-8 PYTHONDONTWRITEBYTECODE=1 TMPDIR="$${TMPDIR:-/tmp}" "$(GRAPH_PYTHON)" -I -B "$(GRAPH_QUERY)" refresh

# Session 1.18: the dev-host prerequisite check (ADR-0017; INSTALL.md is the
# bootstrap). On demand: not a verify stage, not a gate goal, not in CI, and it has
# no VERIFY_MARK, because each stage still fails closed on its own tool and nothing
# trusts this verdict. tools/prism/doctor-check.py (stdlib-only) prints one line per
# item, OK or the exact fix, and it runs under the SYSTEM python3, not .venv's,
# because .venv may not exist yet. READ-ONLY: it installs nothing, writes nothing
# and reaches no network. Its children run under env -i with HOME, XDG_CACHE_HOME and
# TMPDIR set to /dev/null, so nothing can be created under them, and with bytecode
# off; the real HOME and TMPDIR arrive as arguments, for tool lookups, two git reads
# and a writability check. PATH is kept, because the stages look tools up on it. Every
# pin comes from its variable in this file or from the graph tool's package.json, so
# the checker holds no version literal. FAIL-CLOSED: a pin, flag, --eval, VAR=value or
# extra makefile cannot fake a verdict. The first recipe line applies the gate guard's
# own refusals (below) at recipe time, without -k, which cannot change a one-recipe
# result; `+` runs that line even under -n, -t and -q. -o and -W naming doctor exit 0
# with nothing run and make hides them, so only a "doctor: OK" line proves a run.
# Self-test: tools/prism/doctor-gate-test.sh
override DOCTOR_CHECK := tools/prism/doctor-check.py
override DOCTOR_GIT_MIN := 2.42
override DOCTOR_NODE_MIN := 22
override DOCTOR_TIMEOUT := 60
override DOCTOR_REFUSED = $(strip \
	$(foreach f,n i q t e,$(if $(findstring $(f),$(firstword -$(MAKEFLAGS))),-$(f))) \
	$(if $(-*-eval-flags-*-),--eval) \
	$(foreach v,$(.VARIABLES),$(if $(filter command line,$(origin $(v))),$(v)=)) \
	$(if $(MAKEFILES)$(filter-out default,$(origin MAKEFILES)),MAKEFILES) \
	$(if $(filter-out 1,$(words $(MAKEFILE_LIST))),makefiles:[$(MAKEFILE_LIST)]))

doctor: override SHELL := /bin/sh
doctor: override .SHELLFLAGS := -c
doctor:
	+@$(if $(DOCTOR_REFUSED),$(error doctor: FAIL - refused: $(DOCTOR_REFUSED). Run make doctor exactly as written: no -n/-i/-q/-t/-e, no --eval, no VAR=value on the command line or in MAKEFLAGS, no MAKEFILES, no extra makefile (ADR-0017)))
	@if ! command -v env >/dev/null 2>&1; then \
		echo "MISSING        coreutils: env - fix: sudo apt-get install -y coreutils"; \
		echo "$@: FAIL - env runs this check, so nothing else was checked; fix it and run make doctor again" >&2; exit 1; \
	fi; \
	py="$$(command -v python3 || true)"; \
	if [ -z "$$py" ]; then \
		echo "MISSING        python3 (make dev, this check) - fix: sudo apt-get install -y python3"; \
		echo "$@: FAIL - python3 runs this check, so nothing else was checked; fix it and run make doctor again" >&2; exit 1; \
	fi; \
	if ! "$$py" -I -B -c 'import tomllib' 2>/dev/null; then \
		echo "WRONG VERSION  python3 at $$py cannot import tomllib, so it is too old for this check and for make dev - fix: sudo apt-get install -y python3"; \
		echo "$@: FAIL - python3 runs this check, so nothing else was checked; fix it and run make doctor again" >&2; exit 1; \
	fi; \
	if [ ! -f "$(DOCTOR_CHECK)" ]; then echo "$@: FAIL - $(DOCTOR_CHECK) not found" >&2; exit 1; fi; \
	env -i PATH="$$PATH" HOME=/dev/null XDG_CACHE_HOME=/dev/null TMPDIR=/dev/null LANG=C.UTF-8 LC_ALL=C.UTF-8 PYTHONDONTWRITEBYTECODE=1 GIT_OPTIONAL_LOCKS=0 "$$py" -I -B "$(DOCTOR_CHECK)" "$(HOME)" "$${TMPDIR:-/tmp}" "$(CURDIR)/$(E2E_BROWSERS)" $(DOCTOR_TIMEOUT) git-min=$(DOCTOR_GIT_MIN) node-min=$(DOCTOR_NODE_MIN) uv=$(UV_VERSION) gitleaks=$(GITLEAKS_VERSION) markdownlint-cli2=$(MARKDOWNLINT_VERSION) ruff=$(RUFF_VERSION) import-linter=$(IMPORTLINTER_VERSION) mypy=$(MYPY_VERSION) pytest=$(PYTEST_VERSION) coverage=$(COVERAGE_VERSION) pip-audit=$(PIP_AUDIT_VERSION) bandit=$(BANDIT_VERSION) semgrep=$(SEMGREP_VERSION) playwright=$(PLAYWRIGHT_VERSION)

# Session 1.41: the first run of a new copy (ADR-0034). INSTALL.md has the agent write
# INIT_ANSWERS from the human's answers, then run this. tools/prism/init-repo.py
# (stdlib-only) renames the copy, drafts or removes docs/ROADMAP.md, starts the ledger,
# sets [developer], rewrites tools/prism/approvers and sets the origin remote, each step
# idempotent. With no answers file it prints the template and fails; with confirmed =
# false it prints every value, the derived ones too, and writes nothing. Like doctor it
# runs under the SYSTEM python3, because .venv does not exist yet on a fresh clone, and
# under env -i; HOME stays, so git can read user.name. It never runs uv lock, fetches,
# pushes, runs ssh or touches ~/.ssh: the credentials are the human's, in their own
# terminal. Not a verify stage, not a gate goal, not in CI, no VERIFY_MARK. The first
# recipe line refuses make's channels as doctor's does, so a flag cannot fake a run.
# With .venv present it ends with make agents-check; without it, it names the next
# commands. Self-test: tools/prism/init-gate-test.sh
override INIT_REPO := tools/prism/init-repo.py
override INIT_ANSWERS := .prism/init-answers.toml

init: override SHELL := /bin/sh
init: override .SHELLFLAGS := -c
init:
	+@$(if $(DOCTOR_REFUSED),$(error init: FAIL - refused: $(DOCTOR_REFUSED). Run make init exactly as written: no -n/-i/-q/-t/-e, no --eval, no VAR=value on the command line or in MAKEFLAGS, no MAKEFILES, no extra makefile (ADR-0034)))
	@py="$$(command -v python3 || true)"; \
	if [ -z "$$py" ]; then \
		echo "$@: FAIL - python3 not found - fix: sudo apt-get install -y python3" >&2; exit 1; \
	fi; \
	if ! "$$py" -I -B -c 'import tomllib' 2>/dev/null; then \
		echo "$@: FAIL - python3 at $$py cannot import tomllib, so it is too old - fix: sudo apt-get install -y python3" >&2; exit 1; \
	fi; \
	if [ ! -f "$(INIT_REPO)" ]; then echo "$@: FAIL - $(INIT_REPO) not found" >&2; exit 1; fi; \
	env -i PATH="$$PATH" HOME="$(HOME)" LANG=C.UTF-8 LC_ALL=C.UTF-8 PYTHONDONTWRITEBYTECODE=1 "$$py" -I -B "$(INIT_REPO)" "$(CURDIR)" "$(INIT_ANSWERS)" "$(HOME)" || exit 1; \
	if [ -x .venv/bin/python ]; then \
		"$(MAKE)" -f Makefile agents-check || { echo "$@: the init changes above stand; fix what make agents-check names before the first session (INSTALL.md step 4)" >&2; exit 1; }; \
	else \
		echo "$@: next - no .venv yet, so run: uv lock, then make dev, then make agents-check (INSTALL.md)"; \
	fi

# Session 1.27: first-turn token load per session, through one transcript reader
# per agent (ADR-0020). `make context-stats` reports the latest session; TREND=1
# reports across sessions; AGENT=<name> picks one reader instead of all of them.
# ADVISORY: not a verify stage, not a gate goal, not in CI, and it has no VERIFY_MARK,
# because nothing trusts its verdict and make's flags cannot change its numbers.
# tools/prism/context-stats.py (stdlib-only, run by the locked interpreter with -I -B
# -S, so no .pth file runs and no third-party import works) reads transcripts under
# the caller's HOME and writes nothing. It spawns no child, so there is no env -i; it
# reads HOME, CLAUDE_CONFIG_DIR, CODEX_HOME, XDG_DATA_HOME and OPENCODE_DB from the
# environment.
# TREND and AGENT count only from the command line, so an ambient AGENT variable
# cannot narrow the report; MAKEFLAGS='AGENT=x' also reports that origin, and the
# recipe cannot tell. AGENT reaches the script as "$$AGENT", so make's quoting is not
# involved. FAIL-CLOSED: a missing interpreter or script fails, and any non-zero exit
# from the script becomes make's 2. Its own codes (ADR-0020) exist only when it is run
# directly, so its message line carries the meaning.
# Self-test: tools/prism/context-stats-gate-test.sh
override CONTEXT_STATS_PYTHON := .venv/bin/python
override CONTEXT_STATS := tools/prism/context-stats.py

context-stats: override SHELL := /bin/sh
context-stats: override .SHELLFLAGS := -c
context-stats:
	@$(if $(filter command line,$(origin TREND)),$(if $(filter-out x1,x$(TREND)),$(error context-stats: FAIL - TREND takes only the value 1 (ADR-0020))))
	@if [ ! -x "$(CONTEXT_STATS_PYTHON)" ]; then echo "$@: FAIL - $(CONTEXT_STATS_PYTHON) not found; install the locked dev tools: make dev" >&2; exit 1; fi; \
	if [ ! -f "$(CONTEXT_STATS)" ]; then echo "$@: FAIL - $(CONTEXT_STATS) not found" >&2; exit 1; fi; \
	$(if $(filter command line,$(origin TREND)),set -- "$$@" --trend;) \
	$(if $(filter command line,$(origin AGENT)),set -- "$$@" --agent "$$AGENT";) \
	"$(CONTEXT_STATS_PYTHON)" -I -B -S "$(CONTEXT_STATS)" "$$@"

# Session 1.36: what each agent CLI in tools/prism/agents.toml can do here (ADR-0023,
# ADR-0024): installed, version, flag drift against --help, login (ok, no or unknown),
# the enforcement level and any agent server on loopback. ADVISORY: not a verify stage,
# not a gate goal, not in CI, and no VERIFY_MARK; a start makes its own checks and
# never reads this verdict. tools/prism/agent-run.py (stdlib-only, run by the locked
# interpreter with -I -B -S) runs every vendor command sealed, with no network and its
# state read-only, so it makes no model call and writes only a temp dir it removes.
# FAIL-CLOSED: a missing interpreter or script fails, and any non-zero exit from the
# script becomes make's 2, so its message line carries the meaning.
# Self-test: tools/prism/agent-run-gate-test.sh
override AGENT_RUN_PYTHON := .venv/bin/python
override AGENT_RUN := tools/prism/agent-run.py

agents-check: override SHELL := /bin/sh
agents-check: override .SHELLFLAGS := -c
agents-check:
	@if [ ! -x "$(AGENT_RUN_PYTHON)" ]; then echo "$@: FAIL - $(AGENT_RUN_PYTHON) not found; install the locked dev tools: make dev" >&2; exit 1; fi; \
	if [ ! -f "$(AGENT_RUN)" ]; then echo "$@: FAIL - $(AGENT_RUN) not found" >&2; exit 1; fi; \
	"$(AGENT_RUN_PYTHON)" -I -B -S "$(AGENT_RUN)" check

# ForgeKit prism:cs:fix: safe lint fixes, then format, then both checks again.
# Never applies an unsafe fix. Exits non-zero if a finding with no safe fix
# remains (fix it by hand). Writes only the files ruff selects.
cs-fix:
	@$(RUFF_PIN_CHECK); \
	"$(RUFF)" check --fix-only --no-unsafe-fixes --ignore-noqa --no-cache --config $(RUFF_CONFIG) . && \
	"$(RUFF)" format --no-cache --config $(RUFF_CONFIG) . && \
	"$(RUFF)" check --no-fix --ignore-noqa --no-cache --config $(RUFF_CONFIG) . && \
	"$(RUFF)" format --check --no-cache --config $(RUFF_CONFIG) . >/dev/null && \
	echo "cs-fix: OK - safe fixes and formatting applied; make cs is clean"

# Once per clone (and after any pin change): sync .venv/ from uv.lock
# (ADR-0004). FAIL-CLOSED on a missing uv or any version but UV_VERSION; keep
# it in step with .github/workflows/verify.yml. --locked fails if uv.lock is
# stale; sync is exact (removes anything not locked); no project install,
# no Python downloads.
UV_VERSION := 0.13.1
# The pinned uv, found on PATH or at ~/.local/bin/uv, in $$uv; any other
# version fails. Shared by `dev` and the `audit` stage.
UV_PIN_CHECK = \
	uv="$$(command -v uv || true)"; \
	if [ -z "$$uv" ] && [ -x "$(HOME)/.local/bin/uv" ]; then uv="$(HOME)/.local/bin/uv"; fi; \
	if [ -z "$$uv" ]; then \
		echo "$@: FAIL - uv not found on PATH or in $(HOME)/.local/bin" >&2; \
		echo "$@: install the pin: pipx install uv==$(UV_VERSION)" >&2; \
		exit 1; \
	fi; \
	ver="$$("$$uv" --version 2>/dev/null | sed -n '1s/^uv \([^ ]*\).*/\1/p')"; \
	if [ "$$ver" != "$(UV_VERSION)" ]; then \
		echo "$@: FAIL - $$uv reports version '$$ver'; the pinned version is $(UV_VERSION)" >&2; \
		exit 1; \
	fi

dev:
	@$(UV_PIN_CHECK); \
	"$$uv" sync --locked --extra dev --no-install-project --no-python-downloads --python python3 && \
	echo "dev: OK - .venv synced from uv.lock (uv $(UV_VERSION), ruff $(RUFF_VERSION), import-linter $(IMPORTLINTER_VERSION), mypy $(MYPY_VERSION), pytest $(PYTEST_VERSION), coverage.py $(COVERAGE_VERSION), pip-audit $(PIP_AUDIT_VERSION), bandit $(BANDIT_VERSION), semgrep $(SEMGREP_VERSION), playwright $(PLAYWRIGHT_VERSION))"

# Once per clone: make git run the committed hooks in .githooks/
hooks:
	@git config core.hooksPath .githooks
	@echo "hooks: core.hooksPath = $$(git config --get core.hooksPath)"

# --- gate guard (Session 1.25, ADR-0012) ---------------------------------------
# When a goal is a gate target (verify, which is also the default goal,
# secrets-history, CI's history scan, or deploy, ORCHESTRATOR.md step n; ADR-0014),
# make must run it exactly as written.
# Each refusal below stops make with exit 2 before any recipe runs; each
# channel was measured to let a failing chain exit 0 or print the green line:
#   - the flags -n -t -q (nothing runs), -i (failures ignored), -k (stages run
#     past a failure) and -e (the environment replaces any variable), in any
#     spelling and whether given on the command line, in MAKEFLAGS or in
#     GNUMAKEFLAGS: make shows each as a letter of MAKEFLAGS' first word;
#   - --eval/-E: make code ahead of this file (.IGNORE: ignores every failure);
#     -*-eval-flags-*- lists them and nothing can blank it;
#   - a VAR=value from the command line or MAKEFLAGS (RUFF=..., HOME=...,
#     MAKEFLAGS=, which hides the flags) that no override here pins: every
#     variable whose origin is still "command line". SHELL and .SHELLFLAGS are
#     pinned above, so theirs are inert;
#   - another makefile read before this one: MAKEFILES set (or undefined or
#     overridden by the file it names), or more than this file in
#     MAKEFILE_LIST (a -f inside MAKEFLAGS is read first);
#   - a GNUmakefile or makefile here: plain `make verify` reads it instead of
#     this file, so it is refused even when this file was named with -f.
# A forged MAKECMDGOALS (from the environment, the command line or an eval)
# would hide the goal from this guard, so it is refused for every goal. The
# other goals (each stage run alone, security, cs-fix, dev, hooks, graph-install,
# graph-refresh) are diagnostics or utilities and keep make's features: the
# self-tests drive them with -n, --eval and inert overrides (ADR-0012 lists the
# reason for each; ADR-0015 for the graph targets). doctor is not a gate goal either,
# and its first recipe line refuses these same channels (ADR-0017).
# Not closable here (ADR-0012 residuals, all closed through the hook): -v/-h
# exit before make reads any makefile; -C and a planted GNUmakefile with plain
# `make` run another makefile; a -f makefile that hides itself is arbitrary
# make code, like an edit of this file. -o or -W naming a gate goal exits 0 with
# nothing run. deploy has no hook in front of it: ADR-0014 lists what stays open
# for it.
override GATE_GOALS := verify secrets-history deploy
override GATE_FLAGS := $(firstword -$(MAKEFLAGS))
ifeq ($(filter default undefined,$(origin MAKECMDGOALS)),)
$(error make: FAIL - MAKECMDGOALS was set from the $(origin MAKECMDGOALS), which would hide the goal from the gate guard; unset it (ADR-0012))
endif
override GATE_GOAL := $(if $(MAKECMDGOALS),$(firstword $(filter $(GATE_GOALS),$(MAKECMDGOALS))),verify)
ifneq ($(GATE_GOAL),)
override GATE_REFUSED := $(strip \
	$(foreach f,n i k q t e,$(if $(findstring $(f),$(GATE_FLAGS)),-$(f))) \
	$(if $(-*-eval-flags-*-),--eval) \
	$(foreach v,$(.VARIABLES),$(if $(filter command line,$(origin $(v))),$(v)=)) \
	$(if $(MAKEFILES)$(filter-out default,$(origin MAKEFILES)),MAKEFILES) \
	$(if $(filter-out 1,$(words $(MAKEFILE_LIST))),makefiles:[$(MAKEFILE_LIST)]) \
	$(wildcard GNUmakefile makefile))
ifneq ($(GATE_REFUSED),)
$(error $(GATE_GOAL): FAIL - refused: $(GATE_REFUSED). Run make $(GATE_GOAL) exactly as written: no -n/-i/-k/-q/-t/-e, no --eval, no VAR=value on the command line or in MAKEFLAGS, no MAKEFILES, no GNUmakefile or makefile beside the Makefile (AGENTS.md "Before committing"; ADR-0012))
endif
endif

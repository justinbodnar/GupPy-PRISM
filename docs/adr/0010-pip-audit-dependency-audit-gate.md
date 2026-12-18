---
id: "0010"
title: "Pip-audit dependency-audit gate"
status: accepted
notes: "Partially supersedes ADR-0004 §1 for the audit stage only: the stage runs the pinned uv (offline lock check and export) and reaches the network (OSV, PyPI) at commit time. Session 1.34 corrected lines 46 and 259: pip-audit 2.10.1 does not share pip's HTTP cache by default."
date: 2026-11-02
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0010: Pip-audit dependency-audit gate

- **Status:** Accepted
- **Date:** 2026-11-02
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.11 (line 18) wires the `audit` stage of `make verify` with pip-audit (dependency CVEs). Its ForgeKit counterpart is `prism:audit` (`composer audit --abandoned=report`), which also reports abandoned packages. Line 5 requires a comparison against ForgeKit (commit 8ba48d5) so no guardrail is lost, and a CLI self-test proving the gate blocks bad input.

ForgeKit's counterpart:

- **`composer.json`:** `"prism:audit": "@composer audit --abandoned=report"`, 8th of the 11 steps of `prism:verify`, after `prism:test` and before `prism:security`. It audits the installed `vendor/` (no `--locked`), dev packages included.
- **No audit config:** `config` has no `audit` key, so there is no ignore list. composer 2.9.5 would accept `audit.ignore`, `ignore-abandoned`, `ignore-severity`, `abandoned`, `block-insecure`, `block-abandoned` and `ignore-unreachable`, and reads `COMPOSER_AUDIT_ABANDONED` and `COMPOSER_NO_AUDIT` from the environment; ForgeKit neutralizes none of them.
- **`.githooks/pre-commit`:** runs `prism:verify` only when composer, php and `vendor/` exist; otherwise it warns and skips.
- **CI:** `.github/workflows/checks.yml` never runs the audit.
- **ADR-0014**, V10 row: "Partial — Composer dependency policy; `composer audit` not in any documented workflow | later". **ADR-0040** §4: stripe-php's advisories are "tracked by `composer audit` (`prism:audit`)".

Measured on 2026-11-02 (the dev host; host clock 2026-11-03 UTC):

- **ForgeKit's audit today**, on a scratchpad copy of its lock:
  - it finds 3 advisories and exits 1 (3 with `--abandoned=fail`);
  - it reports 2 abandoned packages, `sebastian/code-unit` and `sebastian/code-unit-reverse-lookup`, both transitive dependencies of phpunit;
  - offline with no cache it exits 100; offline with a warm cache it passes on cached data and only warns that it "may be out of date";
  - Packagist's advisory sources are `FriendsOfPHP/security-advisories` and `GitHub`.
- **The pin.** pip-audit 2.10.1 (2026-06-10, Apache-2.0) is the newest release; it is not yanked and `pypa/pip-audit` is not archived. The wheel's sha256 is `99ef3f600a317c1945f1e89e227ef26e1c2d618429b8bd3fa6f4f7c440c4611a`. `pip-audit --version` prints `pip-audit 2.10.1`.
- **Reading the locked set.** pip-audit cannot read `uv.lock`; it reads requirements files, `pyproject.toml`, an environment, or PEP 751 `pylock.*.toml` files (`--locked <dir>`, since 2.9.0).
  - `uv export --format pylock.toml` of the lock gives the 43 registry packages exactly, in 0.07 s, offline, and writes nothing else. The file name must be `pylock.toml`.
  - Requirements mode (`-r … --disable-pip`, with `--no-deps` or `--require-hashes`) **silently drops** any requirement whose marker is false on the host (`requirement.py`: a false marker is `continue`d, not skipped with a message). It audited 42 of 43: Windows-only `colorama` was dropped, and a Windows-only `requests==2.31.0` passed with exit 0. Pylock mode audits every entry whatever its marker, and that fixture blocks.
  - pip-audit with no source audits its own environment (`.venv`), not the lock.
- **Vulnerability service.** pip-audit's default (`pypi`) reads the PyPI JSON API, which serves the PyPA Advisory Database. OSV aggregates that and the GitHub Advisory Database.
  - On 12 old pins, OSV found 1 advisory that PyPI missed (pillow, CVE-2026-112902 / GHSA-xvh5-g6gv-559v), and missed none that PyPI found.
  - On the 43-package lock, OSV takes 7–12 s and PyPI about 1 s.
  - Both report the text fixture `requests==2.31.0` with PYSEC-2026-1872, PYSEC-2026-1873 and PYSEC-2026-2275 (aliases CVE-2024-47081, CVE-2024-35195, CVE-2026-25645), each listed twice in pip-audit's own count.
- **Failures exit 1, never 0.** These all end in a traceback and exit 1: a proxy on a closed port, a proxy answering CONNECT with 429 or 503, a hanging proxy (read timeout), and an OSV endpoint answering 429 or 503 (`ServiceError` is not caught by `_cli.py`). On the PyPI service a 404 becomes a skipped dependency, which `--strict` makes fatal. OSV answers `{}` for an unknown name.
- **Cache.** By default pip-audit 2.10.1 does not share pip's HTTP cache: all three services call `caching_session` with `use_pip` false, so it uses `$XDG_CACHE_HOME/pip-audit` (measured in Session 1.33), and it may delete `~/.pip-audit-cache`. PyPI JSON responses carry `cache-control: max-age=900`: a warm cache answered offline, and **one swapped cache entry made the vulnerable fixture pass with exit 0, even online**. OSV queries are POSTs and are not cached.
- **Environment and config.** pip-audit reads no config file; its only suppression is `--ignore-vuln`. Since 2.8.0 it reads `PIP_AUDIT_FORMAT`, `PIP_AUDIT_VULNERABILITY_SERVICE`, `PIP_AUDIT_OSV_URL`, `PIP_AUDIT_DESC`, `PIP_AUDIT_PROGRESS_SPINNER`, `PIP_AUDIT_OUTPUT` and `PIP_AUDIT_LOGLEVEL`. Each of these made the bare tools pass or misroute:
  - `PIP_AUDIT_VULNERABILITY_SERVICE=osv` plus `PIP_AUDIT_OSV_URL=<a fake server answering {}>` passed the vulnerable fixture; explicit `-s`/`--osv-url` flags win;
  - `REQUESTS_CA_BUNDLE` and `CURL_CA_BUNDLE` reach TLS verification (an empty bundle gives an SSLError), so a custom CA behind a proxy could forge answers; `SSL_CERT_FILE` has no effect on pip-audit but does on stdlib `ssl`;
  - a fake `pip_audit` on `PYTHONPATH` passed;
  - `UV_PROJECT` silently exported another project's lock.
- **PEP 792** (Final; the canonical "Project status markers" spec and the Simple API, JSON version 1.4):
  - The markers are `active` (the default when none is given), `archived`, `quarantined` (unsafe, for example malware; files withheld) and `deprecated`.
  - The JSON Simple API (`Accept: application/vnd.pypi.simple.v1+json`) carries the marker as `project-status.status`. The PEP's prose says `.state`, but its example, the canonical spec and PyPI use `status`.
  - PyPI serves `api-version` 1.4 and `{"status": "active"}` for each of the 43 locked projects (0.9 s with 8 threads); `typed-ast` answers `{"status": "archived"}`.
  - No tool reports it: pip-audit 2.10.1 has no such code, pip 26.3's NEWS has no mention, and uv 0.13.1 locks the archived `typed-ast` without a warning.
- **Cooldown.**
  - Without one, `uv lock` would have added pip 26.3 and filelock 4.2.7 (both uploaded that day), platformdirs 4.14.3, msgpack 1.2.4 and certifi 2026.10.23.
  - A one-off `uv lock --exclude-newer <date>` is written into the lock, and later flagless `--locked`/`--check` runs then treat the lock as stale.
  - `[tool.uv] exclude-newer = "2 weeks"` stores `exclude-newer-span = "P2W"` and no absolute date. `uv sync --locked` and `uv lock --check` pass, but `uv export --locked --no-config` fails, because `--no-config` ignores `[tool.uv]`.
  - `exclude-newer-package = { <name> = false }` lifts the cooldown for one package (it moved certifi to 2026.10.23).
- **Freshness.** `uv lock --check --offline --no-cache` passes a fresh lock at once. It fails (exit 1) for every stale variant tried: an added dependency, a loosened pin, a changed pin, a changed span or `prerelease`, a planted project `uv.toml`, and `UV_EXCLUDE_NEWER`. A user-level `uv.toml` cannot change the result, because project config wins. `uv export --frozen --no-config` of a stale lock exits 0 and silently omits the new dependency.
- **The current lock** (after this change) has 0 advisories on OSV, and all 43 projects are `active`.

## Decision

### 1. Tool, pin and install

- pip-audit **2.10.1**, an exact pin in the `pyproject.toml` `dev` extra, locked in `uv.lock` and installed by `make dev` (ADR-0004). `PIP_AUDIT_VERSION` in the `Makefile` is the run-time pin.
- uv stays pinned at 0.13.1 (`UV_VERSION`). The `UV_PIN_CHECK` macro, `dev`'s lookup and version check moved verbatim, now serves both `dev` and `audit`.

### 2. Cooldown

`[tool.uv] exclude-newer = "2 weeks"` in `pyproject.toml`: `uv lock` resolves only releases uploaded at least two weeks before it runs, and `uv.lock` records the span `P2W`. The real `uv lock` ran at 2026-11-03T03:33:23Z: 21 → 44 packages, none removed or changed. Age of each package's earliest file at that moment (new packages marked ✚):

| Package | Version | Age (days) |
|---|---|---|
| ast-serialize | 0.13.1 | 17.1 |
| boolean-py ✚ | 5.0 | 578.7 |
| cachecontrol ✚ | 0.14.4 | 354.0 |
| certifi ✚ | 2026.10.19 | 14.0 |
| charset-normalizer ✚ | 3.5.2 | 34.0 |
| click | 8.5.0 | 68.6 |
| colorama | 0.4.6 | 1470.0 |
| coverage | 7.16.2 | 36.6 |
| cyclonedx-python-lib ✚ | 11.12.0 | 81.8 |
| defusedxml ✚ | 0.7.1 | 2065.7 |
| filelock ✚ | 4.2.4 | 15.1 |
| grimp | 3.17 | 59.7 |
| idna ✚ | 3.20 | 46.6 |
| import-linter | 2.15 | 59.5 |
| iniconfig | 2.3.1 | 27.2 |
| librt | 0.16.0 | 35.1 |
| license-expression ✚ | 30.4.4 | 468.7 |
| markdown-it-py | 4.2.0 | 179.6 |
| mdurl | 0.1.2 | 1541.6 |
| msgpack ✚ | 1.2.3 | 35.0 |
| mypy | 2.4.0 | 32.3 |
| mypy-extensions | 1.1.0 | 559.5 |
| packageurl-python ✚ | 0.17.6 | 343.5 |
| packaging | 26.3 | 90.4 |
| pathspec | 1.1.1 | 190.1 |
| pip ✚ | 26.2.1 | 90.2 |
| pip-api ✚ | 0.0.35 | 55.3 |
| pip-audit ✚ | 2.10.1 | 145.2 |
| pip-requirements-parser ✚ | 32.0.1 | 1412.5 |
| platformdirs ✚ | 4.13.5 | 15.1 |
| pluggy | 1.7.0 | 18.7 |
| py-serializable ✚ | 2.1.0 | 469.7 |
| pygments | 2.21.0 | 77.8 |
| pyparsing ✚ | 3.3.3 | 43.3 |
| pytest | 9.1.1 | 136.7 |
| requests ✚ | 2.34.2 | 172.3 |
| rich | 15.0.0 | 204.8 |
| ruff | 0.17.1 | 18.5 |
| sortedcontainers ✚ | 2.4.0 | 1996.2 |
| tomli ✚ | 2.5.0 | 26.6 |
| tomli-w ✚ | 1.2.0 | 656.6 |
| typing-extensions | 4.16.0 | 123.8 |
| urllib3 ✚ | 2.8.0 | 48.3 |

(`guppy-prism` 0.1.0 is the project itself, on no index.)

### 3. The stage

`make audit` (chain position 9 of 11, unchanged). Each step fails the stage on its own:

1. **Scrub:** every `PIP_*`, `UV_*` and `PYTHON*` variable is unset, and so are `REQUESTS_CA_BUNDLE`, `CURL_CA_BUNDLE`, `SSL_CERT_FILE` and `SSL_CERT_DIR`; `PYTHONDONTWRITEBYTECODE=1`. Proxies are kept: with the CA variables unset, a proxy can only block, which fails the stage.
2. **Pins:** `UV_PIN_CHECK`; `.venv/bin/pip-audit` must exist and print `pip-audit 2.10.1`; `.venv/bin/python` and the checker must exist.
3. **Freshness:** `uv lock --check --offline --no-cache --no-python-downloads`. A missing lock, or one stale against `pyproject.toml`, fails.
4. **Export:** `uv export --format pylock.toml --frozen --all-extras --all-groups --no-emit-project --no-config --offline --no-cache --no-python-downloads` into a `mktemp -d` directory that an `EXIT` trap removes.
5. **Audit:** `pip-audit --locked --strict --vulnerability-service osv --osv-url https://api.osv.dev/v1/query --format json --output <tmp>/report.json --desc off --aliases on --progress-spinner off --timeout 15 --cache-dir <tmp>/cache <tmp>/lock`. The exit status is recorded, never trusted alone.
6. **Report:** `audit-check.py report` (§5).
7. **Status:** `audit-check.py status` against `https://pypi.org/simple/` (§5).

Steps 6 and 7 always both run, so one pass reports everything. `--strict` is defense in depth: no unversioned entry can reach pip-audit, because the checker rejects every non-registry source.

### 4. Vulnerability service: OSV only

OSV covers the PyPA Advisory Database and the GitHub Advisory Database, as ForgeKit's Packagist feed covers GitHub's. The service and its URL are on the command line, and the environment cannot change them.

### 5. The checker

`tools/prism/audit-check.py` is stdlib-only, mode 100644, with no shebang. It is run by `.venv/bin/python -I -B`, and is a custom build approved under PRISM.md standing instruction 3: no tool reports PEP 792 status, and none checks pip-audit's report against `uv.lock`. Exit status: 0 pass, 1 fail, 2 usage.

- **The locked set** (both phases):
  - exactly one root project (source `editable` or `virtual` = `"."`), which is not audited;
  - every other package pinned from `https://pypi.org/simple` with a version.
  - Any other source (git, path, URL, another index) fails as "cannot be audited by name and version", and so does a lock that pins nothing.
- **`report`:**
  - pip-audit's report must cover exactly the locked set: nothing missing, nothing extra, no skipped package;
  - each advisory is listed once (`advisory: <pkg> <ver>  <id>  aliases: …  fix: …`) and fails;
  - a missing or unreadable report, or an exit status that disagrees with it, means the audit did not finish, and fails.
- **`status`:**
  - one GET per locked project, 8 at a time, 15 s timeout, system trust store;
  - it requires HTTP 200, no redirect, the JSON Simple API content type, valid JSON, API version 1.4 or a later 1.x, and the project's own name;
  - `active`, or no status at all (the spec's default), passes;
  - `archived`, `deprecated`, `quarantined`, any other value, and any response that cannot be verified fail.
- There are no pytest tests: `tools/prism/coverage.ini` measures `src/` only. As with ADR-0006, ADR-0007 and ADR-0008, the self-test covers the checker, and the `cs` and `types` gates check it.

### 6. PEP 792: block, stricter than ForgeKit

Any non-active or unknown status blocks, where ForgeKit only reports. That includes `archived`, which means no future security fixes; `deprecated`; and `quarantined`, which means unsafe and ties to ASVS V10 "Malicious Code".

### 7. No ignore list, no baseline

- `--ignore-vuln` is never passed, pip-audit reads no config file, and the environment is scrubbed, so nothing silences an advisory or a status.
- The remedy is to upgrade or replace the package (`uv lock --upgrade-package <name>`), or to supersede this ADR.
- A fix younger than the cooldown needs an approved `exclude-newer-package = { <name> = false }` entry in `pyproject.toml`.

### 8. CI

`.github/workflows/verify.yml` is unchanged:

- `make dev` already installs the lock, pip-audit included;
- pipx puts uv on `PATH`, where `UV_PIN_CHECK` looks first;
- the runner already reaches PyPI, and OSV needs no key or secret;
- the stage adds about 13 s against `timeout-minutes: 10`.

### 9. Self-test

`tools/prism/audit-gate-test.sh` (mode 100755) runs on demand and is not chained into `make verify`. It runs the real recipe against throwaway text-only fixtures: a `pyproject.toml` and a hand-written `uv.lock` carrying the `P2W` span, a copy of the checker, and `.venv` pointing at the real one. Nothing is ever installed. Each blocked trick has a bare-tool companion proving it is load-bearing. Its cases:

- **Config shape:** the pins agree; the cooldown; the recipe's fixed flags; no `--ignore-vuln`.
- **Blocking:**
  - `requests==2.31.0` blocks (CVE-2024-35195), and a clean lock passes;
  - a vulnerable package behind a false `win32` marker blocks (companion: requirements mode passes it);
  - so does one only in an optional extra, and one only in a dependency group (companions: exports without `--all-extras` / `--all-groups` omit them);
  - a stale lock blocks (companion: the frozen export exits 0 and omits the new dependency);
  - a missing lock fails;
  - non-PyPI sources, a missing version, zero or two roots, a version-2 lock and a garbled lock fail.
- **Project status:**
  - a local fake index: `active`, an absent status and API 1.5 pass. `archived`, `deprecated`, `quarantined`, an unknown value, API 1.3 and 2.0, HTML, HTTP 500 and 404, malformed JSON, a wrong name, a redirect and a timeout fail. Malformed index URLs are usage errors;
  - live: `typed-ast`, archived on PyPI, blocks the real recipe. If PyPI ever changes that, the case fails as a stale fixture; it never skips.
- **Fail-closed:**
  - the service unreachable, rate-limited (429), erroring (503), dropping the connection, or never answering;
  - pip-audit missing, or reporting a wrong or empty version; uv missing or wrong; the interpreter or the checker missing;
  - a report with a locked package dropped;
  - every report inconsistency (checker-level).
- **Environment:**
  - `PIP_AUDIT_VULNERABILITY_SERVICE` (`osv`, `pypi`, `esms`) with `PIP_AUDIT_OSV_URL` pointing at a fake clean OSV still blocks (companion: bare pip-audit passes);
  - a recording wrapper proves that no `PIP_*` variable reaches pip-audit, that its argv carries the pinned service and URL, and that `PIP_AUDIT_OUTPUT` writes nothing;
  - the CA variables are inert (companions: SSLError, `CERTIFICATE_VERIFY_FAILED`);
  - a fake `pip_audit` on `PYTHONPATH` is inert (companion: it runs);
  - `UV_PROJECT` is inert (companion: bare uv follows it); `UV_FROZEN`, `UV_LOCKED` and `UV_NO_CONFIG` cannot pass a stale lock; `UV_EXCLUDE_NEWER`, `UV_NO_CONFIG` and `UV_CACHE_DIR` cannot make the gate flaky;
  - a poisoned pip cache is ignored (companion: it hides the advisory from bare pip-audit).
- **No writes:** nothing under an empty `HOME`, an empty `TMPDIR` after every run, and an unchanged fixture.
- **Real tree:** `make audit` passes, the worktree is unchanged, and the temp dir is removed.

### 10. Mapping against ForgeKit

| ForgeKit (8ba48d5) | GupPy |
|---|---|
| `prism:audit` = `composer audit` | `make audit` = pip-audit 2.10.1 over a pylock export of `uv.lock` |
| Audits the installed `vendor/` | Stricter: the committed lock, every package, all extras and groups, every platform marker |
| Dev packages included | Kept: `--all-extras --all-groups` |
| An advisory exits 1 | Kept: any advisory blocks |
| Packagist feed (FriendsOfPHP + GitHub) | Kept in coverage: OSV (PyPA + GitHub), pinned on the command line |
| `--abandoned=report` (the lock's `abandoned` flag) | Stricter: PEP 792 status from the live Simple API; any non-active or unknown status blocks |
| 8th of 11, after test, before security | Kept: 9th of 11, after `test`, before `security-gate` |
| The hook skips `prism:verify` without the toolchain | Stricter: the hook always runs `make verify`; a missing or wrong tool fails |
| CI never audits | Stricter: CI's `make verify` audits |
| Offline without cache: exit 100 | Kept: an unreachable or failing service fails |
| Offline with a warm cache: passes on stale data | Stricter: a fresh, empty cache on every run |
| No `config.audit` ignores set | Kept, stricter: no `--ignore-vuln`, and pip-audit has no config file |
| `COMPOSER_AUDIT_ABANDONED` and `COMPOSER_NO_AUDIT` not neutralized | Stricter: `PIP_*`, `UV_*`, `PYTHON*` and the CA variables are scrubbed |
| composer not version-pinned | Stricter: hard `PIP_AUDIT_VERSION` and `UV_VERSION` checks |
| No minimum release age | Stricter: a two-week cooldown, plus `uv lock --check` |
| No self-test | Stricter: `tools/prism/audit-gate-test.sh` |
| ADR-0014 V10: "not in any documented workflow" | Adapted: documented in `AGENTS.md`, the `Makefile`, CI and this ADR; `quarantined` covers malicious code. GupPy has no ASVS ADR (a downstream picks its standard) |
| ADR-0040 relies on `prism:audit` for stripe-php | Kept as a principle: every locked package, future runtime dependencies included, is audited |

GupPy is deliberately stricter than ForgeKit: it audits the lock, not an install, on every platform; it blocks on project status; it fails closed offline and on any service error; it uses no cache; it scrubs the environment; it pins its tools; it enforces a cooldown; CI runs it; and it has a self-test.

## Consequences

- **The network is on the commit path.** Every commit queries OSV and the PyPI Simple API, so an offline host cannot commit. For the audit stage only, this partially supersedes ADR-0004 §1 ("uv and the network are never on the commit path"): the stage runs the pinned uv, offline, to check and export the lock.
- **The gate can turn red with no repo change.** A new advisory or a status change upstream blocks every commit until the package is upgraded or replaced. ForgeKit's own audit is red today with 3 advisories.
- **The phpunit-style risk.** ForgeKit's two abandoned packages are transitive dependencies of phpunit. Under this ADR, a tool whose dependency is archived blocks every commit. The three remedies are:
  - upgrade the tool to a release that drops the dependency;
  - replace the tool;
  - write a superseding ADR.
- **The cooldown delays fixes.** A security fix younger than two weeks resolves only through an approved `exclude-newer-package = { <name> = false }` entry. Every pin bump must name a release at least two weeks old, or `uv lock` cannot resolve it.
- **Changing the pin** means editing `pyproject.toml`, re-running `uv lock` and editing `PIP_AUDIT_VERSION`, all approval-gated. Re-run the self-test after a bump: its expected messages are pip-audit 2.10.1's and uv 0.13.1's.
- **Live fixtures.** The self-test's case 11 depends on `typed-ast` staying archived. When it fails as a stale fixture, pick another archived project.
- **Measured cost on the dev host:** `make audit` takes about 13 s over the 43-package lock (most of it OSV); the self-test takes about 1 min 45 s.
- **Reconsider if:**
  - pip-audit or uv starts reporting PEP 792 status (the status leg could go);
  - `uv audit` leaves preview and covers OSV, status and fail-closed behavior;
  - the OSV round trips become a burden (OSV has a batch API that pip-audit does not use);
  - a downstream needs offline commits.

## Alternatives considered

- **The PyPI service (pip-audit's default):** about 1 s, but it misses GitHub-only advisories (measured), a guardrail ForgeKit's feed had.
- **PyPI and OSV together:** two network dependencies, and measured to add nothing over OSV.
- **A requirements.txt export:** it drops marker-false packages unaudited (measured).
- **Auditing `.venv` (pip-audit's default source):** it audits what is installed, not what is committed.
- **pip-audit's default cache:** `$XDG_CACHE_HOME/pip-audit`, which outlives a run and which a single swapped entry poisoned (measured).
- **Report-only status (ForgeKit):** rejected by the human; quarantined and archived dependencies deserve a block.
- **A one-off `uv lock --exclude-newer <date>`:** it makes the lock look stale to every later flagless check.
- **`uv export --locked --no-config`:** it fails once `[tool.uv]` exists; `--frozen` plus a separate `uv lock --check` keeps the freshness check.
- **`uv audit`:** a preview feature in uv 0.13.1.
- **An ignore list or baseline:** nothing to record, and ForgeKit had none.
- **Inline Python in the Makefile for the checks:** nothing lints or type-checks it (ADR-0007's reasoning).

## AI assistant note (do not delete)

This ADR governs behavior; it is not where you add new module-API documentation,
and the module's `README.md` is not where it goes either. Do not add any of these
H2 sections to `src/<module>/README.md`:

- `## Allowed Module Interface` — query the code-graph tool instead.
- `## Allowed Dependencies` — encoded in `tools/prism/importlinter.ini`.
- `## Known Callers` — query the code-graph tool instead.
- `## Subscribed Events` — graph-discoverable; the event envelope contract lives in an ADR.

Load-bearing semantic invariants (write-only, append-only, never-throws, no-PII,
idempotency, ordering) belong in the module README's `## Hard Rules` section.
The `readme-sections` gate (run by `make verify`) fails the commit if any of the
four headers above appear in a module README.

## References

- ForgeKit-PRISM commit 8ba48d5: `composer.json` (`prism:audit`, `prism:verify`, `config`), `composer.lock`, `.githooks/pre-commit`, `.github/workflows/checks.yml`, `docs/adr/0014-adopt-owasp-asvs-level-2-as-security-baseline.md`, `docs/adr/0040-stripe-hosted-checkout-and-billing-portal.md`, `src/Payments/README.md`; composer 2.9.5 (`composer audit --help`, `Composer/Advisory/Auditor.php`); the Packagist security-advisories API.
- `docs/ROADMAP.md` lines 5 and 18 (Session 1.11); Sessions 1.12, 1.18 and 1.24.
- pip-audit 2.10.1: the PyPI release page, the GitHub release `v2.10.1`, `CHANGELOG.md`, `README.md`, and in the sdist `pip_audit/_cli.py`, `_cache.py`, `_service/osv.py`, `_service/pypi.py`, `_dependency_source/pylock.py` and `_dependency_source/requirement.py`.
- PEP 792, "Project status markers in the simple index"; the PyPA specifications "Project status markers" and "Simple repository API" (JSON, API version 1.4).
- Warehouse `docs/user/api/json.md` (the `vulnerabilities` field and the PyPA Advisory Database); OSV (`https://api.osv.dev/v1/query`).
- uv 0.13.1: `uv export --help`, `uv lock --help` (`--check`, `--exclude-newer`), `CHANGELOG.md`; `[tool.uv]` `exclude-newer`, `exclude-newer-package`.
- pip 26.3 `NEWS.rst`.
- [ADR-0004](0004-ruff-code-style-gate-and-uv-dev-tools.md): Ruff code-style gate and uv dev-tool install model.
- [ADR-0006](0006-readme-sections-doc-structure-gate.md): Readme-sections doc-structure gate.
- [ADR-0007](0007-mypy-type-check-gate.md): Mypy type-check gate.
- [ADR-0008](0008-pytest-test-gate-and-coverage-floor-ratchet.md): Pytest test gate and coverage-floor ratchet.
- [ADR-0009](0009-gitleaks-secret-scanning-gate.md): Gitleaks secret-scanning gate.
- `tools/prism/audit-check.py`, `tools/prism/audit-gate-test.sh`, `Makefile` (`audit`, `UV_PIN_CHECK`, `dev`), `pyproject.toml`, `uv.lock`, [`src/MODULES-README.md`](../../src/MODULES-README.md), `AGENTS.md`.

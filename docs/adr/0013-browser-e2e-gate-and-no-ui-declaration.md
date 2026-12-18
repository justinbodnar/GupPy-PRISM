---
id: "0013"
title: "Browser end-to-end gate and the no-UI declaration"
status: accepted
notes: "Extends ADR-0004 §1: in activated mode a browser build is downloaded outside uv.lock and pinned by the locked playwright's revision plus a sha256 the declaration records. Amends the ADR-0012 self-test (hook-gate-test.sh: a playwright pin reader and stub, and the expected e2e line), as the human approved."
date: 2026-11-03
deciders: [Justin Bodnar]
governs: [all]
---

# ADR-0013: Browser end-to-end gate and the no-UI declaration

- **Status:** Accepted
- **Date:** 2026-11-03
- **Deciders:** Justin Bodnar

## Context

`docs/ROADMAP.md` Session 1.14 (line 21) wires the last stage of `make verify`, the e2e gate, with playwright-python. It is project-specific: the base repo has no UI, so there the stage runs no spec and launches no browser. It must still be the real, fail-closed harness a downstream activates by adding a UI and specs. Line 5 requires a comparison against ForgeKit (commit 8ba48d5) and a CLI self-test proving the gate blocks bad input.

**ForgeKit's counterpart is not Playwright.**

- **`tools/prism/e2e-check.php`** drives Symfony Panther: headless Google Chrome through chromedriver, under PHPUnit. ADR-0050 rejected Playwright to keep tests in PHPUnit and avoid a Node toolchain.
- **Its "mismatched browser" rule** compares Chrome's major version with chromedriver's (`e2e-check.php:181-187`). Nothing in the repo pins either: Chrome is an apt package held with `apt-mark hold`, chromedriver comes from a Chrome-for-Testing zip with no checksum, and the recorded version (152.0.7977.75) is documentation only.
- **The golden path** (`tests/E2e/AnonymousGoldenPathTest`) walks home → login form → a protected route that bounces. **The error path** (`ErrorPathTest`) is the themed 404. Both run under two URL base paths, root and `/subdir` ("both mounts", ADR-0036).
- **Network-free by construction:** a dead proxy, `--proxy-server=127.0.0.1:9` with loopback bypassed.
- **Measured gaps:**
  - an empty suite passes (`failOnEmptyTestSuite` is false), and skipped tests pass;
  - the whole parent environment is inherited, so `PANTHER_EXTERNAL_BASE_URI` skips the local server;
  - an untracked `phpunit.e2e.xml` silently beats the committed `.dist`;
  - Panther ignores `PANTHER_CHROME_DRIVER_BINARY`, so the version-checked driver and the launched driver can differ;
  - there are no timeouts, and CI never runs e2e;
  - the self-test (6 checks) asserts exit codes only.

Measured on 2026-11-03 on the dev host (Ubuntu 26.04.1, CPython 3.14.4, glibc 2.43, x86_64).

- **The pin.** playwright 1.64.0 (first upload 2026-10-13T23:35:20Z, `Apache-2.0`) is the newest release at least two weeks old.
  - It ships 8 `py3-none-<platform>` wheels and no sdist, and it carries `py.typed`.
  - It bundles Node 24.21.0 and the driver playwright-core `1.64.0-beta-1791568591000`: tag v1.64.0 plus three cherry-picks outside the registry, the CLI and `browsers.json`.
  - 1.64.1 (2026-10-22) bundles Node 24.22.1, which "distrusts the compromised eMudhra intermediate CAs" for the driver's own TLS (browser downloads, `connect_over_cdp` to `wss://`). It clears the cooldown on 2026-11-05.
- **The browser pin.** `browsers.json` in the wheel pins `chromium-headless-shell` to revision 1248 (Chrome Headless Shell 156.0.8078.4).
  - `playwright install --dry-run --only-shell chromium` prints `Chrome Headless Shell 156.0.8078.4 (playwright chromium-headless-shell v1248)` with `Install location:` `<PLAYWRIGHT_BROWSERS_PATH>/chromium_headless_shell-1248`. It downloads and writes nothing (measured under `bwrap --unshare-net`, read-only root).
  - `playwright --version` prints `Version 1.64.0` in 0.38 s, offline.
- **The download has no integrity check.** The driver checks only HTTP 200 and Content-Length (`oopDownloadBrowserMain.ts:64-93`). It follows redirects to any host (`utils/network.ts:82-86`), and yauzl does not check zip CRCs.
  - The install writes empty `INSTALLATION_COMPLETE` and `DEPENDENCIES_VALIDATED` markers into the build.
  - A launch rewrites `DEPENDENCIES_VALIDATED` after 30 days unless `PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS` is set.
  - The one-time download for this session went into the session scratchpad only, never `.venv/ms-playwright` or `~/.cache`. It was 120 MiB for the headless shell (273 MB unpacked, 289 regular files, no symlinks), plus 2.2 MiB for ffmpeg, and took 28.6 s.
- **Channels the bare tools obey:**
  - **Python package:**
    - `PLAYWRIGHT_NODEJS_PATH` swaps the node that runs the driver;
    - `get_driver_env()` copies the whole environment into the driver, so `NODE_OPTIONS=--require=<js>` injects code into it (measured);
    - `DEBUGP` prints every protocol message;
    - `INTERNAL_PW_GREENLET_DEBUG` traces greenlets.
  - **Driver:**
    - `PWDEBUG` (headed mode, Inspector, pause) and `SELENIUM_REMOTE_URL` (every Chromium `launch()` goes to a hub);
    - `PLAYWRIGHT_BROWSERS_PATH` and `PLAYWRIGHT_HOST_PLATFORM_OVERRIDE`, which move or rename the build;
    - `PLAYWRIGHT_*DOWNLOAD_HOST`, `PLAYWRIGHT_SKIP_*` and `PW_VERSION_OVERRIDE`;
    - `DEBUG` with `DEBUG_FILE` (writes a log file; measured with `pw:browser*`), and `CI`.
  - **Hidden aliases.** Every name the driver reads through `getFromENV` also matches `npm_config_<lowercase>` and `npm_package_config_<lowercase>` (`packages/utils/env.ts:17-31`). `npm_config_playwright_browsers_path=/nonexistent` moved the build lookup (measured), so a scrub by name would miss it.
  - **pytest:** `PYTEST_ADDOPTS=-k …` deselected every spec, a rootdir `pytest.ini` did the same, and `conftest.py` hooks dropped specs (all measured with bare pytest). In JUnit, a skip or an xfail is `<skipped>`, a strict XPASS is `<failure>`, and a collection skip is `<skipped message="collection skipped">`. An explicit file argument bypasses `python_files` (`_pytest/python.py:197`).
- **bandit** (all severities, ADR-0011) blocks every stdlib XML parser (B405 to B409) in every scope. `bandit-tools.toml` is another gate's file. `html.parser` is not blacklisted.
- **The test stage** (`tools/prism/pytest.ini`, `testpaths = tests`, default `python_files`) would collect any `tests/**/test_*.py`. ADR-0008 left "the e2e split" to this session.
- **The cross-gate effect.** `tools/prism/hook-gate-test.sh` (ADR-0012) expected the stub's line `e2e: not wired yet` and had no playwright stub. The human approved a minimal edit of it.

## Decision

### 1. Pins, lock and install

- **The pin.** `playwright==1.64.0` is an exact pin in the `pyproject.toml` `dev` extra, locked in `uv.lock` and installed by `make dev` (ADR-0004). `PLAYWRIGHT_VERSION` in the `Makefile` is the run-time pin.
- **The lock run.** The real `uv lock` (uv 0.13.1) ran at 2026-11-03T19:41:52Z: 48 → 51 packages, none removed or changed, resolution markers unchanged. typing-extensions 4.16.0 was already locked. Each new package's age, from its earliest file in `uv.lock`:

  | Package | Version | Files locked | Age (days) | License |
  |---|---|---|---|---|
  | playwright | 1.64.0 | 8 wheels | 20.8 | Apache-2.0 |
  | pyee | 14.0.0 | 1 wheel + sdist | 82.6 | MIT |
  | greenlet | 3.5.6 | 59 wheels + sdist | 50.2 | MIT AND PSF-2.0 |

  OSV lists no advisory for any of them, and each is PEP 792 `active` (ADR-0010).
- **The next bump is 1.64.1** (Node 24.22.1, which distrusts the compromised eMudhra intermediates). It is due once it clears the cooldown on 2026-11-05: edit the pin and `PLAYWRIGHT_VERSION`, re-lock, and in activated projects reinstall the build and record its digest (§5).
- **The base repo pins the package and downloads no browser.** It needs no network on the commit path in either mode.

### 2. The declaration and what "has a UI" means

`tools/prism/e2e.toml` is the committed, approval-gated statement of whether the project serves a browser UI. It is the only way the stage passes without running specs.

- **Schema.** Exactly one table, `[e2e]`, and `ui` is a TOML boolean.
  - `ui = false` allows no other key.
  - `ui = true` requires exactly these keys:
    - `server`: 1 to 32 non-empty strings, an argv with no shell. The only placeholders are `{python}` (the locked interpreter) and `{port}`;
    - `ready_path`: `/` plus at most 255 printable characters, no space;
    - `ready_timeout`: an integer from 1 to 300;
    - `run_timeout`: an integer from 1 to 3600 (never a boolean);
    - `[e2e.browser_sha256]`: `x86_64` and/or `aarch64` mapped to 64 lowercase hex characters.

  Anything else fails, and every problem is listed.
- **The tripwire.** The tree shows a UI when `git ls-files -c -o --exclude-standard` (with the hook's `GIT_INDEX_FILE`) lists any of these:
  - **U1:** any path under `tests/e2e/`.
  - **U2:** a file under `src/` with a suffix a browser renders or runs: `.html .htm .xhtml .css .js .mjs .cjs .jsx .ts .tsx .vue .svelte`.
  - **U3:** a Python file under `src/` that imports a web-serving module. The match is on the dotted import name or any submodule, and `from http import server` counts. The modules:
    - stdlib: `http.server`, `wsgiref.simple_server`;
    - frameworks and app servers: `aiohttp.web`, `bottle`, `cherrypy`, `django`, `falcon`, `fastapi`, `flask`, `litestar`, `pyramid`, `quart`, `sanic`, `starlette`, `tornado.web`, `tornado.httpserver`, `twisted.web`, `werkzeug`, `gunicorn`, `hypercorn`, `uvicorn`, `waitress`;
    - Python-first browser UIs: `dash`, `gradio`, `nicegui`, `panel`, `reflex`, `shiny`, `solara`, `streamlit`.

  A `src/` Python file that cannot be parsed fails closed.
- **Narrow on purpose.**
  - `tests/`, `tools/` and `docs/` never count: a test may start an `http.server`.
  - Template engines, `.j2` files, images and HTTP clients (`http.client`, `requests`, bare `aiohttp`) do not count either, because each has common uses without a UI.
  - Dynamic imports cannot hide U3, because `prism-dynamic-import` blocks them in `src/` (ADR-0011).
  - On the base tree U1 = U2 = U3 = 0.
- **A tripwire, not a proof.** The declaration is the human's attestation. There is no exemption list: changing the definition is an approved edit of the checker's constants and of this ADR.
- **`ui = false`** fails on any U1–U3 finding, listing each one. Otherwise the stage prints that no spec ran and no browser was launched, and nothing else runs.

### 3. The stage and the checker

- **The `e2e` stage** stays at chain position 11 of 11, and its first recipe line is still `@$(VERIFY_MARK)` (ADR-0012).
  - Every variable is `override`: `PLAYWRIGHT_VERSION`, `PLAYWRIGHT`, `E2E_PYTHON`, `E2E_PYTEST`, `E2E_CHECK`, `E2E_BROWSERS`. The target pins `SHELL` and `.SHELLFLAGS`, as `security-gate` does.
  - The recipe creates one `mktemp -d` directory (`home/`, `tmp/`) that an `EXIT` trap removes.
  - It runs `.venv/bin/playwright --version` under `env -i` and requires `Version 1.64.0`, on both paths.
  - It requires the interpreter, the checker and git on `PATH`.
  - It runs the checker under `env -i`, passing `GIT_INDEX_FILE` through when set.
  - On success the Makefile prints `e2e: OK - playwright 1.64.0: tools/prism/e2e.toml holds (ADR-0013)`, under the checker's own line saying which path ran.
- **`tools/prism/e2e-check.py`** is stdlib-only, mode 100644, with no shebang, and is run by `.venv/bin/python -I -B`. It is a custom build approved under PRISM.md standing instruction 3: no tool validates the declaration, runs the tripwire, verifies a browser build against a recorded digest, runs a server's lifecycle, or turns pytest's results into "none failed, skipped, xfailed or left unrun".
  - **Modes:** `gate TMP GIT PLAYWRIGHT PLAYWRIGHT_VERSION PYTEST PYTEST_VERSION BROWSERS`, and `digest PLAYWRIGHT BROWSERS`, which prints the line an activated declaration records.
  - **Exit status:** 0 pass, 1 fail, 2 usage.
  - **Child environments.** Every child gets an environment built from nothing: `PATH` (the venv's `bin`, `/usr/bin`, `/bin`); `HOME`, `XDG_CACHE_HOME` and `TMPDIR` inside the temp dir; `C.UTF-8`; `PYTHONDONTWRITEBYTECODE`, `PYTHONNOUSERSITE` and `NO_COLOR`. It then adds only:
    - **pytest:** `PLAYWRIGHT_BROWSERS_PATH`, `E2E_BASE_URL`, `PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS=1` (so a launch never writes into the build), `PYTEST_DISABLE_PLUGIN_AUTOLOAD=1`, `PYTHONHASHSEED=0`, `PYTHONSAFEPATH=1` and the dead proxy (§6);
    - **the server:** `E2E_PORT`, `E2E_BASE_URL`, `PYTHONPATH=<root>/src` and the dead proxy;
    - **git:** `GIT_INDEX_FILE` when it is set.
  - **The JUnit report** is read with `html.parser`, because bandit blocks every stdlib XML module. pytest writes the file into the stage's temp dir.
  - **Process control.** The server and pytest each run in their own session. They are stopped by process group (SIGTERM, then SIGKILL after 5 s), always, and before the leader is reaped, so no pid or group id can be reused.

### 4. Activated mode: the downstream contract

**A downstream supplies:**

1. its UI;
2. `tests/e2e/e2e_golden_path.py`, with at least one test;
3. `tests/e2e/e2e_error_path.py`, with at least one test;
4. optional further `tests/e2e/e2e_<name>.py`;
5. the activated keys in `tools/prism/e2e.toml`;
6. the pinned build, installed once:

   ```sh
   PLAYWRIGHT_BROWSERS_PATH="$PWD/.venv/ms-playwright" .venv/bin/playwright install --only-shell chromium
   .venv/bin/python -I -B tools/prism/e2e-check.py digest .venv/bin/playwright .venv/ms-playwright
   ```

   The second command prints the `x86_64 = "<sha256>"` line to record. The install is an unhashed network download, so it needs approval (`AGENTS.md`).

**A spec** reads `E2E_BASE_URL` and launches with no browser options:

```python
import os

from playwright.sync_api import expect, sync_playwright


def test_golden_path() -> None:
    with sync_playwright() as p:
        browser = p.chromium.launch()
        page = browser.new_page()
        page.goto(os.environ["E2E_BASE_URL"] + "/")
        expect(page.get_by_role("heading", level=1)).to_have_text("Home")
        browser.close()
```

**The naming rule.** Specs are named `e2e_*.py`, a name the test stage's pytest never collects (default `test_*.py` and `*_test.py`). So `tools/prism/pytest.ini` needs no exclude: this is ForgeKit's `<exclude>tests/E2e</exclude>` without editing another gate's config.

**The checks, in order** (every problem in a step is listed):

1. **The spec directory.** `tests/e2e/` may hold only `tests/e2e/e2e_[a-z0-9_]+.py` files: no `conftest.py`, `__init__.py`, `test_*.py`, subdirectory or data file. Both required specs must exist, every spec must parse, and an AST inventory must find at least one test in each file: module-level `test*` functions, and `test*` methods of top-level `Test*` classes.
2. **The spec rules.** No spec may assign `pytest_plugins`, pass `channel=` or `executable_path=`, call `connect_over_cdp`, `launch_server`, `launch_persistent_context` or `<chromium|firefox|webkit>.connect`, or pass `**kwargs` into `launch()`. A spec cannot choose another or a remote browser.
3. **The pins.** pytest must report `PYTEST_VERSION`, and `tools/prism/e2e-pytest.ini` must exist.
4. **The browser** (§5).
5. **The server.** The checker picks a free 127.0.0.1 port and runs the declared argv. It polls `GET ready_path` with `http.client` until a 2xx or 3xx answers. Exiting first, failing to start, or not answering within `ready_timeout` fails, and the server's log tail is printed.
6. **pytest** runs as `pytest -c tools/prism/e2e-pytest.ini --rootdir <root> -p no:cacheprovider --noconftest --basetemp <tmp>/pytest --junitxml <tmp>/junit.xml <spec files>`, within `run_timeout`.
7. **The verdict.**
   - pytest must exit 0; exit 5 is reported as "no tests were collected".
   - The report must have one `<testsuite>`, zero failures, errors and skips, and `tests` equal to its testcases, with no `<failure>`, `<error>` or `<skipped>` anywhere. That covers skip, skipif, `pytest.skip`, importorskip, collection skips, xfail and a strict XPASS.
   - Every testcase must map (`classname` `tests.e2e.<module>[.<Class>]`, `name` `<test>[<params>]`) to a test the inventory found, and every inventory test must appear.
   - The golden and error specs each need a passing test.

**`tools/prism/e2e-pytest.ini`:**

- `python_files = e2e_*.py`, `python_classes = Test`, `python_functions = test`;
- `addopts = --import-mode=importlib -ra`;
- `strict = true` (strict config, markers and xfail);
- `filterwarnings = error`;
- `empty_parameter_set_mark = fail_at_collect`;
- `junit_family = xunit2`, `junit_logging = no`.

The options that keep the run from writing and from loading a conftest are on the command line, so a broken ini cannot undo them. No warning filter was needed: the activated fixtures run playwright 1.64.0, pyee and greenlet on CPython 3.14.4 with `filterwarnings = error`, and pass.

### 5. The browser build pin

- **Where it lives.** `PLAYWRIGHT_BROWSERS_PATH` is fixed to `$(CURDIR)/.venv/ms-playwright`: gitignored, inside the worktree, rebuilt with `.venv`. It is neither `~/.cache` nor the in-package `=0`.
- **Where it must be.** The checker asks the pinned Playwright where its build must be (`install --dry-run --only-shell chromium`) and reads the `Chrome Headless Shell <version> (playwright chromium-headless-shell v<revision>)` block. Its `Install location:` must be `<BROWSERS>/chromium_headless_shell-<revision>`.
- **What must hold.** The revision comes from the wheel's `browsers.json`, which `uv.lock` hashes. The directory and its `INSTALLATION_COMPLETE` marker must exist.
- **The digest.** Because the download is unhashed, a sha256 over the build must equal the value the declaration records for `os.uname().machine`.
  - It hashes one line per regular file (`f <sha256> <path>`) or symlink (`l <target> <path>`), sorted by path as bytes.
  - It leaves out the two top-level marker files and file modes.
  - An independent `find | LC_ALL=C sort | sha256sum` pipeline gives the same value. On the dev host, for revision 1248 on x86_64, it is `53106c2fe9edf7a638a7021729eec50443fb8cb49a40071bcdeff362a29acf38`.
- **What that catches:** a missing build, only another revision, a partial install, and a replaced or tampered build. Each fails, and the measured digest is printed.
- **Specs** launch with no browser argument, so Playwright resolves exactly this build. A fake build whose digest is recorded passes the preflight, but its specs cannot launch it (measured).
- **Trust on first download.** The digest pins the bytes after the first download. The first download itself is protected only by TLS, which in 1.64.0 runs on Node 24.21.0.

### 6. Channels: neutralized or proven inert

| Channel | Bare tool (measured or from source) | Stage |
|---|---|---|
| `PWDEBUG`, `npm_config_pwdebug`, `npm_package_config_*`, `SELENIUM_REMOTE_URL`/`_CAPABILITIES`/`_HEADERS`, `PLAYWRIGHT_NODEJS_PATH`, `NODE_OPTIONS`, `NODE_EXTRA_CA_CERTS`, `NODE_TLS_REJECT_UNAUTHORIZED`, `PLAYWRIGHT_BROWSERS_PATH` (+ `npm_config_` form), `PLAYWRIGHT_HOST_PLATFORM_OVERRIDE`, `PLAYWRIGHT_SKIP_*`, `PLAYWRIGHT_*DOWNLOAD_HOST`, `PW_VERSION_OVERRIDE`, `PWDEBUGIMPL`, `PWTEST_UNDER_TEST`, `DEBUG`/`DEBUG_FILE`, `DEBUGP`, `INTERNAL_PW_GREENLET_DEBUG`, `CI`, proxies, `DISPLAY`, `WAYLAND_DISPLAY`, `HOME`, `XDG_*`, `E2E_BASE_URL` | divert or break the launch, inject driver code, move the build, add output or files | `env -i` and child environments built from nothing, which a name-based scrub could not match (`npm_config_*`). Inert on both paths, one by one and all at once |
| `PYTEST_ADDOPTS` (`-k`, `-m`), `PYTEST_PLUGINS`, `PYTEST_DEBUG`, `PYTHONPATH` fakes, `PYTHONSTARTUP`, `PYTHONHASHSEED` | deselect specs, add plugins, fake imports | scrubbed; `PYTEST_DISABLE_PLUGIN_AUTOLOAD=1`, `PYTHONSAFEPATH=1`, `PYTHONHASHSEED=0` |
| `-k`, `-m`, `--deselect`, `--ignore`, `--lf`, `--runxfail`, `-p` on the command line | as named | fixed argv in the checker; `make e2e` takes no arguments |
| rootdir `pytest.ini`, `pyproject.toml`, `tox.ini` addopts | read by bare pytest | `-c tools/prism/e2e-pytest.ini` |
| `conftest.py` anywhere (hooks, `collect_ignore`) | honored | `--noconftest`; one in `tests/e2e/` fails the directory rule |
| skip, skipif, xfail markers; `pytest.skip`, `xfail`, `importorskip`; empty parametrize; `__test__ = False`; aliases | pass, or never run | JUnit verdict plus the inventory (§4) |
| `headless=False`, `slow_mo` in spec code | headed, slower | proven inert: no display reaches the specs, so a headed launch fails, and slow-mo only runs past `run_timeout` |
| `channel=`, `executable_path=`, `connect*`, `launch_server`, a persistent context, `**kwargs` into `launch()` | another or a remote browser | the spec rules (§4) |
| make: `make e2e VAR=…`, `make -e`, `SHELL`, `.SHELLFLAGS` | ADR-0012 | `override` and pinned target shells; the `verify` guard is unchanged |

**Residuals (review rules):**

- what a spec asserts;
- spec code that forges results or evades the AST rules by indirection, which equals editing the gate;
- videos recorded by a spec (ffmpeg is not digest-pinned).

### 7. Network

- **The dead proxy.** The server and pytest get `http_proxy`, `https_proxy` and `all_proxy` (both cases) set to `http://127.0.0.1:9`, and `no_proxy`/`NO_PROXY` set to `127.0.0.1,localhost,::1`. This is ForgeKit's dead proxy (ADR-0050 §5), moved from a launch argument to the environment, because the stage owns no launch.
- **Its outcome (self-test 16d, run sealed with no network at all):**
  - the fixture server's `urllib.request.urlopen("http://192.0.2.1/")` failed with `URLError: <urlopen error [Errno 111] Connection refused>`, the refusal from 127.0.0.1:9;
  - a spec's `page.goto("http://192.0.2.1/")` failed with `net::ERR_PROXY_CONNECTION_FAILED`, so chrome-headless-shell honors the variables with no desktop session.

  Loopback still reached the server.
- **The no-UI path** makes no AF_INET or AF_INET6 connect, `sendto` or `sendmsg` at all (strace).
- **The activated path** makes no TCP connect and no datagram send to a non-loopback address (`strace -yy`).
  - Each browser makes one UDP `connect()` to `[2001:4860:4860::8888]:443`: Chromium's IPv6-reachability probe, which sends no packet (ENETUNREACH on the dev host).
  - The self-test counts these probes and fails on anything else off loopback.
- **Both paths pass under `bwrap --unshare-net`.**

### 8. CI

`.github/workflows/verify.yml` is unchanged.

- The base repo's stage needs only `.venv`, which `make dev` already installs in CI. The playwright `manylinux1_x86_64` wheel and the greenlet `cp314` `manylinux_2_28` wheel fit the ubuntu-26.04 runner's CPython 3.14.4 and x86_64.
- It needs no browser, no network, no secret and no new system tool. It adds a 46 MiB wheel to `make dev` against `timeout-minutes: 10`.
- A downstream that activates adds a CI step that installs the build, which the stage's digest check then pins.

### 9. Self-test

`tools/prism/e2e-gate-test.sh [BROWSERS_DIR]` (mode 100755) runs on demand and is not chained into `make verify`.

- **Requirements:** make, git, strace, bwrap, `make dev`, and the pinned build in `BROWSERS_DIR` (default `.venv/ms-playwright`).
- **What it never does:** download a browser, reach the network, or skip. Without the build it exits 1 with the install command.
- **Fixtures** are text written at run time: a stdlib `http.server` app, its specs, and fake builds. Activated fixtures drive the real pinned browser.
- **Measured cost:** 163 checks in about 4.0 min on the dev host.

**The groups:**

| Group | What it checks |
|---|---|
| 00 shape | The three pins agree; the real declaration is exactly `ui = false`; the ini's keys; the recipe's mark, pins, `override`s and `env -i`; file modes |
| 01 no UI | The pass and its explicit line; strace: no pytest or browser runs |
| 02 tripwire | U1–U3 each block; tracked and untracked files count; ignored files, `tests/`, `docs/`, `tools/` and client imports do not; an unparsable `src/` file fails |
| 03 declaration | Missing, empty, not TOML, no `[e2e]`, a bad `ui`, extra keys or tables, missing activated keys, bad timeouts, server, placeholders, digests and `ready_path` |
| 04 tools | Missing or wrong-version playwright, garbled output, no interpreter, checker or git, wrong pytest, no ini |
| 05 activated | The golden and error paths pass; a Test class and a parametrize are counted; no process outlives the stage; the server sees only the stage's variables |
| 06 failing specs | A failing golden spec, a failing error spec, a collection error |
| 07 zero / missing | No specs, a missing golden or error spec, a spec with no test, nothing collected (exit 5) |
| 08 skips | Five skip forms and an empty parametrize; the bare pytest companion passes the skip |
| 09 xfail / strictness | xfail, strict XPASS, `pytest.xfail`, an unknown marker, a warning; the bare pytest companion passes the xfail |
| 10 collection | `PYTEST_ADDOPTS`, conftest hooks and rootdir ini files are inert (companions deselect or drop specs); a conftest in `tests/e2e/`, `pytest_plugins`, `__test__ = False`, an alias, `test_*.py` and a subdirectory all block |
| 11 environment | Every §6 variable is inert, alone and together, on both paths; companions show the bare tools obeying `PLAYWRIGHT_NODEJS_PATH`, `NODE_OPTIONS`, `PLAYWRIGHT_BROWSERS_PATH` and its `npm_config_` alias, `PWDEBUG` and its alias, `SELENIUM_REMOTE_URL`, `DEBUG_FILE`, `PYTHONPATH`, `PYTEST_PLUGINS` |
| 12 launch options | `headless=False` and `slow_mo` can only fail; the seven spec rules block |
| 13 build pin | Missing, empty, wrong revision, partial, tampered, no digest for this machine, a location outside the browser dir; a fake build with a recorded digest still fails at launch |
| 14 server | Never answers, exits at once, answers 500, does not exist; one that ignores SIGTERM is killed |
| 15 timeouts | A spec past `run_timeout` blocks, and no process survives |
| 16 network | strace on both paths; both pass under `bwrap --unshare-net`; the dead proxy holds |
| 17 make | Command-line overrides, `SHELL`/`.SHELLFLAGS` and `make -e` are inert |
| 18 no writes | Fixtures byte-identical after passing and failing runs; empty stage TMPDIR and caller HOME; no caches or reports; the build unchanged |
| 19 checker | Usage errors; the digest line; an independent digest equals the checker's |
| 20 real tree | The no-UI pass, also sealed with a read-only worktree; the worktree unchanged; the temp dir removed |

### 10. The ADR-0012 self-test

`tools/prism/hook-gate-test.sh` gains a reader for `override PLAYWRIGHT_VERSION` and a `.venv/bin/playwright` stub in its fixture, plus an empty `e2e-check.py` placeholder. Its expected e2e line changes from `e2e: not wired yet` to `e2e: OK`.

- `FAILABLE` is unchanged.
- No check is removed or loosened: 307 checks before and after.
- The Session 1.25 sabotage set still fails against it.

### 11. Mapping against ForgeKit

| ForgeKit (8ba48d5) | GupPy |
|---|---|
| Arguments other than `--config`/`--subdir` refused | Kept, stricter: `make e2e` takes none; checker modes only (exit 2) |
| `--config <path>`; an untracked `phpunit.e2e.xml` beats the `.dist` | Dropped: one fixed declaration and ini (`-c`) |
| `vendor/bin/phpunit` and the config must exist | Kept: pinned pytest, the declaration and the ini |
| Chrome from `PANTHER_CHROME_BINARY` or fixed paths; chromedriver likewise | Adapted: the pinned Playwright's own location for its build; no environment override; no driver binary |
| Chrome major == chromedriver major | Adapted, stricter: the exact revision from the hashed wheel, plus a recorded sha256 of the build |
| `var/e2e.sqlite` reset; `var/cache/test` cleared; `APP_DEBUG=0` | Dropped: no database or framework; the server gets a temp HOME and no caller environment |
| Child environment: the parent's plus `PANTHER_*` | Stricter: built from nothing |
| Dead proxy `--proxy-server=127.0.0.1:9` | Adapted: proxy variables (measured honored by the browser and urllib), plus strace and bwrap proofs |
| `--subdir` router (both mounts); page walk | Dropped: no HTTP or mount in the base repo (ADR-0011 dropped the base-path rules); a downstream adds them by ADR |
| PHPUnit's exit code only; an empty suite and skips pass | Stricter: exit code, JUnit verdict and inventory; zero specs, skips, xfail, warnings and unrun specs fail |
| No timeouts | Stricter: `ready_timeout`, `run_timeout`, process-group kill |
| The checked chromedriver can differ from the launched one (PATH) | Closed: the same pinned Playwright locates and launches the build |
| Golden path; error path (themed 404) | Adapted: two required spec files; the self-test's fixture has a home page with a followed link, and a 404 page with status 404 |
| Isolation from the coverage gate (`<exclude>tests/E2e`) | Adapted: the `e2e_*.py` naming, so the test-stage config is unchanged |
| Reuse host binaries; `apt-mark hold` | Replaced: the locked wheel's revision plus a recorded sha256 (apt's signature has no counterpart: trust on first download) |
| Self-test: 6 checks, exit codes only, real Chrome | Kept and broader: 163 checks, message needles, the real build, bare-tool companions |
| Not chained into the gate | Kept |
| CI never runs e2e; the hook skips without `vendor/` | Stricter: CI runs the no-UI path; the hook per ADR-0012 |
| Playwright rejected (keep PHPUnit, no Node) | Inverted: playwright-python keeps specs in pytest; ROADMAP line 21 names it |

GupPy is deliberately stricter than ForgeKit:

- it pins the browser build exactly and hashes it;
- an empty or skipped suite fails;
- it scrubs the environment, aliases included;
- it fixes the argv and config;
- it bounds every wait;
- it proves no network on both paths;
- CI runs the stage.

## Consequences

- **Every commit runs the e2e stage.** On the base repo that is the no-UI path, in about 0.5 s (0.46 s measured). It needs the playwright wheel in `.venv`, which `make dev` installs.
- **A downstream that adds a UI** without activating fails the commit: the tripwire names the file. Activating means:
  1. set `ui = true` and the keys;
  2. write the two specs;
  3. install the pinned build (approval-gated, network);
  4. record its digest;
  5. add a CI install step.

  An activated run took 3.4 s for the two fixture specs.
- **A playwright bump** changes the revision. The stage then fails until the new build is installed and its digest recorded, which is deliberate. The first bump is 1.64.1 (§1).
- **A downstream API with no browser UI** (FastAPI JSON only) trips U3. It activates the stage (Playwright can test it), or writes a superseding ADR that narrows U3.
- **A downstream whose specs need fixtures** puts them in the spec files themselves. `conftest.py` is not loaded and is not allowed in `tests/e2e/`.
- **The self-test needs the pinned build** (a one-time 120 MiB download) and about 4 min.
- **`PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS=1`** hides Playwright's friendly missing-library hint. A host without the libraries still fails at launch.
- **Reconsider if:**
  - Playwright publishes checksums or signatures for its builds (replace the recorded digest with them);
  - pytest gains a machine-readable report without XML;
  - a downstream needs Firefox, WebKit, headed Chromium or a sub-path mount (a superseding ADR);
  - the bump to 1.64.1 lands.

## Alternatives considered

- **pytest-playwright 0.10.0:** it adds pytest-playwright, python-slugify 9.1.3 and text-unidecode 1.3 (Artistic/GPL), plus `--headed`, `--slowmo`, `--browser-channel` and `--playwright-debug` channels. It was outside the approved scope.
- **A gate-owned pytest fixture plugin** that launches the browser with fixed options (a dead-proxy argument, the pinned executable): custom code outside the approved scope. The proxy variables proved enough.
- **Node `@playwright/test`:** a Node toolchain, and not what ROADMAP names.
- **No declaration, the stage always a no-op:** it passes silently on a project with a UI.
- **Detection only, no declaration:** a heuristic would decide alone; the declaration makes the human attest.
- **An exemption list in the declaration:** a suppression channel.
- **`PLAYWRIGHT_BROWSERS_PATH=0` or `~/.cache/ms-playwright`:** hidden in site-packages, or shared outside the worktree.
- **Revision only, no digest:** a replaced build with the same name would pass; the download is unhashed.
- **A launch probe of `browser.version` in the preflight:** the digest covers it, and the checker stays stdlib-only in-process.
- **Parsing pytest's terminal summary:** a spec's captured output could print look-alike lines; JUnit is structured.
- **`xml.etree` or `defusedxml`:** bandit blocks the stdlib modules in every scope, and the checker is stdlib-only.
- **Editing `tools/prism/pytest.ini` to exclude `tests/e2e/`:** another gate's file; the naming rule avoids it.
- **A network namespace (bwrap) inside the stage:** a new runtime requirement for every host and CI. It is used for proof in the self-test only.
- **1.64.1 now, with a cooldown exception:** rejected by the human; it is the next bump.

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

- **ForgeKit-PRISM commit 8ba48d5:**
  - `tools/prism/e2e-check.php`, `tools/prism/e2e-gate-test.php`, `tools/prism/e2e-subdir-router.php`;
  - `docs/adr/0050-browser-e2e-gate.md` and `docs/adr/0036-subdirectory-mount-parity-gates.md`;
  - `tests/E2e/AnonymousGoldenPathTest.php`, `tests/E2e/ErrorPathTest.php`, `tests/Support/PantherE2eTestCase.php`;
  - `phpunit.e2e.xml.dist`, `phpunit.xml.dist`, `composer.json`, `composer.lock`, `docs/SETUP.md`.
- `docs/ROADMAP.md` lines 5 and 21 (Session 1.14).
- **playwright-python v1.64.0:** the PyPI release files and requires-dist; `setup.py`, `DRIVER_VERSION`, `NODE_VERSION`; `playwright/__main__.py`, `playwright/_impl/_driver.py`, `_transport.py`, `_greenlets.py`; the release note of v1.64.1.
- **microsoft/playwright v1.64.0** (the driver `1.64.0-beta-1791568591000` = 1b29247): `packages/playwright-core/browsers.json`; `src/server/registry/index.ts`, `oopDownloadBrowserMain.ts`, `browserFetcher.ts`, `dependencies.ts`; `src/server/browserType.ts`, `src/server/chromium/chromium.ts`; `src/cli/program.ts`, `installActions.ts`; `packages/utils/env.ts`, `debug.ts`, `debugLogger.ts`, `network.ts`, `third_party/extractZip.ts`.
- **playwright.dev Python docs:** `browsers`, `debug`, `selenium-grid`, `library`, `ci`, `test-runners`.
- **pytest 9.1.1:** `pytest --help`, `_pytest/junitxml.py`, `_pytest/skipping.py`, `_pytest/python.py`; docs.pytest.org exit codes and environment variables.
- **bandit 1.9.4:** `bandit/blacklists/imports.py`, `bandit/blacklists/calls.py`, `bandit/plugins/general_hardcoded_tmp.py`.
- **PyPI JSON** for playwright, pyee, greenlet, typing-extensions and pytest-playwright; **OSV** (`api.osv.dev`); the PyPI Simple API (PEP 792).
- **Related ADRs:**
  - [ADR-0004](0004-ruff-code-style-gate-and-uv-dev-tools.md): Ruff code-style gate and uv dev-tool install model;
  - [ADR-0006](0006-readme-sections-doc-structure-gate.md): Readme-sections doc-structure gate;
  - [ADR-0007](0007-mypy-type-check-gate.md): Mypy type-check gate;
  - [ADR-0008](0008-pytest-test-gate-and-coverage-floor-ratchet.md): Pytest test gate and coverage-floor ratchet;
  - [ADR-0010](0010-pip-audit-dependency-audit-gate.md): Pip-audit dependency-audit gate;
  - [ADR-0011](0011-bandit-semgrep-security-gate.md): Bandit and semgrep security gate;
  - [ADR-0012](0012-gate-runner-hardening-against-make-environment.md): Gate runner hardening against make's environment.
- **This change's files:**
  - `tools/prism/e2e.toml`, `tools/prism/e2e-pytest.ini`, `tools/prism/e2e-check.py`, `tools/prism/e2e-gate-test.sh`;
  - `tools/prism/hook-gate-test.sh`;
  - `Makefile` (`e2e`, `dev`, the header), `pyproject.toml`, `uv.lock`;
  - `AGENTS.md`, [`src/MODULES-README.md`](../../src/MODULES-README.md) and this ADR.

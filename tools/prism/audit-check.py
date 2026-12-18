"""Dependency-audit checker for the `audit` stage of `make verify` (ADR-0010).

The Makefile runs it twice per audit, with the locked interpreter in isolated
mode (-I: no cwd, PYTHONPATH or user site on sys.path; -B: no bytecode), from
the repository root, after pip-audit has audited a pylock.toml export of
uv.lock against OSV:

    .venv/bin/python -I -B tools/prism/audit-check.py report uv.lock REPORT RC
    .venv/bin/python -I -B tools/prism/audit-check.py status uv.lock INDEX_URL

Both phases first read the locked set from uv.lock: exactly one root project
(source editable or virtual "."), which is not audited, and every other
package pinned from https://pypi.org/simple with a version. A package from
any other source (git, path, URL, another index) cannot be audited by name
and version, so it fails.

`report` reads pip-audit's JSON report (REPORT) and pip-audit's exit status
(RC). The report must cover exactly the locked set: a locked package missing
from it, a package it lists that the lock does not pin, or a skipped package
fails. Every advisory is listed once (pip-audit can repeat one) and fails.
A missing or unreadable report, or an exit status that disagrees with the
report, means pip-audit did not finish, and fails.

`status` asks the index (INDEX_URL; the Makefile passes the PyPI Simple API)
for each locked project's PEP 792 status through the JSON Simple API
(Accept: application/vnd.pypi.simple.v1+json, API version 1.4 or later,
where project-status.status carries the marker). "active", or no status at
all (the spec's default), passes. "archived", "deprecated", "quarantined" or
any other value fails, and so does every response the checker cannot
verify: a network or HTTP error, a redirect, another content type,
malformed JSON, an API version before 1.4 or a major version other than 1,
or a name that is not the project's.

There is no ignore list: the remedy is an upgrade or a replacement, or a
superseding ADR. This checker never writes any file.

Stdlib only. Exit status: 0 pass, 1 fail, 2 usage error.
"""

import http.client
import json
import re
import ssl
import sys
import tomllib
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

NAME = "audit-check"
PYPI_REGISTRY = "https://pypi.org/simple"
ROOT_SOURCES = ("editable", "virtual")
JSON_TYPE = "application/vnd.pypi.simple.v1+json"
KNOWN_STATUSES = frozenset({"active", "archived", "deprecated", "quarantined"})
API_VERSION = re.compile(r"([0-9]+)\.([0-9]+)")
INDEX_URL = re.compile(r"https?://[^\s?#]+/")
NORMALIZE = re.compile(r"[-_.]+")
TIMEOUT = 15
WORKERS = 8
FIX = (
    "fix: upgrade or replace the package (uv lock --upgrade-package <name>); "
    "there is no ignore list (ADR-0010)"
)


class AuditError(Exception):
    """A problem that fails the stage; the message names its source."""


def normalize(name: str) -> str:
    """The PEP 503 normalized form of a project name."""
    return NORMALIZE.sub("-", name).lower()


def locked_set(lock_path: str) -> set[tuple[str, str]]:
    """Every (normalized name, version) uv.lock pins from PyPI, root excluded."""
    try:
        with open(lock_path, "rb") as handle:
            lock: dict[str, object] = tomllib.load(handle)
    except (OSError, tomllib.TOMLDecodeError) as exc:
        raise AuditError(f"{lock_path}: cannot read the lock: {exc}") from exc
    if lock.get("version") != 1:
        raise AuditError(f"{lock_path}: lock version {lock.get('version')!r} is not 1")
    packages = lock.get("package")
    if not isinstance(packages, list) or not packages:
        raise AuditError(f"{lock_path}: no [[package]] entries")
    roots = 0
    pinned: set[tuple[str, str]] = set()
    problems: list[str] = []
    for package in packages:
        if not isinstance(package, dict):
            problems.append(f"{lock_path}: a [[package]] entry is not a table")
            continue
        name = package.get("name")
        version = package.get("version")
        source = package.get("source")
        if not isinstance(name, str) or not name or not isinstance(source, dict):
            problems.append(f"{lock_path}: a package has no name or no source")
            continue
        if len(source) == 1 and any(source.get(k) == "." for k in ROOT_SOURCES):
            roots += 1
            continue
        if source != {"registry": PYPI_REGISTRY}:
            problems.append(
                f"{lock_path}: {name} comes from {source!r}, not {PYPI_REGISTRY}; "
                "it cannot be audited by name and version"
            )
            continue
        if not isinstance(version, str) or not version:
            problems.append(f"{lock_path}: {name} has no version")
            continue
        pinned.add((normalize(name), version))
    if roots != 1:
        problems.append(
            f"{lock_path}: expected exactly one root project (source editable or "
            f'virtual = "."), found {roots}'
        )
    if not pinned and not problems:
        problems.append(f"{lock_path}: pins no package from PyPI; nothing to audit")
    if problems:
        raise AuditError("\n".join(problems))
    return pinned


def plural(count: int, one: str, many: str) -> str:
    """'1 thing' or 'N things'."""
    return f"{count} {one if count == 1 else many}"


def strings(value: object) -> list[str] | None:
    """The value as a list of strings, or None if it is not one."""
    if isinstance(value, list) and all(isinstance(item, str) for item in value):
        return [str(item) for item in value]
    return None


def phase_report(lock_path: str, report_path: str, rc: int) -> int:
    """Check pip-audit's report against the locked set; list every advisory."""
    locked = locked_set(lock_path)
    report = Path(report_path)
    if not report.is_file():
        raise AuditError(
            f"pip-audit wrote no report (exit {rc}): the audit did not finish "
            "(its error is above); an audit that does not finish never passes"
        )
    try:
        data: object = json.loads(report.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, ValueError) as exc:
        raise AuditError(f"{report_path}: unreadable pip-audit report: {exc}") from exc
    deps = data.get("dependencies") if isinstance(data, dict) else None
    if not isinstance(deps, list):
        raise AuditError(f"{report_path}: the report has no dependencies list")
    problems: list[str] = []
    audited: set[tuple[str, str]] = set()
    advisories: dict[tuple[str, str, str], tuple[list[str], list[str]]] = {}
    for dep in deps:
        name = dep.get("name") if isinstance(dep, dict) else None
        version = dep.get("version") if isinstance(dep, dict) else None
        if not isinstance(dep, dict) or not isinstance(name, str):
            problems.append(f"{report_path}: a dependency entry has no name")
            continue
        if "skip_reason" in dep:
            problems.append(f"pip-audit skipped {name}: {dep['skip_reason']}")
            continue
        vulns = dep.get("vulns")
        if not isinstance(version, str) or not isinstance(vulns, list):
            problems.append(f"{report_path}: {name} has no version or no vulns list")
            continue
        key = (normalize(name), version)
        audited.add(key)
        for vuln in vulns:
            vid = vuln.get("id") if isinstance(vuln, dict) else None
            aliases = (
                strings(vuln.get("aliases", [])) if isinstance(vuln, dict) else None
            )
            fixes = (
                strings(vuln.get("fix_versions", []))
                if isinstance(vuln, dict)
                else None
            )
            if not isinstance(vid, str) or aliases is None or fixes is None:
                problems.append(
                    f"{report_path}: {name} {version} has a malformed advisory"
                )
                continue
            advisories.setdefault((key[0], version, vid), (sorted(aliases), fixes))
    for name, version in sorted(locked - audited):
        problems.append(
            f"{name} {version} is in uv.lock but not in the pip-audit report: "
            "the report does not cover the locked set"
        )
    for name, version in sorted(audited - locked):
        problems.append(
            f"{name} {version} is in the pip-audit report but uv.lock does not pin it: "
            "the report does not cover the locked set"
        )
    for (name, version, vid), (aliases, fixes) in sorted(advisories.items()):
        print(
            f"  advisory: {name} {version}  {vid}"
            f"  aliases: {', '.join(aliases) or '-'}  fix: {', '.join(fixes) or 'none'}",
            file=sys.stderr,
        )
    if advisories and rc == 0:
        problems.append("pip-audit exited 0 but its report lists advisories")
    if not advisories and rc != 0:
        problems.append(
            f"pip-audit exited {rc} but its report lists no advisory: "
            "the audit did not finish (its error is above)"
        )
    for problem in problems:
        print(f"{NAME}: FAIL - {problem}", file=sys.stderr)
    if advisories:
        packages = len({(name, version) for name, version, _ in advisories})
        print(
            f"{NAME}: FAIL - {plural(len(advisories), 'known advisory', 'known advisories')}"
            f" in {plural(packages, 'locked package', 'locked packages')} (listed above)",
            file=sys.stderr,
        )
        print(FIX, file=sys.stderr)
    if advisories or problems:
        return 1
    print(
        f"{NAME}: report OK - {plural(len(locked), 'locked package', 'locked packages')}"
        " audited, no known advisories"
    )
    return 0


def project_status(context: ssl.SSLContext, index: str, name: str) -> str | None:
    """A problem line for one project, or None when it is PEP 792 active."""
    url = f"{index}{name}/"
    request = urllib.request.Request(url, headers={"Accept": JSON_TYPE})
    try:
        with urllib.request.urlopen(request, timeout=TIMEOUT, context=context) as resp:
            final = resp.geturl()
            ctype = resp.headers.get("Content-Type", "")
            body = resp.read()
    except urllib.error.HTTPError as exc:
        return f"{name}: cannot verify - the index answered HTTP {exc.code} for {url}"
    except (OSError, http.client.HTTPException, ValueError) as exc:
        cause = exc.reason if isinstance(exc, urllib.error.URLError) else exc
        return f"{name}: cannot verify - {url} failed: {cause}"
    if final != url:
        return f"{name}: cannot verify - {url} redirected to {final}"
    if ctype.split(";")[0].strip() != JSON_TYPE:
        return f"{name}: cannot verify - {url} answered {ctype!r}, not {JSON_TYPE}"
    try:
        data: object = json.loads(body)
    except ValueError:
        data = None
    if not isinstance(data, dict):
        return f"{name}: cannot verify - {url} answered malformed JSON"
    meta = data.get("meta")
    api = meta.get("api-version") if isinstance(meta, dict) else None
    match = API_VERSION.fullmatch(api) if isinstance(api, str) else None
    if match is None or int(match[1]) != 1 or int(match[2]) < 4:
        return (
            f"{name}: cannot verify - {url} serves Simple API version {api!r}; "
            "PEP 792 status needs 1.4 or a later 1.x"
        )
    if data.get("name") != name:
        return f"{name}: cannot verify - {url} describes {data.get('name')!r}"
    marker = data.get("project-status", {})
    status = marker.get("status", "active") if isinstance(marker, dict) else None
    if status == "active":
        return None
    if not isinstance(status, str) or status not in KNOWN_STATUSES:
        return f"{name}: unknown PEP 792 status {status!r} (only active passes)"
    reason = marker.get("reason") if isinstance(marker, dict) else None
    shown = f" (reason: {reason})" if isinstance(reason, str) and reason else ""
    return f"{name}: PEP 792 status {status}{shown}"


def phase_status(lock_path: str, index: str) -> int:
    """Check every locked project's PEP 792 status on the index."""
    names = sorted({name for name, _ in locked_set(lock_path)})
    context = ssl.create_default_context()
    with ThreadPoolExecutor(max_workers=WORKERS) as pool:
        results = list(pool.map(lambda n: project_status(context, index, n), names))
    problems = [result for result in results if result is not None]
    for problem in problems:
        print(f"  status: {problem}", file=sys.stderr)
    if problems:
        print(
            f"{NAME}: FAIL - {len(problems)} of "
            f"{plural(len(names), 'locked project is', 'locked projects are')} not "
            f"verifiably PEP 792 active on {index} (listed above)",
            file=sys.stderr,
        )
        print(FIX, file=sys.stderr)
        return 1
    print(
        f"{NAME}: status OK - "
        f"{plural(len(names), 'locked project is', 'locked projects are')}"
        f" PEP 792 active on {index}"
    )
    return 0


def main(argv: list[str]) -> int:
    """Dispatch to a phase; 2 on a usage error."""
    try:
        if len(argv) == 4 and argv[0] == "report" and argv[3].isdigit():
            return phase_report(argv[1], argv[2], int(argv[3]))
        if len(argv) == 3 and argv[0] == "status" and INDEX_URL.fullmatch(argv[2]):
            return phase_status(argv[1], argv[2])
    except AuditError as exc:
        for line in str(exc).splitlines():
            print(f"{NAME}: FAIL - {line}", file=sys.stderr)
        return 1
    print(
        f"{NAME}: usage: {NAME}.py report LOCK REPORT.json RC | "
        f"{NAME}.py status LOCK INDEX_URL/ (got {argv!r})",
        file=sys.stderr,
    )
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

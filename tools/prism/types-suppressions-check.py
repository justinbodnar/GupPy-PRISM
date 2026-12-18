"""PRISM types gate: inline suppressions and skipped code (ADR-0007).

Run by `make types` from the repository root, with no arguments, as
`.venv/bin/python -I -B tools/prism/types-suppressions-check.py`. The types
gate has no baseline, and mypy has no switch that turns off its own ways of
hiding a finding, so this check fails the stage on each of them. The only
exemption channel left is tools/prism/mypy.ini, an approval-gated file.

Rules:

- T1: a type-ignore comment, in any spacing or case.
- T2: an inline-configuration line: a line whose first non-blank text is a
  "mypy:" comment, also inside a string (mypy reads such lines from the raw
  source text).
- T3: the no_type_check and no_type_check_decorator decorators, by name.
- T4: a .pyi stub beside a .py of the same name (mypy checks only the stub).
- T5: a file that cannot be read, tokenized or parsed.
- T6: code mypy skips as unreachable without a warning: a negated
  TYPE_CHECKING or MYPY test, the else (or elif) side of a TYPE_CHECKING or
  MYPY test, and a module-level assert on sys.platform, sys.version_info,
  TYPE_CHECKING or MYPY (mypy then skips the rest of the file).
- T7: a tracked or unignored Python file that mypy never checks: one under a
  dot-directory, __pycache__, site-packages or node_modules, or a tracked file
  that matches an ignore pattern.

The files are git's view of the worktree: tracked plus untracked-unignored
*.py and *.pyi files, with the global excludes file switched off, so git
ignores exactly what mypy ignores (.gitignore files and .git/info/exclude).
Stdlib only. Every violation is reported in one run; the exit status is 1 if
there is any, or if git cannot list the files.
"""

import ast
import io
import os
import re
import subprocess
import sys
import tokenize

TYPE_IGNORE = re.compile(r"#\s*type\s*:\s*ignore", re.IGNORECASE)
INLINE_CONFIG = re.compile(r"[ \t\f]*#\s*mypy\s*:", re.IGNORECASE)
DECORATOR_NAMES = frozenset({"no_type_check", "no_type_check_decorator"})
ALWAYS_TRUE_NAMES = frozenset({"TYPE_CHECKING", "MYPY"})
ASSERT_ATTRIBUTES = ("sys.platform", "sys.version_info")
SKIPPED_NAMES = frozenset({"__pycache__", "site-packages", "node_modules"})
GIT_LS_FILES = ("git", "-c", "core.excludesFile=/dev/null", "ls-files", "-z")
FIX = (
    "fix the type error instead; exemptions live only in tools/prism/mypy.ini "
    "(approval-gated: AGENTS.md stop-and-ask #4)"
)

Violation = tuple[str, int, str, str]


def git_list(*options: str) -> list[str]:
    """Return the sorted *.py / *.pyi paths that `git ls-files` lists."""
    result = subprocess.run(
        [*GIT_LS_FILES, *options, "--", "*.py", "*.pyi"],
        capture_output=True,
        check=False,
    )
    if result.returncode != 0:
        detail = result.stderr.decode("utf-8", "replace").strip()
        raise RuntimeError(detail or f"git exited {result.returncode}")
    names = result.stdout.decode("utf-8", "surrogateescape").split("\0")
    return sorted({name for name in names if name})


def is_guard(node: ast.AST) -> bool:
    """True for a TYPE_CHECKING or MYPY name, bare or as an attribute."""
    if isinstance(node, ast.Name):
        return node.id in ALWAYS_TRUE_NAMES
    return isinstance(node, ast.Attribute) and node.attr in ALWAYS_TRUE_NAMES


def mentions_guard(node: ast.AST) -> bool:
    return any(is_guard(child) for child in ast.walk(node))


def has_skipped_else(node: ast.If | ast.IfExp) -> bool:
    """True for an if with else/elif, or a conditional expression, on a guard."""
    if isinstance(node, ast.If) and not node.orelse:
        return False
    return mentions_guard(node.test)


def check_scope(path: str, ignored: bool) -> list[Violation]:
    parts = path.split("/")
    for part in parts:
        if part.startswith(".") or part in SKIPPED_NAMES:
            return [
                (
                    path,
                    1,
                    "T7",
                    f"outside mypy's scope (mypy skips '{part}'), so it is never "
                    "type-checked; move it",
                )
            ]
    if ignored:
        return [
            (
                path,
                1,
                "T7",
                "tracked but matched by an ignore pattern, so mypy never "
                "type-checks it; move it or fix the pattern",
            )
        ]
    return []


def check_tokens(path: str, text: str) -> list[Violation]:
    found: list[Violation] = []
    for token in tokenize.generate_tokens(io.StringIO(text).readline):
        line = token.start[0]
        if token.type == tokenize.COMMENT and TYPE_IGNORE.search(token.string):
            found.append(
                (
                    path,
                    line,
                    "T1",
                    "a type-ignore comment; mypy would silence findings on this "
                    "line (on the first line: in the whole file)",
                )
            )
        elif token.type == tokenize.NAME and token.string in DECORATOR_NAMES:
            found.append(
                (
                    path,
                    line,
                    "T3",
                    f"'{token.string}'; mypy would not check the code it decorates",
                )
            )
    return found


def check_lines(path: str, text: str) -> list[Violation]:
    return [
        (
            path,
            number,
            "T2",
            "an inline mypy configuration line; mypy would apply it to the whole file",
        )
        for number, line in enumerate(text.splitlines(), start=1)
        if INLINE_CONFIG.match(line)
    ]


def check_tree(path: str, tree: ast.Module) -> list[Violation]:
    found: list[Violation] = []
    for node in ast.walk(tree):
        if (
            isinstance(node, ast.UnaryOp)
            and isinstance(node.op, ast.Not)
            and is_guard(node.operand)
        ):
            found.append(
                (
                    path,
                    node.lineno,
                    "T6",
                    "a negated TYPE_CHECKING/MYPY test; mypy never checks the "
                    "code it guards",
                )
            )
        elif isinstance(node, (ast.If, ast.IfExp)) and has_skipped_else(node):
            found.append(
                (
                    path,
                    node.lineno,
                    "T6",
                    "the else/elif side of a TYPE_CHECKING/MYPY test; mypy "
                    "never checks it",
                )
            )
    for statement in tree.body:
        if not isinstance(statement, ast.Assert):
            continue
        source = ast.unparse(statement.test)
        if mentions_guard(statement.test) or any(
            attribute in source for attribute in ASSERT_ATTRIBUTES
        ):
            found.append(
                (
                    path,
                    statement.lineno,
                    "T6",
                    "a module-level assert on the platform, the Python version "
                    "or TYPE_CHECKING/MYPY; when mypy deems it false it skips the "
                    "rest of the file",
                )
            )
    return found


def check_file(path: str) -> list[Violation]:
    try:
        with tokenize.open(path) as handle:
            text = handle.read()
        found = check_tokens(path, text)
        tree = ast.parse(text, filename=path)
    except (OSError, SyntaxError, UnicodeDecodeError, ValueError) as error:
        line = error.lineno if isinstance(error, SyntaxError) and error.lineno else 1
        return [(path, line, "T5", f"cannot be read or parsed: {error}")]
    except tokenize.TokenError as error:
        return [(path, 1, "T5", f"cannot be tokenized: {error}")]
    return found + check_lines(path, text) + check_tree(path, tree)


def main() -> int:
    try:
        listed = git_list("--cached", "--others", "--exclude-standard")
        ignored = set(git_list("--cached", "--ignored", "--exclude-standard"))
    except (OSError, RuntimeError) as error:
        print(
            "types-suppressions-check: FAIL - cannot list the worktree's Python "
            f"files with git: {error}"
        )
        return 1
    violations: list[Violation] = []
    scanned = 0
    for path in listed:
        if not os.path.isfile(path):
            continue
        scanned += 1
        violations += check_scope(path, path in ignored)
        if path.endswith(".pyi") and os.path.isfile(path[:-1]):
            violations.append(
                (
                    path,
                    1,
                    "T4",
                    f"a stub beside {path[:-1]}; mypy would check the stub and "
                    "skip the .py",
                )
            )
        violations += check_file(path)
    for path, line, rule, message in sorted(set(violations)):
        print(f"{path}:{line}: [{rule}] {message}")
    if violations:
        print(
            f"types-suppressions-check: FAIL - {len(set(violations))} "
            f"violation(s); {FIX}"
        )
        return 1
    print(
        f"types-suppressions-check: OK - {scanned} Python file(s), no inline "
        "suppressions or skipped code"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())

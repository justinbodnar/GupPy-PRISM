# guppy Module

The GupPy-PRISM sample package: minimal code that the `make verify` gates run against. A downstream project replaces or extends it. Governing ADR: [ADR-0001](../../docs/adr/0001-guppy-sample-package.md).

From the repo root:

```sh
PYTHONPATH=src python3 -m guppy    # prints: hello world!
```

(or `python3 -m guppy` once the project is installed)

## Hard Rules

- **No side effects on import.** Importing `guppy` must not print, write files, read the environment, or open connections. Output happens only in `__main__.py`, under its `if __name__ == "__main__":` guard.
- **`greeting()` is pure and never throws.** It takes no arguments, does no I/O, and always returns the same `str`.

"""Tests for src/guppy/__main__.py: ``python -m guppy`` (ADR-0001).

runpy.run_module("guppy", ...) runs the package's __main__ exactly as
``python -m guppy`` does, so the test drives the documented command, not an
import of the guppy.__main__ submodule.
"""

import runpy

import pytest


def test_python_dash_m_guppy_prints_the_greeting(
    capsys: pytest.CaptureFixture[str],
) -> None:
    runpy.run_module("guppy", run_name="__main__")
    assert capsys.readouterr() == ("hello world!\n", "")


def test_main_module_prints_nothing_unless_run_as_main(
    capsys: pytest.CaptureFixture[str],
) -> None:
    # README Hard Rule: output happens only under the __name__ == "__main__"
    # guard, so running the module under its import name prints nothing.
    runpy.run_module("guppy", run_name="guppy.__main__")
    assert capsys.readouterr() == ("", "")

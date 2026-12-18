"""Tests for src/guppy/__init__.py: the guppy public surface (ADR-0001).

Only the package root is imported, as another module would import it.
"""

import importlib

import pytest

import guppy


def test_public_surface_is_greeting_only() -> None:
    assert guppy.__all__ == ["greeting"]


def test_greeting_returns_the_sample_greeting() -> None:
    assert guppy.greeting() == "hello world!"


def test_importing_guppy_prints_nothing(capsys: pytest.CaptureFixture[str]) -> None:
    # README Hard Rule: importing guppy has no side effects.
    importlib.reload(guppy)
    assert capsys.readouterr() == ("", "")

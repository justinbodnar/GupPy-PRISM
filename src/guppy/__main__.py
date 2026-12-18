"""Entry point for ``python -m guppy``: print the greeting."""

from guppy import greeting


def main() -> None:
    """Print the greeting to stdout."""
    print(greeting())


if __name__ == "__main__":
    main()

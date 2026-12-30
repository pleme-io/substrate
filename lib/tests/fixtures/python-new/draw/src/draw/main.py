import sys

from draw.settings import Settings


def answer(settings: Settings, names: list[str]) -> str:
    return f"{settings.greeting} {' and '.join(names) or 'world'}"


def main() -> None:
    print(answer(Settings(), sys.argv[1:]))

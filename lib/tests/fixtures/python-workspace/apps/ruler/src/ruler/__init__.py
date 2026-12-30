import sys

from lengths import inches
from marks import marks


def main() -> None:
    cm = float(sys.argv[1])
    print(f"{inches(cm):.2f} {marks(cm)}")

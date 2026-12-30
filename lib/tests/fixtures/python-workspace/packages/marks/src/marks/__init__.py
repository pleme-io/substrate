from lengths import inches


def marks(cm: float) -> str:
    return "|" * round(inches(cm))

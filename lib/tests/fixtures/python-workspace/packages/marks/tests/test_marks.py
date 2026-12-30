from marks import marks


def test_a_mark_per_inch() -> None:
    assert marks(5.08) == "||"

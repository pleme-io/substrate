from shapes import shout


def test_words_are_shouted() -> None:
    assert shout(" well done ") == "WELL DONE!"

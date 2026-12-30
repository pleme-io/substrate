import pytest

from draw.main import main


def test_names_are_greeted(
    monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    monkeypatch.setenv("DRAW_GREETING", "hola")
    monkeypatch.setattr("sys.argv", ["draw", "ana", "luz"])
    main()
    assert capsys.readouterr().out == "hola ana and luz\n"

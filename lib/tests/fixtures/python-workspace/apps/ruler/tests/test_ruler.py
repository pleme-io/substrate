import pytest

from ruler import main


def test_it_measures(monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]) -> None:
    monkeypatch.setattr("sys.argv", ["ruler", "5.08"])
    main()
    assert capsys.readouterr().out == "2.00 ||\n"

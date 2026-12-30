import pytest
from fastapi.testclient import TestClient

from tide import main


def test_a_healthy_service_says_so() -> None:
    answer = TestClient(main.app).get("/healthz")
    assert main.Health.model_validate(answer.json()) == main.Health(ok=True)


def test_the_settings_reach_the_server(monkeypatch: pytest.MonkeyPatch) -> None:
    told: dict[str, object] = {}

    def listen(_app: object, *, host: str, port: int) -> None:
        told.update(host=host, port=port)

    monkeypatch.setattr("uvicorn.run", listen)
    monkeypatch.setenv("TIDE_PORT", "9000")
    main.main()
    assert told == {"host": "127.0.0.1", "port": 9000}

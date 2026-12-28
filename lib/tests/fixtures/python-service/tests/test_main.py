from fastapi.testclient import TestClient

from greeter.main import Greeting, app

client = TestClient(app)


def test_a_name_is_greeted() -> None:
    answer = client.get("/greetings/ana")
    assert answer.status_code == 200
    assert Greeting.model_validate(answer.json()) == Greeting(text="hello ana")


def test_a_name_that_is_too_long_is_refused() -> None:
    assert client.get("/greetings/" + "a" * 41).status_code == 422

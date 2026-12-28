import pytest
from pydantic import ValidationError

from measure import Length, Unit


def test_a_foot_is_converted() -> None:
    assert Length(value=10, unit=Unit.FOOT).metres() == pytest.approx(3.048)  # pyright: ignore[reportUnknownMemberType]


def test_an_unknown_unit_is_refused() -> None:
    with pytest.raises(ValidationError):
        Length.model_validate({"value": 1, "unit": "yard"})

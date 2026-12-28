from enum import StrEnum
from typing import assert_never

from pydantic import BaseModel, ConfigDict, NonNegativeFloat


class Unit(StrEnum):
    METRE = "m"
    FOOT = "ft"


class Length(BaseModel):
    model_config = ConfigDict(extra="forbid", frozen=True)

    value: NonNegativeFloat
    unit: Unit

    def metres(self) -> float:
        match self.unit:
            case Unit.METRE:
                return self.value
            case Unit.FOOT:
                return self.value * 0.3048
            case _:
                assert_never(self.unit)

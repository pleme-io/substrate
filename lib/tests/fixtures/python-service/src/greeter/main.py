from typing import Annotated

import uvicorn
from fastapi import FastAPI, Path
from pydantic import BaseModel, ConfigDict
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_prefix="GREETER_", extra="forbid", frozen=True)

    host: str = "0.0.0.0"
    port: int = 8080


class Greeting(BaseModel):
    model_config = ConfigDict(extra="forbid", frozen=True)

    text: str


class Health(BaseModel):
    model_config = ConfigDict(extra="forbid", frozen=True)

    ok: bool


app = FastAPI(title="greeter")


@app.get("/healthz")
async def health() -> Health:
    return Health(ok=True)


@app.get("/greetings/{name}")
async def greet(name: Annotated[str, Path(min_length=1, max_length=40)]) -> Greeting:
    return Greeting(text=f"hello {name}")


def main() -> None:
    settings = Settings()
    uvicorn.run(app, host=settings.host, port=settings.port)

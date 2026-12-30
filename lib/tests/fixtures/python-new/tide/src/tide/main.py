import uvicorn
from fastapi import FastAPI
from pydantic import BaseModel, ConfigDict

from tide.settings import Settings


class Health(BaseModel):
    model_config = ConfigDict(extra="forbid", frozen=True)

    ok: bool


app = FastAPI(title="tide")


@app.get("/healthz")
async def health() -> Health:
    return Health(ok=True)


def main() -> None:
    settings = Settings()
    uvicorn.run(app, host=settings.host, port=settings.port)

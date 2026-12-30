from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_prefix="DRAW_", extra="forbid", frozen=True)

    greeting: str = "hello"

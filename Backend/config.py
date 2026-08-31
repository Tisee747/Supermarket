"""Typed application settings loaded from environment variables or ``.env``."""

from pathlib import Path

from pydantic import Field
from pydantic_settings import BaseSettings, SettingsConfigDict


ENV_FILE = Path(__file__).resolve().with_name(".env")


class Settings(BaseSettings):
    """Runtime configuration for the API and its MySQL connection pool."""

    api_key: str = Field(min_length=1)

    db_host: str = "localhost"
    db_port: int = 3306
    db_user: str
    db_password: str
    db_name: str = "supermarket"
    db_pool_size: int = Field(default=5, ge=1, le=50)

    max_qty_per_item: int = Field(default=50, ge=1)
    max_cart_items: int = Field(default=100, ge=1)

    model_config = SettingsConfigDict(
        env_file=ENV_FILE,
        env_file_encoding="utf-8",
        case_sensitive=False,
        extra="ignore",
    )


# Load settings once so every module uses the same validated configuration.
settings = Settings()

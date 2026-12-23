"""Configuration for the Sonu local AI agent server."""

from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_file=".env", env_prefix="SONU_", extra="ignore")

    # Server
    host: str = "0.0.0.0"
    port: int = 8765

    # Ollama (100% local, zero paid APIs)
    # Tuned for Intel i7-6600U (CPU-only, 12 GB RAM):
    # qwen2.5:3b uses ~1.9 GB RAM and runs fast on CPU using compact UI XML trees.
    ollama_base_url: str = "http://127.0.0.1:11434"
    text_model: str = "qwen2.5:3b"
    vision_model: str = "moondream"  # Lightweight optional fallback (~1.7 GB)
    enable_vision_fallback: bool = True
    ollama_timeout_sec: float = 90.0

    # WebDriverAgent (forwarded from iPhone 13 via pymobiledevice3 / iproxy)
    wda_base_url: str = "http://127.0.0.1:8100"
    wda_timeout_sec: float = 15.0

    # Optional PC-side Hindi Whisper (only loaded on first /api/voice call)
    whisper_model_size: str = "small"
    whisper_compute_type: str = "int8"
    whisper_cpu_threads: int = 4

    # Agent safety & loop limits
    max_steps: int = 12
    step_delay_sec: float = 1.0
    safe_confirm_sensitive: bool = True


settings = Settings()

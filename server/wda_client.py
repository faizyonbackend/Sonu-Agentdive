"""Async WebDriverAgent (WDA) client for controlling an iPhone 13 over USB/Wi-Fi."""

from __future__ import annotations

import base64
import io
from typing import Any

import httpx
from PIL import Image

from config import settings


COMMON_APPS: dict[str, str] = {
    "whatsapp": "net.whatsapp.WhatsApp",
    "youtube": "com.google.ios.youtube",
    "safari": "com.apple.mobilesafari",
    "settings": "com.apple.Preferences",
    "camera": "com.apple.camera",
    "photos": "com.apple.mobileslideshow",
    "messages": "com.apple.MobileSMS",
    "phone": "com.apple.mobilephone",
    "contacts": "com.apple.MobileAddressBook",
    "maps": "com.apple.Maps",
    "clock": "com.apple.mobiletimer",
    "calculator": "com.apple.calculator",
    "notes": "com.apple.mobilenotes",
    "mail": "com.apple.mobilemail",
    "gmail": "com.google.Gmail",
    "chrome": "com.google.chrome.ios",
    "instagram": "com.burbn.instagram",
    "spotify": "com.spotify.client",
    "facetime": "com.apple.facetime",
    "app store": "com.apple.AppStore",
    "appstore": "com.apple.AppStore",
    "calendar": "com.apple.mobilecal",
    "reminders": "com.apple.reminders",
    "files": "com.apple.DocumentsApp",
}


class WDAError(RuntimeError):
    """Raised when WebDriverAgent is unreachable or returns an error."""


class WDAClient:
    def __init__(self, base_url: str | None = None) -> None:
        self.base_url = (base_url or settings.wda_base_url).rstrip("/")
        self.session_id: str | None = None
        self.screen_width: int = 390
        self.screen_height: int = 844

    def _client(self) -> httpx.AsyncClient:
        return httpx.AsyncClient(base_url=self.base_url, timeout=settings.wda_timeout_sec)

    async def status(self) -> dict[str, Any]:
        try:
            async with self._client() as client:
                resp = await client.get("/status")
                resp.raise_for_status()
                return resp.json()
        except Exception as exc:
            raise WDAError(f"Cannot reach WebDriverAgent at {self.base_url}: {exc}") from exc

    async def ensure_session(self) -> str:
        if self.session_id:
            try:
                async with self._client() as client:
                    resp = await client.get(f"/session/{self.session_id}/window/size")
                    if resp.status_code == 200:
                        val = resp.json().get("value", {})
                        self.screen_width = int(val.get("width", 390))
                        self.screen_height = int(val.get("height", 844))
                        return self.session_id
            except Exception:
                self.session_id = None

        try:
            async with self._client() as client:
                resp = await client.post("/session", json={"capabilities": {}})
                resp.raise_for_status()
                data = resp.json()
                sid = data.get("sessionId") or data.get("value", {}).get("sessionId")
                if not sid:
                    raise WDAError(f"WDA /session returned no sessionId: {data}")
                self.session_id = sid
                size_resp = await client.get(f"/session/{sid}/window/size")
                if size_resp.status_code == 200:
                    val = size_resp.json().get("value", {})
                    self.screen_width = int(val.get("width", 390))
                    self.screen_height = int(val.get("height", 844))
                return sid
        except WDAError:
            raise
        except Exception as exc:
            raise WDAError(f"Failed to start WDA session: {exc}") from exc

    async def get_source(self) -> str:
        await self.ensure_session()
        async with self._client() as client:
            resp = await client.get("/source")
            resp.raise_for_status()
            return resp.json().get("value", "")

    async def get_screenshot_b64(self, max_height: int = 672) -> str:
        await self.ensure_session()
        async with self._client() as client:
            resp = await client.get("/screenshot")
            resp.raise_for_status()
            raw_b64 = resp.json().get("value", "")

        if not raw_b64:
            return ""
        raw_bytes = base64.b64decode(raw_b64)
        img = Image.open(io.BytesIO(raw_bytes)).convert("RGB")
        if img.height > max_height:
            ratio = max_height / img.height
            img = img.resize((int(img.width * ratio), max_height), Image.Resampling.LANCZOS)
        buf = io.BytesIO()
        img.save(buf, format="JPEG", quality=75)
        return base64.b64encode(buf.getvalue()).decode("ascii")

    async def tap(self, x: int, y: int) -> None:
        sid = await self.ensure_session()
        x = max(1, min(self.screen_width - 1, int(x)))
        y = max(1, min(self.screen_height - 1, int(y)))
        payload = {
            "actions": [
                {
                    "type": "pointer",
                    "id": "finger1",
                    "parameters": {"pointerType": "touch"},
                    "actions": [
                        {"type": "pointerMove", "duration": 0, "x": x, "y": y},
                        {"type": "pointerDown", "button": 0},
                        {"type": "pause", "duration": 80},
                        {"type": "pointerUp", "button": 0},
                    ],
                }
            ]
        }
        async with self._client() as client:
            resp = await client.post(f"/session/{sid}/actions", json=payload)
            resp.raise_for_status()

    async def swipe(self, x1: int, y1: int, x2: int, y2: int, duration_ms: int = 350) -> None:
        sid = await self.ensure_session()
        payload = {
            "actions": [
                {
                    "type": "pointer",
                    "id": "finger1",
                    "parameters": {"pointerType": "touch"},
                    "actions": [
                        {"type": "pointerMove", "duration": 0, "x": int(x1), "y": int(y1)},
                        {"type": "pointerDown", "button": 0},
                        {"type": "pointerMove", "duration": int(duration_ms), "x": int(x2), "y": int(y2)},
                        {"type": "pointerUp", "button": 0},
                    ],
                }
            ]
        }
        async with self._client() as client:
            resp = await client.post(f"/session/{sid}/actions", json=payload)
            resp.raise_for_status()

    async def scroll(self, direction: str) -> None:
        w, h = self.screen_width, self.screen_height
        cx, cy = w // 2, h // 2
        d = direction.lower().strip()
        if d == "down":
            await self.swipe(cx, int(h * 0.72), cx, int(h * 0.28))
        elif d == "up":
            await self.swipe(cx, int(h * 0.28), cx, int(h * 0.72))
        elif d == "left":
            await self.swipe(int(w * 0.8), cy, int(w * 0.2), cy)
        elif d == "right":
            await self.swipe(int(w * 0.2), cy, int(w * 0.8), cy)
        else:
            await self.swipe(cx, int(h * 0.7), cx, int(h * 0.3))

    async def type_text(self, text: str, press_enter: bool = False) -> None:
        sid = await self.ensure_session()
        value = list(text)
        if press_enter:
            value.append("\n")
        async with self._client() as client:
            resp = await client.post(f"/session/{sid}/wda/keys", json={"value": value})
            resp.raise_for_status()

    async def press_home(self) -> None:
        await self.ensure_session()
        async with self._client() as client:
            resp = await client.post("/wda/homescreen")
            resp.raise_for_status()

    async def launch_app(self, app_name_or_bundle: str) -> str:
        sid = await self.ensure_session()
        key = app_name_or_bundle.strip().lower()
        bundle_id = COMMON_APPS.get(key, app_name_or_bundle.strip())
        async with self._client() as client:
            resp = await client.post(
                f"/session/{sid}/wda/apps/launch",
                json={"bundleId": bundle_id},
            )
            resp.raise_for_status()
        return bundle_id

"""Local Ollama-powered "Sonu" Hindi/Hinglish iPhone control agent."""

from __future__ import annotations

import json
import re
from typing import Any

import httpx

from config import settings
from ui_parser import UIElement, format_screen_for_llm


SYSTEM_PROMPT = """You are "Sonu" (सोनू), a helpful, respectful Indian personal AI agent controlling the user's iPhone 13.
The user speaks to you in Hindi, Hinglish (Hindi written in English letters), or English.
You ALWAYS reply to the user in natural, clear Hindi (Devanagari script, keeping common tech terms like WhatsApp, Settings, Wi-Fi, YouTube in English so iOS Hindi speech reads them clearly).

You receive:
1. The user's goal.
2. History of actions you already took.
3. The current iPhone screen's active app and numbered UI elements with `(x, y)` coordinates.

Choose ONE next action and return ONLY valid JSON with these exact keys:
{
  "thought": "short reasoning in English",
  "action": "open_app | tap | type | scroll | home | wait | ask_user | done",
  "app": "app name if action=open_app (e.g. whatsapp, settings, youtube, safari, phone, messages)",
  "element_index": 0,
  "x": null,
  "y": null,
  "text": "text to type if action=type",
  "press_enter": false,
  "direction": "down | up | left | right (only if action=scroll)",
  "reply_hindi": "spoken Hindi message for the user (required for done and ask_user; optional brief status otherwise)"
}

Rules:
- Prefer `open_app` when you need to switch to a known app (whatsapp, youtube, safari, settings, camera, photos, messages, phone, maps, clock, notes, gmail, chrome, instagram, spotify).
- Prefer `element_index` from the numbered list when using `tap` or `type` (if `element_index` is set for `type`, Sonu taps it first and then types).
- Never guess coordinates unless no numbered element matches.
- If the user just asks a question about what is on the screen ("screen par kya hai", "padho"), answer directly with `action: "done"` and put the Hindi answer in `reply_hindi`.
- For risky actions like payments, UPI, deleting data, or final irreversible sends if unsure, use `action: "ask_user"` and ask confirmation in `reply_hindi`.
- Keep `reply_hindi` short, warm, and natural (1-2 sentences).
"""

SENSITIVE_RE = re.compile(
    r"\b(pay|pay now|send money|transfer|upi|delete|erase|remove account|place order|confirm payment)\b",
    re.IGNORECASE,
)


def extract_json_object(raw: str) -> dict[str, Any]:
    raw = raw.strip()
    try:
        return json.loads(raw)
    except json.JSONDecodeError:
        match = re.search(r"\{.*\}", raw, re.DOTALL)
        if not match:
            raise ValueError(f"LLM did not return JSON: {raw[:200]}")
        return json.loads(match.group(0))


class SonuAgentBrain:
    def __init__(self, base_url: str | None = None) -> None:
        self.base_url = (base_url or settings.ollama_base_url).rstrip("/")

    async def check_ollama(self) -> dict[str, Any]:
        async with httpx.AsyncClient(base_url=self.base_url, timeout=5.0) as client:
            resp = await client.get("/api/tags")
            resp.raise_for_status()
            models = [m.get("name") for m in resp.json().get("models", [])]
            return {"reachable": True, "models": models}

    async def describe_screenshot(self, screenshot_b64: str, user_goal: str) -> str:
        """Lightweight vision fallback when the accessibility XML tree is empty/sparse."""
        if not screenshot_b64:
            return ""
        prompt = (
            f"Describe the key buttons, text, and layout visible on this iPhone screen "
            f"relevant to the user's goal: {user_goal}. Be concise and include approximate positions (top/middle/bottom)."
        )
        payload = {
            "model": settings.vision_model,
            "messages": [{"role": "user", "content": prompt, "images": [screenshot_b64]}],
            "stream": False,
            "options": {"temperature": 0.1, "num_predict": 180},
        }
        async with httpx.AsyncClient(base_url=self.base_url, timeout=settings.ollama_timeout_sec) as client:
            resp = await client.post("/api/chat", json=payload)
            resp.raise_for_status()
            return resp.json().get("message", {}).get("content", "").strip()

    async def plan_next_step(
        self,
        user_goal: str,
        app_name: str,
        elements: list[UIElement],
        history: list[str],
        vision_notes: str = "",
        allow_sensitive: bool = False,
    ) -> dict[str, Any]:
        screen_summary = format_screen_for_llm(app_name, elements)
        if vision_notes:
            screen_summary += f"\n\nVisual Screen Description:\n{vision_notes}"

        history_text = "\n".join(f"- {h}" for h in history[-6:]) if history else "(none yet)"

        user_prompt = (
            f"User Goal: {user_goal}\n\n"
            f"Previous Steps:\n{history_text}\n\n"
            f"Current Screen:\n{screen_summary}\n\n"
            "Return the next JSON action."
        )

        payload = {
            "model": settings.text_model,
            "messages": [
                {"role": "system", "content": SYSTEM_PROMPT},
                {"role": "user", "content": user_prompt},
            ],
            "format": "json",
            "stream": False,
            "options": {
                "temperature": 0.1,
                "num_ctx": 3072,
                "num_predict": 220,
            },
        }

        async with httpx.AsyncClient(base_url=self.base_url, timeout=settings.ollama_timeout_sec) as client:
            resp = await client.post("/api/chat", json=payload)
            resp.raise_for_status()
            content = resp.json().get("message", {}).get("content", "")

        decision = extract_json_object(content)

        # Resolve element_index -> coordinates safely
        idx = decision.get("element_index")
        target_el: UIElement | None = None
        if isinstance(idx, int) and 0 <= idx < len(elements):
            target_el = elements[idx]
            if decision.get("x") is None:
                decision["x"] = target_el.cx
            if decision.get("y") is None:
                decision["y"] = target_el.cy

        # Safety gate for sensitive taps
        if (
            settings.safe_confirm_sensitive
            and not allow_sensitive
            and decision.get("action") == "tap"
            and target_el is not None
            and SENSITIVE_RE.search(f"{target_el.label} {target_el.value}")
        ):
            decision["action"] = "ask_user"
            decision["reply_hindi"] = (
                f'यह जरूरी एक्शन लगता है ("{target_el.label}")। क्या मैं इस पर टैप कर दूँ?'
            )

        return decision

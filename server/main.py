"""FastAPI server for Sonu — local Hindi/Hinglish Skydive-style iPhone agent."""

from __future__ import annotations

import asyncio
from dataclasses import dataclass, field
import os
import tempfile
import time
import uuid
from typing import Any

from fastapi import FastAPI, File, Form, HTTPException, UploadFile
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel

from config import settings
from llm_agent import SonuAgentBrain
from stt_whisper import transcribe_audio_file
from ui_parser import parse_wda_source
from wda_client import WDAClient, WDAError


app = FastAPI(title="Sonu Local iPhone Agent", version="1.0.0")
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_methods=["*"],
    allow_headers=["*"],
)

wda = WDAClient()
brain = SonuAgentBrain()


@dataclass
class TaskState:
    task_id: str
    goal: str
    status: str = "running"  # running | waiting_confirmation | completed | stopped | error
    steps: list[dict[str, Any]] = field(default_factory=list)
    reply_hindi: str = ""
    error: str = ""
    created_at: float = field(default_factory=time.time)


class CommandRequest(BaseModel):
    command: str
    allow_sensitive: bool = False


class ConfirmRequest(BaseModel):
    task_id: str
    approved: bool


_tasks: dict[str, TaskState] = {}
_active_stop_event: asyncio.Event | None = None
_active_bg_task: asyncio.Task[None] | None = None


def _cancel_active_task() -> None:
    global _active_stop_event
    if _active_stop_event is not None:
        _active_stop_event.set()


async def _run_agent_loop(state: TaskState, stop_event: asyncio.Event, allow_sensitive: bool) -> None:
    history: list[str] = []
    try:
        for step_num in range(1, settings.max_steps + 1):
            if stop_event.is_set():
                state.status = "stopped"
                state.reply_hindi = "ठीक है, मैंने काम यहीं रोक दिया है।"
                return

            try:
                xml_text = await wda.get_source()
            except WDAError as exc:
                state.status = "error"
                state.error = str(exc)
                state.reply_hindi = (
                    "iPhone स्क्रीन से कनेक्शन नहीं मिल रहा। कृपया Windows पर WDA ब्रिज चालू करें।"
                )
                return

            app_name, elements = parse_wda_source(
                xml_text,
                screen_width=wda.screen_width,
                screen_height=wda.screen_height,
            )

            vision_notes = ""
            wants_visual = any(
                k in state.goal.lower()
                for k in ("image", "photo", "picture", "dikhao", "kya dikh", "describe", "padho", "screenshot")
            )
            if settings.enable_vision_fallback and (len(elements) < 3 or wants_visual):
                try:
                    shot_b64 = await wda.get_screenshot_b64()
                    vision_notes = await brain.describe_screenshot(shot_b64, state.goal)
                except Exception:
                    vision_notes = ""

            if stop_event.is_set():
                state.status = "stopped"
                state.reply_hindi = "ठीक है, मैंने काम रोक दिया है।"
                return

            decision = await brain.plan_next_step(
                user_goal=state.goal,
                app_name=app_name,
                elements=elements,
                history=history,
                vision_notes=vision_notes,
                allow_sensitive=allow_sensitive,
            )

            action = str(decision.get("action", "done")).lower().strip()
            thought = str(decision.get("thought", ""))
            reply_hindi = str(decision.get("reply_hindi", "")).strip()

            step_log: dict[str, Any] = {
                "step": step_num,
                "app": app_name,
                "action": action,
                "thought": thought,
                "reply_hindi": reply_hindi,
            }

            if action == "open_app":
                target_app = str(decision.get("app") or "").strip()
                bundle = await wda.launch_app(target_app)
                step_log["detail"] = f"Opened {target_app} ({bundle})"
                history.append(f"Step {step_num}: open_app({target_app})")

            elif action == "tap":
                x = decision.get("x")
                y = decision.get("y")
                if x is None or y is None:
                    raise ValueError("Tap action missing coordinates")
                await wda.tap(int(x), int(y))
                step_log["detail"] = f"Tapped ({int(x)}, {int(y)})"
                history.append(f"Step {step_num}: tap({int(x)}, {int(y)})")

            elif action == "type":
                x = decision.get("x")
                y = decision.get("y")
                if x is not None and y is not None:
                    await wda.tap(int(x), int(y))
                    await asyncio.sleep(0.35)
                text = str(decision.get("text") or "")
                press_enter = bool(decision.get("press_enter", False))
                await wda.type_text(text, press_enter=press_enter)
                step_log["detail"] = f'Typed "{text}"'
                history.append(f'Step {step_num}: type("{text}", enter={press_enter})')

            elif action == "scroll":
                direction = str(decision.get("direction") or "down")
                await wda.scroll(direction)
                step_log["detail"] = f"Scrolled {direction}"
                history.append(f"Step {step_num}: scroll({direction})")

            elif action == "home":
                await wda.press_home()
                step_log["detail"] = "Pressed Home"
                history.append(f"Step {step_num}: home()")

            elif action == "wait":
                await asyncio.sleep(1.5)
                step_log["detail"] = "Waited 1.5s"
                history.append(f"Step {step_num}: wait()")

            elif action == "ask_user":
                state.steps.append(step_log)
                state.status = "waiting_confirmation"
                state.reply_hindi = reply_hindi or "क्या मैं आगे बढ़ूँ?"
                return

            else:  # done
                state.steps.append(step_log)
                state.status = "completed"
                state.reply_hindi = reply_hindi or "काम हो गया!"
                return

            state.steps.append(step_log)
            await asyncio.sleep(settings.step_delay_sec)

        state.status = "completed"
        state.reply_hindi = "मैंने तय सीमा तक स्टेप्स पूरे कर लिए हैं। कृपया स्क्रीन चेक करें।"

    except Exception as exc:
        state.status = "error"
        state.error = str(exc)
        state.reply_hindi = f"माफ़ कीजिए, एक दिक्कत आ गई: {exc}"


def _start_task(goal: str, allow_sensitive: bool = False) -> TaskState:
    global _active_stop_event, _active_bg_task
    _cancel_active_task()
    task_id = uuid.uuid4().hex[:10]
    state = TaskState(task_id=task_id, goal=goal)
    _tasks[task_id] = state
    stop_event = asyncio.Event()
    _active_stop_event = stop_event
    _active_bg_task = asyncio.create_task(_run_agent_loop(state, stop_event, allow_sensitive))
    return state


@app.get("/api/status")
async def get_status() -> dict[str, Any]:
    ollama_info: dict[str, Any]
    try:
        ollama_info = await brain.check_ollama()
    except Exception as exc:
        ollama_info = {"reachable": False, "error": str(exc)}

    wda_info: dict[str, Any]
    try:
        wda_raw = await wda.status()
        wda_info = {"reachable": True, "state": wda_raw.get("value", {}).get("state", "ready")}
    except Exception as exc:
        wda_info = {"reachable": False, "error": str(exc)}

    return {
        "agent": "Sonu",
        "ollama": ollama_info,
        "wda": wda_info,
        "text_model": settings.text_model,
        "vision_model": settings.vision_model,
        "whisper_model": settings.whisper_model_size,
    }


@app.get("/api/screen")
async def inspect_screen() -> dict[str, Any]:
    try:
        xml_text = await wda.get_source()
        app_name, elements = parse_wda_source(
            xml_text,
            screen_width=wda.screen_width,
            screen_height=wda.screen_height,
        )
        return {
            "app": app_name,
            "element_count": len(elements),
            "elements": [el.to_prompt_line() for el in elements],
        }
    except WDAError as exc:
        raise HTTPException(status_code=503, detail=str(exc)) from exc


@app.post("/api/command")
async def run_command(req: CommandRequest) -> dict[str, Any]:
    cmd = req.command.strip()
    if not cmd:
        raise HTTPException(status_code=400, detail="Command cannot be empty")
    state = _start_task(cmd, allow_sensitive=req.allow_sensitive)
    return {"task_id": state.task_id, "goal": state.goal, "status": state.status}


@app.post("/api/voice")
async def run_voice_command(
    audio: UploadFile = File(...),
    language: str = Form("hi"),
) -> dict[str, Any]:
    suffix = os.path.splitext(audio.filename or "voice.m4a")[1] or ".m4a"
    fd, tmp_path = tempfile.mkstemp(suffix=suffix)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(await audio.read())
        transcript = await asyncio.to_thread(transcribe_audio_file, tmp_path, language)
    finally:
        if os.path.exists(tmp_path):
            os.remove(tmp_path)

    if not transcript:
        return {
            "transcript": "",
            "task_id": "",
            "status": "error",
            "reply_hindi": "आवाज़ साफ़ सुनाई नहीं दी, कृपया दोबारा बोलें।",
        }

    state = _start_task(transcript)
    return {
        "transcript": transcript,
        "task_id": state.task_id,
        "status": state.status,
    }


@app.post("/api/confirm")
async def confirm_task(req: ConfirmRequest) -> dict[str, Any]:
    prev = _tasks.get(req.task_id)
    if not prev:
        raise HTTPException(status_code=404, detail="Task not found")
    if not req.approved:
        prev.status = "stopped"
        prev.reply_hindi = "ठीक है, मैंने यह एक्शन रद्द कर दिया है।"
        return {"task_id": prev.task_id, "status": prev.status, "reply_hindi": prev.reply_hindi}
    new_state = _start_task(prev.goal, allow_sensitive=True)
    return {"task_id": new_state.task_id, "status": new_state.status}


@app.get("/api/task/{task_id}")
async def get_task(task_id: str) -> dict[str, Any]:
    state = _tasks.get(task_id)
    if not state:
        raise HTTPException(status_code=404, detail="Task not found")
    return {
        "task_id": state.task_id,
        "goal": state.goal,
        "status": state.status,
        "steps": state.steps,
        "reply_hindi": state.reply_hindi,
        "error": state.error,
    }


@app.post("/api/stop")
async def stop_agent() -> dict[str, str]:
    _cancel_active_task()
    return {"status": "stopping", "reply_hindi": "ठीक है, सोनू रुक गया है।"}


if __name__ == "__main__":
    import uvicorn

    uvicorn.run("main:app", host=settings.host, port=settings.port, reload=False)

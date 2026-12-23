"""Unit tests for UI tree parsing and LLM JSON extraction."""

from llm_agent import extract_json_object
from ui_parser import format_screen_for_llm, parse_wda_source


SAMPLE_XML = """<?xml version="1.0" encoding="UTF-8"?>
<AppiumAUT>
  <XCUIElementTypeApplication name="WhatsApp" label="WhatsApp" x="0" y="0" width="390" height="844" visible="true">
    <XCUIElementTypeNavigationBar name="Chats" x="0" y="44" width="390" height="44" visible="true"/>
    <XCUIElementTypeSearchField name="Search" label="Search" x="16" y="96" width="358" height="36" visible="true" enabled="true"/>
    <XCUIElementTypeCell name="Rahul" label="Rahul" value="Namaste" x="0" y="150" width="390" height="72" visible="true" enabled="true"/>
    <XCUIElementTypeButton name="HiddenBtn" label="HiddenBtn" x="10" y="250" width="100" height="40" visible="false"/>
    <XCUIElementTypeButton name="Offscreen" label="Offscreen" x="500" y="250" width="100" height="40" visible="true"/>
  </XCUIElementTypeApplication>
</AppiumAUT>
"""


def test_parse_wda_source_filters_and_centers():
    app_name, elements = parse_wda_source(SAMPLE_XML)
    assert app_name == "WhatsApp"
    labels = [e.label for e in elements]
    assert "Search" in labels
    assert "Rahul" in labels
    assert "HiddenBtn" not in labels
    assert "Offscreen" not in labels

    search_el = next(e for e in elements if e.label == "Search")
    assert search_el.cx == 16 + 358 // 2
    assert search_el.cy == 96 + 36 // 2

    prompt = format_screen_for_llm(app_name, elements)
    assert "Active App: WhatsApp" in prompt
    assert "SearchField" in prompt


def test_extract_json_object_handles_markdown_fences():
    raw = '```json\n{"action": "open_app", "app": "whatsapp", "reply_hindi": "व्हाट्सऐप खोल रहा हूँ।"}\n```'
    parsed = extract_json_object(raw)
    assert parsed["action"] == "open_app"
    assert parsed["app"] == "whatsapp"

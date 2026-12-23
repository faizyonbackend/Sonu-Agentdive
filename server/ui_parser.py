"""Compacts iOS WebDriverAgent XML trees into token-efficient UI summaries."""

from __future__ import annotations

from dataclasses import dataclass
import xml.etree.ElementTree as ET


INTERACTIVE_TYPES = {
    "Button",
    "TextField",
    "SecureTextField",
    "SearchField",
    "TextView",
    "Switch",
    "Slider",
    "Cell",
    "Link",
    "Tab",
    "SegmentedControl",
    "MenuItem",
    "Key",
}

TEXT_TYPES = {
    "StaticText",
    "Heading",
    "NavigationBar",
}


@dataclass(slots=True)
class UIElement:
    index: int
    kind: str
    label: str
    value: str
    cx: int
    cy: int
    width: int
    height: int
    enabled: bool

    def to_prompt_line(self) -> str:
        text_parts = []
        if self.label:
            text_parts.append(f'"{self.label}"')
        if self.value and self.value != self.label:
            text_parts.append(f'val="{self.value}"')
        desc = " ".join(text_parts) if text_parts else "(unlabeled)"
        state = "" if self.enabled else " [disabled]"
        return f"[{self.index}] {self.kind} {desc} @ ({self.cx}, {self.cy}){state}"


def _short_type(tag: str) -> str:
    return tag.removeprefix("XCUIElementType")


def _safe_int(val: str | None, default: int = 0) -> int:
    if not val:
        return default
    try:
        return int(round(float(val)))
    except ValueError:
        return default


def parse_wda_source(
    xml_text: str,
    screen_width: int = 390,
    screen_height: int = 844,
    max_elements: int = 65,
) -> tuple[str, list[UIElement]]:
    """
    Parse WDA /source XML into (active_app_name, list[UIElement]).

    Defaults to iPhone 13 logical point dimensions (390x844).
    """
    if not xml_text or not xml_text.strip():
        return "Unknown", []

    root = ET.fromstring(xml_text)
    app_name = "SpringBoard"
    elements: list[UIElement] = []
    seen_boxes: set[tuple[str, str, int, int]] = set()

    for node in root.iter():
        kind = _short_type(node.tag)
        attrib = node.attrib

        if kind == "Application":
            app_name = attrib.get("name") or attrib.get("label") or app_name
            continue

        if attrib.get("visible", "true").lower() == "false":
            continue

        w = _safe_int(attrib.get("width"))
        h = _safe_int(attrib.get("height"))
        x = _safe_int(attrib.get("x"))
        y = _safe_int(attrib.get("y"))

        if w <= 0 or h <= 0:
            continue

        cx = x + w // 2
        cy = y + h // 2

        # Filter off-screen elements
        if cx < 0 or cy < 0 or cx > screen_width or cy > screen_height:
            continue

        label = (attrib.get("label") or attrib.get("name") or "").strip()
        value = (attrib.get("value") or "").strip()
        enabled = attrib.get("enabled", "true").lower() != "false"
        is_interactive = kind in INTERACTIVE_TYPES
        is_text = kind in TEXT_TYPES and bool(label or value)

        if not (is_interactive or is_text):
            continue

        # Skip huge full-screen container cells without text
        if kind == "Cell" and not label and not value and w > screen_width * 0.9 and h > screen_height * 0.5:
            continue

        # Skip unlabeled static/non-input noise
        if not label and not value and kind not in {"TextField", "SecureTextField", "SearchField", "Switch", "Slider"}:
            continue

        # Truncate very long strings to keep CPU prompt fast
        if len(label) > 60:
            label = label[:57] + "..."
        if len(value) > 40:
            value = value[:37] + "..."

        dedup_key = (kind, label, cx // 4, cy // 4)
        if dedup_key in seen_boxes:
            continue
        seen_boxes.add(dedup_key)

        elements.append(
            UIElement(
                index=len(elements),
                kind=kind,
                label=label,
                value=value,
                cx=cx,
                cy=cy,
                width=w,
                height=h,
                enabled=enabled,
            )
        )
        if len(elements) >= max_elements:
            break

    return app_name, elements


def format_screen_for_llm(app_name: str, elements: list[UIElement]) -> str:
    if not elements:
        return f"Active App: {app_name}\nVisible Elements: (none detected in accessibility tree)"
    lines = [f"Active App: {app_name}", "Visible Elements (iPhone 13 points 390x844):"]
    lines.extend(el.to_prompt_line() for el in elements)
    return "\n".join(lines)

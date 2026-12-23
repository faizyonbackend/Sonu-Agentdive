# Sonu (सोनू) — 100% Offline Hindi AI Agent for iPhone 13 (iOS 26.2)

**Sonu** runs **directly on your iPhone 13's A15 Metal GPU** with **zero paid APIs** and **no slow PC Ollama required**.

Because your iPhone 13's A15 chip + Metal GPU is much faster than an older laptop CPU (`i7-6600U`), the primary mode runs **100% on-device offline**:

- **On-Device Offline AI Brain:** [`LLM.swift`](https://github.com/eastriverlee/LLM.swift) (`llama.cpp` + Apple Metal) running **`Qwen2.5-1.5B-Instruct` (`Q4_K_M`, ~986 MB)** right inside the iPhone app
- **Offline Hindi Voice In/Out:** iOS on-device `SFSpeechRecognizer` (`hi-IN` / `en-IN`) + `AVSpeechSynthesizer` (`hi-IN`)
- **Offline Screenshot Reading (OCR):** Apple `Vision` (`VNRecognizeTextRequest` with `["hi-IN", "en-US"]`)
- **3 Operating Modes in Settings:**
  1. **`100% Offline iPhone (No PC Needed)` (Default):** Works anywhere (even in Airplane Mode) using on-device Qwen 1.5B + Apple Shortcuts/URL schemes (`whatsapp://`, `tel://`, `sms://`, `youtube://`, `maps://`, `shortcuts://`) + offline screenshot OCR.
  2. **`iPhone AI + Skydive WDA (Zero PC AI)`:** Still runs the fast Qwen 1.5B brain **on your iPhone 13**, while talking directly to `WebDriverAgentRunner` (`http://127.0.0.1:8100`) for cross-app screen tapping/typing — **zero Ollama on PC**.
  3. **`Windows PC Server (Ollama)` (Optional):** Kept in `server/` if you ever connect a faster desktop GPU later.

---

## Step 1: Build the iPhone Apps for Free (No Mac Needed)

1. Push `E:\codes\sonu-agent` to a free GitHub repository (`main` branch).
2. On GitHub → **Actions** → run **Build Sonu & WDA Unsigned IPAs** (`.github/workflows/build-ios.yml`).
3. Download the `sonu-ios-ipas` artifact on Windows:
   - `Sonu-unsigned.ipa` *(Required)*
   - `WebDriverAgentRunner-unsigned.ipa` *(Only needed if you want Skydive cross-app tapping)*

---

## Step 2: Sideload onto iPhone 13 (iOS 26.2) from Windows

1. Install **standalone desktop iTunes x64** (not Microsoft Store) and **Sideloadly** on Windows.
2. On iPhone 13: enable **Settings → Privacy & Security → Developer Mode**.
3. Drag `Sonu-unsigned.ipa` into Sideloadly → enter your free Apple ID → **Start**.
4. Trust the profile on iPhone: **Settings → General → VPN & Device Management → Trust**.
5. *(Recommended for 100% offline Hindi voice)* On iPhone 13: **Settings → General → Keyboard → Enable Dictation → Dictation Languages → Hindi** so offline speech recognition is cached on-device.

---

## Step 3: First Launch (One-Time Offline Model Setup)

1. Open **Sonu** on your iPhone 13.
2. Tap **Download Qwen 1.5B (~986 MB)** once (or tap **Import `.gguf`** if you already copied a `.gguf` file via Files).
3. Once downloaded, **turn on Airplane Mode if you want** — Sonu now understands Hindi/Hinglish, reads screenshots via OCR, chats, opens WhatsApp/YouTube/Maps/Calls, and triggers iOS Shortcuts **100% offline on your iPhone 13**!

---

## Optional: Enable Full Skydive Cross-App Tapping (Zero PC AI)

If you want Sonu to tap inside third-party apps using **iPhone AI + Skydive WDA**:
1. Sideload `WebDriverAgentRunner-unsigned.ipa` with Sideloadly (use a unique bundle ID in Advanced Options, e.g. `com.yourname.WebDriverAgentRunner`).
2. Plug iPhone into Windows and launch the lightweight WDA bridge (**zero AI/Ollama runs on PC**):
   ```powershell
   # Admin PowerShell:
   python -m pymobiledevice3 remote tunneld

   # Normal PowerShell:
   cd E:\codes\sonu-agent\server
   .\scripts\start_wda_bridge.ps1 -WdaBundleId "com.yourname.WebDriverAgentRunner.xctrunner"
   ```
3. In **Sonu → Settings**, switch Mode to **`iPhone AI + Skydive WDA (Zero PC AI)`** (WDA URL `http://127.0.0.1:8100`).

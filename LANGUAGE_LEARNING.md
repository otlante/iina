# Language Learning Mode (IINA fork)

This fork adds an interactive language-learning layer on top of IINA's subtitles.

## Features

- **Click any word in subtitles** — the word is highlighted (yellow, underlined) and a translation card appears.
- **Translation card** shows:
  - word translation, IPA transcription, part of speech;
  - meaning/explanation of the word **in the current sentence** (AI modes);
  - natural translation of the whole subtitle line;
  - original sentence and timestamp.
- **Saved words per video** — every clicked word is saved with its sentence context and translations, and all saved words are highlighted in later subtitles.
- **Saved words window** — «Изучение языка → Сохранённые слова…»: review each selected word in its original phrase, with the translation underneath.
- **Export** — Markdown and JSON (`Экспортировать в Markdown…` / `Экспортировать в JSON…`), from the menu or the saved words window.
- **Clear** saved words for the current video.

## Translation engines

Choose in «Изучение языка → Настройки перевода…»:

1. **Free online translator (no key)** — Google Translate (word + sentence) and dictionaryapi.dev (English phonetics / part of speech). No context-aware explanation.
2. **AI via API key** — any OpenAI-compatible Chat Completions API: OpenAI, OpenRouter, local Ollama (`http://localhost:11434/v1`), etc. Set the base URL, model and API key in the settings window. IINA stores the key in macOS Keychain.
3. **AI via ChatGPT account** — official **Sign in with ChatGPT** flow for open-source apps ([OpenAI docs](https://developers.openai.com/siwc/token-sharing-open-source)):
   - button «Войти через ChatGPT» opens the system browser;
   - OAuth 2.0 + PKCE, dynamic client registration (`dynamic_agent_client`, issued `oaiapp_…` client ID, stable host ID `urn:uuid:…`), ID token verified against OpenAI JWKS;
   - inference uses `POST https://api.openai.com/v1/responses` with `store: false`, `stream: true` and the user's ChatGPT plan scopes;
   - refresh token is rotated automatically; sign-out revokes the renewable session;
   - tokens are stored locally with `0600` permissions in `~/Library/Application Support/com.colliderli.iina/LanguageLearning/chatgpt_auth.json`.
   - The model (default `gpt-6.2-sol`) can be changed in settings; available models depend on the ChatGPT plan.

   Note: ChatGPT plan usage limits are shared across apps that use your ChatGPT plan (see ChatGPT Settings → Usage). Sign in with ChatGPT is available to open-source clients as documented by OpenAI; it may change over time.

## Where data is stored

- `~/Library/Application Support/com.colliderli.iina/LanguageLearning/chatgpt_auth.json` — ChatGPT OAuth tokens (mode 0600).
- `~/Library/Application Support/com.colliderli.iina/LanguageLearning/session-<hash>.json` — saved words per video (word, sentence, translations, timestamp, provider).

## Menu

New top-level menu **«Изучение языка»**:

- «Режим изучения языка» — toggle interactive subtitles for the current window. Turning it off restores the previous visibility of IINA's regular subtitles.
- «Сохранённые слова…» — saved words window for the current video;
- «Экспортировать в Markdown…», «Экспортировать в JSON…»;
- «Настройки перевода…»;
- «Очистить слова для этого видео».

## Build

```bash
git clone https://github.com/otlante/iina.git
cd iina
./other/download_libs.sh --arch arm64   # or universal
xcodebuild -project iina.xcodeproj -scheme iina -configuration Debug \
  -derivedDataPath build CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_ENTITLEMENTS="" build
open build/Build/Products/Debug/IINA.app
```

Implementation lives in `iina/LanguageLearning/`:

- `LearningModels.swift` — data models, preferences, persistence, export;
- `LearningOverlayView.swift` — interactive subtitle overlay + translation card;
- `LanguageLearningController.swift` — per-window logic, saving, translation flow;
- `TranslationService.swift` — free / API-key / ChatGPT Responses API engines;
- `ChatGPTAuth.swift` — Sign in with ChatGPT OAuth (PKCE, dynamic registration, JWKS validation, refresh, revoke);
- `LearningSessionWindowController.swift` — saved words window;
- `LearningSettingsWindowController.swift` — settings window.

The app sends the selected word and its subtitle cue to the chosen translation provider. It passes request data and credentials to `/usr/bin/curl` over standard input. Custom AI endpoints on remote hosts require HTTPS.

## Dolby Vision Profile 5 on Apple silicon

The local build can package mpv's GPU Next render API with libplacebo 7.387. The known working renderer is mpv `v0.42.0-312-g5338090df` built with Homebrew on macOS, with FFmpeg 9.1. Download IINA's arm64 dependencies, then build and package the renderer:

```bash
xcodebuild -project iina.xcodeproj -scheme iina -configuration Release -arch arm64 \
  -derivedDataPath build CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_ENTITLEMENTS="" build
bash other/bundle_dolby_vision_renderer.sh \
  build/Build/Products/Release/IINA.app \
  /path/to/mpv/build/libmpv.2.dylib
```

Build the renderer from mpv commit `5338090dfa2481ae6097ec998b514516c5bd3f7c` with the Homebrew mpv dependencies and the [macOS subtitle upload patch](other/mpv-macos-subtitle-upload.patch). From the root of the mpv checkout, with `IINA_SOURCE` pointing to this fork:

```bash
git apply "$IINA_SOURCE/other/mpv-macos-subtitle-upload.patch"
PKG_CONFIG_PATH="/opt/homebrew/opt/libarchive/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}" \
  meson setup build --prefix=/opt/homebrew -Dbuildtype=release -Dbuild-date=false \
  -Dlibmpv=true -Djavascript=enabled -Dlua=luajit -Dlibarchive=enabled \
  -Duchardet=enabled -Dvulkan=enabled -Dmanpage-build=disabled -Dhtml-build=disabled
ninja -C build libmpv.2.dylib
```

The patch uses synchronous subtitle texture uploads on macOS OpenGL to prevent stale or corrupted glyphs. Video decoding and Dolby Vision rendering still use the same GPU Next path.

The script packages the renderer into the app and applies a local ad hoc signature. Sparkle is disabled in this build so future upstream updates cannot replace the renderer or the learning mode. Rebuild the fork and run the packaging script again to update it.

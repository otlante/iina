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
- **Saved words window** — «Изучение языка → Сохранённые слова…»: list of words with context, translations and source provider.
- **Export** — Markdown and JSON (`Экспортировать в Markdown…` / `Экспортировать в JSON…`), from the menu or the saved words window.
- **Clear** saved words for the current video.

## Translation engines

Choose in «Изучение языка → Настройки перевода…»:

1. **Free online translator (no key)** — Google Translate (word + sentence) and dictionaryapi.dev (English phonetics / part of speech). No context-aware explanation.
2. **AI via API key** — any OpenAI-compatible Chat Completions API: OpenAI, OpenRouter, local Ollama (`http://localhost:11434/v1`), etc. Base URL, model and API key are configurable in the settings window.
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

- «Режим изучения языка» — toggle interactive subtitles for the current window;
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

The source uses `/usr/bin/curl` for Google Translate / API / ChatGPT requests to avoid App Transport Security restrictions and to support local HTTP AI servers (e.g. Ollama).

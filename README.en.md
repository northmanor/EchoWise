**English** | [中文](README.md)

# EchoWise

> An offline meeting assistant that understands you better the more you use it

EchoWise is a macOS meeting assistant (UI in English / Simplified Chinese): **record → offline on-device transcription → correction glossary → meeting notes**.
Recording and transcription happen entirely on your Mac; notes are written by a large language model (LLM) that you choose and configure yourself (you can also use a local Ollama model so nothing ever leaves your Mac).
Proper nouns and names you confirm are saved to a local correction glossary, so the longer you use it, the more accurate it gets.

Current version: **v0.01** (early release; feedback and bug reports are welcome)

---

## Table of Contents

- [Features](#features)
- [System Requirements](#system-requirements)
- [Installation](#installation)
- [Getting Started Guide](#getting-started-guide)
- [Configuring an LLM](#configuring-an-llm)
- [Privacy and Data](#privacy-and-data)
- [FAQ](#faq)
- [Building from Source](#building-from-source)
- [Code Structure](#code-structure)
- [Contributing](#contributing)
- [License](#license)

---

## Features

- **Recording**: Record from the microphone, and optionally capture the audio your computer plays at the same time (other participants' voices in an online meeting). Supports pause / resume. You can also import existing audio files, or import from "Voice Memos".
- **Offline on-device transcription**: Built-in whisper.cpp engine, using the `large-v3-turbo` model by default. No internet connection, no audio uploads; transcripts include timestamps.
- **Correction glossary** (core feature):
  1. During transcription, the correct spellings from the glossary are passed to the transcription engine as hints, improving accuracy at the source;
  2. Misspellings you have already confirmed are replaced automatically;
  3. The LLM finds new suspicious words and you decide on each one: accept the suggestion / keep as is / enter your own / skip this time. You can also play back the original audio clip containing the word;
  4. Your decisions are written to the glossary, so you won't be asked again. Typos you fix while manually editing notes are also suggested for the glossary.
- **Meeting notes**: Generate a **Corrected Transcript**, **Full Notes**, and **Brief Notes**; export as md / txt / docx, or copy with formatting into Word / Outlook.
- **Notes Q&A**: Ask questions about a meeting's notes, with text, Word, PDF, or image attachments (text in images is recognized on-device). You can also ask it to edit the notes directly, with undo.
- **Bilingual translation**: Translate notes into Chinese / English.
- **Auto mode** (optional): Reads the Teams meetings you have accepted from the Mac "Calendar" app, starts recording automatically when you join, and after the meeting automatically transcribes, corrects, and generates notes.
- **Projects and tags**: Organize meetings into project folders, keeping notes alongside project files; supports tags, pinning, filtering by tag, and full-text search.

## System Requirements

- macOS 14 (Sonoma) or later, on Apple silicon or Intel
- 8 GB of RAM or more recommended (the transcription model uses about 2 GB while running)
- About 2 GB of free disk space (the transcription model is about 1.6 GB)

## Installation

### Option 1: One-line install (recommended)

Open "Terminal" (Launchpad → Other → Terminal), paste the line below, and press Return:

```bash
curl -fsSL https://raw.githubusercontent.com/northmanor/EchoWise/main/install.sh | bash
```

The script downloads the latest package from [Releases](https://github.com/northmanor/EchoWise/releases), verifies its SHA-256, installs it into "Applications", and opens it. Installing this way **does not trigger the "unidentified developer" warning**. If you want to see what the script does first, open and read [install.sh](install.sh).

### Option 2: Download the installer

1. Download the latest `EchoWise-<version>.dmg` from [Releases](https://github.com/northmanor/EchoWise/releases).
2. Open the dmg and drag **EchoWise** into "Applications".
3. The first time you open it, macOS will warn that it "cannot verify the developer" or that "Apple cannot check it for malicious software" (the current installer is not notarized by Apple; you only need to handle this once):
   - **macOS 15 (Sequoia) and later**:
     1. Double-click EchoWise and click "Done" in the dialog (do not click "Move to Trash").
     2. Open **System Settings → Privacy & Security**, scroll to the bottom of the page, click **"Open Anyway"** next to "EchoWise was blocked", and enter your login password.
     3. Double-click EchoWise again and click "Open".
   - **macOS 14 (Sonoma)**: In "Applications", **right-click EchoWise → Open**, then click "Open" in the dialog.

### Updating

EchoWise automatically checks GitHub for a new version once a day (you can turn this off in **Settings → About**); you can also click the menu **EchoWise → Check for Updates...** at any time. When a new version is found, click "Download and Update": EchoWise downloads, verifies, quits, replaces itself, and reopens. Your meetings, settings, and permissions are all kept, and **you won't need to click "Open Anyway" again**.

If you can't reach GitHub (for example on a corporate network), put an `EchoWise-x.y.z.dmg` downloaded elsewhere into your "Downloads" folder (or choose a different folder in **Settings → About**), then click "Check for Updates".

### Option 3: Build from source

See [Building from Source](#building-from-source).

## Getting Started Guide

### Step 1: Complete first-time setup (about 2 minutes)

The first time you open EchoWise, a setup wizard appears:

1. **Welcome**: The transcription model (about 1.6 GB) starts downloading in the background at this step. You can continue setting up without waiting for it.
2. **Permissions and auto mode**:
   - **Microphone**: Required for recording; just click "Allow".
   - **Computer audio** (optional): Turn this on to record other participants' voices in online meetings. macOS will request the "System Audio Recording" permission (requires macOS 14.2+). EchoWise records audio only, never the screen.
   - **Auto mode and calendar** (optional): First add your Microsoft Exchange / Outlook account in **System Settings → Internet Accounts** and turn on "Calendars". EchoWise only reads the calendar and never modifies it.
3. **Choose an LLM**: Pick an LLM service for correction and writing notes (see [Configuring an LLM](#configuring-an-llm)). If you don't have one yet, click "Skip, use recording and transcription only for now".
4. **Fill in the configuration**: Enter the API key, service URL, and model name.
5. **Test the connection**: EchoWise sends a test message to confirm the service works.

### Step 2: Record your first meeting

1. Click the **Record** button in the toolbar to start recording. You can pause / resume at any time; click **Stop Recording** to finish.
   - Already have a recording? Use **Import Audio... (⌘O)**, or drag the audio file straight into the list on the left.
2. When recording ends, EchoWise runs three steps in order (you can switch to manual in Settings):
   - **Transcribe**: Converts speech to text on your Mac;
   - **Correction**: The LLM finds words that may have been misrecognized and asks you to confirm them in a dialog;
   - **Generate Notes**: Generates notes of the types you selected.

### Step 3: Confirm corrections so it keeps getting more accurate

Each item in the correction dialog is a word that may have been misrecognized:

| Action | Effect |
| --- | --- |
| Accept suggestion | Uses the LLM's suggested spelling and saves it to the glossary |
| Keep as is | The word was already correct; you won't be asked again |
| Enter your own | Type the correct spelling and save it to the glossary |
| Skip this time | No change this time; you'll be asked again next time |

You can click the play button to hear the original audio clip containing the word. Confirmed spellings are corrected automatically from then on. In **Settings → Correction Glossary** you can view, edit, enable by group, and import / export the glossary.

> Tip: In **Settings → Notes Defaults → Name Recognition**, enter your name along with the ways transcription often gets it wrong (for example, Alex is often recognized as Alec), and your name will be written consistently in the notes.

### Step 4: View, edit, and share notes

- At the top of the meeting page you can switch between **Brief Notes / Full Notes / Corrected Transcript / Raw Transcript**.
- You can edit the notes directly on the page.
- **Copy All** keeps headings, colors, and tables, so formatting is preserved when pasted into Word / Outlook; you can also export as md / txt / docx.
- On the **Q&A** page you can ask questions about the notes, for example "What action items came out of this meeting, and who owns each?".

### Step 5 (optional): Turn on auto mode

After turning on auto mode in **Settings → Recording & Auto Mode**, EchoWise will:

- Start recording only while a Teams meeting you have **accepted** is in progress, and only once you have joined with audio on;
- Pause when your audio is off, and stop when you leave the meeting;
- After the meeting, automatically transcribe, correct (only high-confidence words are accepted automatically; low-confidence ones are left for you to review), and generate notes according to your settings.

You can set allow-list / block-list keywords (for example, don't record meetings whose titles contain "Lunch" or "OOO"), a maximum recording length, and dates not to record.

> Please follow local laws and your organization's policies on recording meetings, and notify participants in advance when required.

## Configuring an LLM

EchoWise supports any **OpenAI-compatible** API (`/v1/chat/completions`). Select or add one in **Settings → Models**:

| Service | Service URL | Example model | Notes |
| --- | --- | --- | --- |
| **DeepSeek** | `https://api.deepseek.com/v1` | `deepseek-flash` | Cloud; needs only an API key; great value |
| **OpenAI** | `https://api.openai.com/v1` | `gpt-4.1-mini` | Cloud |
| **Ollama** (local) | `http://127.0.0.1:11434/v1` | `qwen2.5:7b` | Fully offline; no key needed |
| **Custom service** | Your service URL | Your model name | Qwen (Tongyi Qianwen), Kimi, corporate gateways, local proxies, etc. |

### Using DeepSeek (recommended for beginners)

1. Sign up on the DeepSeek open platform and create an API key.
2. In EchoWise, choose **DeepSeek**, paste the key, and click **Test Connection**.

### Using Ollama (fully offline)

```bash
brew install ollama          # or download and install from ollama.com
ollama serve                 # start the service (the installed app starts it automatically)
ollama pull qwen2.5:7b       # download the model (about 4.7 GB)
```

Then choose **Ollama (local)** in EchoWise and enter `qwen2.5:7b` as the model name. Larger local models give better results but use more memory.

### Adding a custom service

In **Settings → Models**, click **Add Custom Service** and fill in:

- **Name**: for example "Qwen" or "Company Gateway"; this appears in the source line at the top of the notes;
- **Service URL**: an OpenAI-compatible URL ending in `/v1`;
- **Model**: click "Fetch Available Models" to read them from the service, or enter one manually;
- **API Key**: enter one if the service requires it.

You can add multiple custom services and switch between them at any time. You can also temporarily use a different service when generating notes.

> API keys are stored only in the macOS Keychain and are never written to any file. Before sending content to an external service for the first time, EchoWise asks for your consent.

## Privacy and Data

- **Recordings and transcripts** are stored only on your Mac, and transcription never goes online.
- **Only the transcribed text is sent to the LLM**, never the audio; when you use local Ollama, no data leaves your Mac at all.
- **The correction glossary** is built up gradually by you on your Mac; the repository contains no preloaded organizational glossary.
- EchoWise **collects no usage data**; there are no analytics or telemetry.

Data locations:

| Content | Location |
| --- | --- |
| App data (meetings, glossary, transcription model) | `~/Library/Application Support/EchoWise/` |
| Default project folder (notes, etc.) | `~/Documents/EchoWise/主页/` |
| API keys | macOS Keychain (service name `app.echowise.provider`) |

To clean up old data, go to **Settings → Clear History** and delete recordings or entire meetings by date.

## FAQ

**On opening, I get "cannot verify the developer" / "Apple cannot check it for malicious software"?**
The installer has not yet been notarized by Apple, so you need to allow it manually the first time you open it: on macOS 15 and later, click "Open Anyway" at the bottom of **System Settings → Privacy & Security**; on macOS 14, right-click EchoWise → Open. See [Installation](#installation) for details. Using the [one-line install](#option-1-one-line-install-recommended) avoids this warning, and in-app updates won't show it again either.

**Right-click → Open has no "Open" button?**
macOS 15 removed this method. Follow the previous answer and click "Open Anyway" in **Privacy & Security**.

**Can't record other participants' voices in online meetings?**
In **Settings → Recording & Auto Mode**, turn on "Also record computer audio", and in **System Settings → Privacy & Security** allow EchoWise to record system audio (requires macOS 14.2 or later).

**Auto mode isn't recording?**
Check three things: calendar permission is granted; your Exchange / Outlook meetings are visible in the macOS "Calendar" app; and the meeting is accepted, you have joined, and your audio is on. The auto mode status in the toolbar shows the specific reason.

**Transcription is slow / not enough memory?**
Switch to the `medium` model in **Settings → Transcription**, and close other memory-hungry apps while transcribing.

**Transcription model download failed?**
In **Settings → Transcription**, switch the download source to the mainland China mirror (hf-mirror.com) and try again. File integrity is verified automatically after download.

**Can't connect to the LLM service?**
Click **Test Connection**; EchoWise reports the specific cause and suggestions (invalid key, wrong URL, model not found, timeout, etc.).

**Upgrading from the old iNotes?**
The first time you open EchoWise, meetings, glossary, settings, and API keys from the old version are migrated automatically, and your existing project folders continue to be used.

## Building from Source

Requires macOS 14+ and Xcode 16+ (Swift 6 toolchain); building the built-in transcription engine also requires `brew install cmake`. End users don't need any of these.

```bash
git clone https://github.com/northmanor/EchoWise.git
cd EchoWise

swift test                         # run unit tests
bash scripts/check_l10n.sh         # bilingual check: every Chinese UI string needs an English entry
bash scripts/build_whisper.sh      # build the bundled whisper-cli (universal binary, statically linked) -> Vendor/
bash scripts/build_app.sh          # produce dist/EchoWise.app (locally self-signed)
open dist/EchoWise.app
```

Releasing a new version:

1. Create a branch `chore/release-<version>`, update `VERSION`, add the new version's notes at the top of both `CHANGELOG.md` and `CHANGELOG.en.md` (e.g. "## 0.03 (2026-12-30)"), and open a pull request titled `chore(release): v<version>`.
2. Once it is green and merged, tag the merge commit on `main` and push only the tag:

   ```bash
   git switch main && git pull --ff-only
   git tag -a v<version> -m "EchoWise v<version>" && git push origin v<version>
   ```

3. The Release workflow on GitHub builds the universal dmg with `scripts/release.sh` and publishes the release, including the SHA-256 the in-app updater verifies.

To try a release build locally (no commit, no tag): `bash scripts/release.sh <version>` writes to `dist/release/`; or `bash scripts/package_dmg.sh` bumps the version interactively and packages. A published tag or installer is never changed or replaced; a bad release is fixed by the next version.

### Signing and notarization (maintainers)

With a notarized installer, new users can open the app with a double-click, without the "unidentified developer" warning. One-time setup:

1. Join the [Apple Developer Program](https://developer.apple.com/programs/) (US$99 per year).
2. In Xcode → Settings → Accounts → Manage Certificates, create a **Developer ID Application** certificate (an "Apple Development" certificate cannot be used for distribution).
3. Generate an app-specific password at [appleid.apple.com](https://appleid.apple.com), then save the notarization credentials:

   ```bash
   xcrun notarytool store-credentials echowise-notary \
     --apple-id <Apple ID> --team-id <TEAMID> --password <app-specific password>
   ```

Then, for each release:

```bash
bash scripts/notarize.sh           # sign → package dmg → submit for notarization → staple ticket → Gatekeeper self-check
gh release upload v<version> dist/EchoWise-<version>.dmg --clobber
```

> If the project lives in a synced folder such as OneDrive / iCloud, the build may fail with a "file was modified during the build" error. Add `--scratch-path /tmp/echowise-build`, or move the project to a non-synced directory.

## Code Structure

```
Sources/EchoWiseCore/   Core logic (UI-independent)
  Glossary              Correction glossary engine
  Suspects              Suspicious-word filtering and merging
  CorrectionLearning    Learning from confirmations and manual edits
  LLMProvider           OpenAI-compatible model adapters, built-in and custom services
  NotesPipeline         Prompts, detection, notes generation
  Transcriber           whisper.cpp transcription, AVFoundation transcoding
  AutoRecord            Auto mode rules (calendar, Teams, keywords)
  Store                 Meeting / glossary / decision-history persistence, Keychain
  Exporter              md / txt / docx export
Sources/EchoWise/       SwiftUI interface
Tests/EchoWiseCoreTests Unit tests (real-audio integration tests require ECHOWISE_IT_AUDIO)
scripts/                Build, packaging, icon, and transcription-engine build scripts
```

## Contributing

[Issues](https://github.com/northmanor/EchoWise/issues) and pull requests are welcome.

The workflow follows the shared northmanor [standards](https://github.com/northmanor/.github/blob/main/CONTRIBUTING.en.md): branch from the latest `main` → check locally → open a pull request (title like `feat(notes): export to PDF`) → `ci / Checks` and `ci / PR title` pass → squash merge. `main` is protected and cannot be pushed to directly.

- Run `bash scripts/ci.sh` (bilingual check + unit tests) before pushing; it is exactly what CI runs.
- When adding or changing interface text, add the entries `scripts/check_l10n.sh` lists to `Localization/en.lproj/Localizable.strings`.
- For user-visible changes, add a line to both `CHANGELOG.md` and `CHANGELOG.en.md`.
- **Please do not commit** internal organizational glossaries, real meeting recordings, transcripts, or notes, and never commit any API keys.
- Please use fictional project and person names in test cases.

## License

[MIT](LICENSE) © 2026 northmanor

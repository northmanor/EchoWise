# Release History

**English** | [中文](CHANGELOG.md)

## 0.04 (unreleased)
- Fix: when scrolling, the meeting list on the left ran underneath the bottom bar (tag filter, meeting counts, New Project). The list now ends above that bar, with some space between them.
- Fix: choosing a folder in Settings → Export & Import was sluggish. The chooser now opens as a sheet on the Settings window and starts in Documents or the folder you chose last time.
- With no meeting selected, the main area now shows a prominent “Start New Recording” button that does the same as “New Recording” at the top left.
- Fix: when an automatically recorded meeting ran late and the next meeting's start time came, EchoWise stopped the recording and started a new one under the next meeting's title that still captured the first meeting. It now switches only once it sees that you have joined the next meeting in Teams (a meeting window named after it). Meetings of one series (such as “… Review 2” and “… Review 3”) and meeting chat windows no longer count as joined, and nothing switches at the start time when window titles cannot be read.
- Fix: with “After recording: record + transcribe + correct” set, the automatic chain stopped at the “Confirm Transcription Language” sheet and waited. For automatic chains, the sheet now starts the transcription in the preselected language 30 seconds after detection if nobody responds; if you change the language, it waits for “Start Transcription”.
- “One-Click Recording” now also follows the “After recording” setting (always at least a local transcription) instead of transcribing only.
- New meeting numbers start with EW instead of IN (e.g. EW-20261224-170000); meetings that already have a number keep their IN number.

## 0.03 (2026-12-23)
- Confirm the meeting language before transcribing: before the first transcription and every “Transcribe Again”, EchoWise asks “Confirm Transcription Language” (中文 / English), detects the language on this Mac from a few clips of the recording and preselects it (e.g. “Detected on this Mac: 中文 (99% confidence)”). Transcription starts once you confirm. Each meeting remembers its confirmed language, and its notes and model prompts follow it.
- Fix: on a Mac with an English system, Chinese meetings were transcribed as English. The meeting language now defaults to Chinese instead of following the system language, and the setup assistant saves its choice even when you leave it unchanged.
- New Settings → Export & Import: export meeting data (projects, meeting files and the files under “00会议纪要” in each project, without recordings), the glossary, notes defaults, user settings, model services (without keys) and recording & auto mode to one folder, with a live percentage. After reinstalling or on another Mac, choose that folder to import; everything is ticked by default and you can choose projects. Meetings and files already on the Mac are not overwritten; the glossary, color tags and custom model services are merged. Account Type was removed in 0.01, so it is not exported.
- After an automatic recording or an import with auto-run, a notification asks you to confirm the language; “Transcribe Later” leaves that meeting untranscribed for now.

## 0.02 (2026-12-23)
- Meeting language (Auto-detect / 中文 / English): choose it on the setup assistant's welcome page and change it any time in Settings → Transcription. It is used for on-device transcription and sets the language of the prompts sent to the model and of the generated notes.
- With the English interface, saved content such as the notes' provenance line, glossary sources, suspect-word categories and the Q&A record is also shown in English.

## 0.01 (2026-12-22)
- Bilingual UI (Simplified Chinese / English): switch in Settings → About (or on the setup assistant's welcome page) between Follow System / 简体中文 / English. The app name stays EchoWise.
- Redesigned setup assistant: highlights that your data stays on this Mac, makes permission requests clearer, and lets you enter a custom enterprise LLM service right in the assistant.
- "Department" is now "Tags": tag meetings and filter by tag. The former color tag menu is now "Color Tags…".
- About now shows the product vision and a privacy statement.
- Removed the "Account Type" setting and the auto-record "Recording Ratio" setting for a simpler interface.
- Fix: launching no longer scans project folders (e.g. OneDrive) to measure storage, so macOS no longer prompts for OneDrive access at startup; storage is measured only when you open "Clear History".
- First open-source release: EchoWise, the offline meeting assistant that learns your vocabulary.
- Recording (mic + system audio), on-device offline transcription (whisper.cpp), correction glossary, meeting notes (Full / Brief), Q&A over notes, bilingual translation, export to md / txt / docx.
- Auto mode: reads accepted Teams meetings from the Mac Calendar, records automatically when you join, then transcribes, corrects and generates notes after the meeting.
- The correction glossary gets more accurate with use: spellings you confirm and typos you fix while editing are remembered. The glossary is stored only on this Mac.
- Choose your LLM: built-in DeepSeek, OpenAI and local Ollama, plus any number of custom, individually named OpenAI-compatible services.
- Upgrading from iNotes: app data, settings and Keychain keys are migrated automatically on first launch.
- One-line install (`install.sh`): downloads the latest release, verifies SHA-256 and installs into Applications, with no "unidentified developer" warning.
- One-click in-app updates: checks GitHub Releases (automatically once a day, can be turned off), downloads, verifies, replaces and relaunches; can still update from a local folder when GitHub is unreachable.

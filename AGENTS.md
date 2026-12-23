# EchoWise: notes for AI coding agents

## Git workflow

Follow the shared northmanor git workflow: the `git-workflow` skill, or
https://github.com/northmanor/.github/blob/main/skills/git-workflow/SKILL.md when the skill is not installed.
In short: branch from the latest `main`, run `bash scripts/ci.sh` before pushing, open a pull request with a
Conventional Commits title, squash-merge only after the required checks pass. Never push to `main` or move a
release tag.

## This project

- Checks: `ECHOWISE_NO_SANDBOX=1 bash scripts/ci.sh` (bilingual check + `swift test`). Inside an agent sandbox
  SwiftPM needs `ECHOWISE_NO_SANDBOX=1`.
- The project folder may be synced (OneDrive): keep build products in `/tmp`, e.g.
  `swift build --disable-sandbox --scratch-path /tmp/echowise-build`.
- Interface text: Chinese strings are the keys; every one needs an English entry in
  `Localization/en.lproj/Localizable.strings` (`scripts/check_l10n.sh` lists what is missing).
- User-facing changes get a line in both `CHANGELOG.md` and `CHANGELOG.en.md`, under the next version's heading.
- Release: pull request `chore(release): vX.Y` bumps `VERSION` and the changelogs; after merge, tag the merge commit
  (`git tag -a vX.Y -m "EchoWise vX.Y" && git push origin vX.Y`). The Release workflow builds the DMG with
  `scripts/release.sh` and publishes it; the in-app updater reads the SHA-256 from the release.
- Never commit real meeting recordings, transcripts, notes, organizational glossaries or API keys.

# Security and recovery

## Trust boundary

Use the switcher only for personal ChatGPT accounts that may access the same
local projects. A shared Codex home is a shared work environment. Local chats,
project settings, tools and integrations can outlive a login change.
Review the active account and its permissions before continuing work.

The switcher runs outside the macOS App Sandbox so it can request a normal
desktop quit and update the local Codex login. Build it from source you trust.
Never send anyone your `auth.json`, Keychain exports, browser callback URLs,
screenshots of verification codes or real session transcripts.

## How a switch works

1. Read the selected sign-in from the Mac's login keychain. Check that the
   active login, if present, belongs to a saved account.
2. Ask ChatGPT to quit and wait for it to exit. If it stays open, stop.
3. Read the active login again. Under Codex's `auth.lock`, check that the
   document is unchanged and save the latest version in the keychain so that
   token refreshes are carried forward.
4. Write a private replacement in the same directory and atomically rename
   it over `auth.json`. Check the resulting bytes. Leave chat files,
   SQLite databases and Codex settings in place.
5. Launch ChatGPT. If launch fails, try to restore the previous sign-in
   only while the file still contains the exact replacement.

A matching login document and a successful app launch establish local state.
Only OpenAI can confirm that a session is still valid. The app does not verify
JWT signatures itself. It reads identity claims to label and match local
profiles. Authentication is handled by Codex.

## Storage and removal

Saved profiles contain reusable credentials. The app uses the local macOS
login keychain for these profiles. The active file remains readable by your
macOS user. Adding an account and checking usage for an inactive account use
a temporary private Codex home. It contains a file-backed sign-in while the
official CLI runs. The switcher removes that directory when the operation
finishes. A crash or forced termination can interrupt cleanup.

Removing a saved profile deletes the switcher's copy and its usage snapshot.
The current Codex sign-in stays active. To uninstall, remove each saved profile
first, quit the switcher, then delete the app. If you have already deleted the
app, look for the service `local.codex-account-switcher.profiles` in Keychain
Access and remove only its entries.

## If something goes wrong

- **A switch was refused.** Finish work in all clients and close them normally.
  Check which account is active and save it again if needed. Keep Codex's
  configured storage and file permissions intact.
- **ChatGPT reopened with an unexpected account.** Stop before sending a
  message. Close other Codex clients and check the login in the official app.
  Reauthenticate through OpenAI if needed.
- **A local chat is missing.** Return to the account that created it. Avoid
  editing thread ownership, moving database files or publishing a share link.
- **You suspect a sign-in was exposed.** Use the account's security settings
  to sign out sessions, then remove the saved copy and sign in again.

For a security report, use a private channel with the maintainer. Include the
macOS, ChatGPT and Codex CLI versions and steps to reproduce using dummy data.
Keep sensitive details out of public issues.

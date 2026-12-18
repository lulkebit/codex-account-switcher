<img src="Packaging/AppIcon.svg" alt="" width="96" height="96">

# Codex Account Switcher

A small macOS menu bar app for choosing which of your personal ChatGPT accounts
Codex uses. Save your existing sign-in, add another through OpenAI in your
browser, then pick an account from the menu.

**Switching restarts the ChatGPT desktop app.** Finish any work in progress
first. All ChatGPT windows can close. The switcher keeps the local Codex home
in place so projects and local chat files stay on your Mac.

> [!IMPORTANT]
> The selected account determines identity, permissions and usage. Codex decides
> which conversations it displays and allows you to continue. If you resume a
> chat, earlier context and project files may be processed under the new account.
> Use this only with accounts you own and trust with the same project data.
> ChatGPT cloud history and subscriptions stay separate.

## Build and run

You need macOS 14 or later, a Swift 6 toolchain and the official ChatGPT
desktop app with the bundled Codex CLI. Install the desktop app in
`/Applications` or `~/Applications`. Start with a personal ChatGPT sign-in
using Codex's file-based credential storage.

From the repository root, run

```sh
swift test
./scripts/build-app.sh
open "dist/Codex Account Switcher.app"
```

The app runs in the menu bar without a Dock icon. To keep it, move the built
app to your Applications folder. The build uses ad hoc signing by default.
macOS may ask for Keychain access again after a rebuild.

To preview the menu with fictional accounts, quit any running copy of the
switcher and run

```sh
open "dist/Codex Account Switcher.app" --args --demo
```

## Launch at login

Open the switcher from the folder where you plan to keep it, then choose
**Launch at Login** in the menu bar. A checkmark means the switcher will
start when you sign in to your Mac. Choose the item again to turn it off.

If macOS asks for approval, allow Codex Account Switcher under **Login Items**
in System Settings. Reopen the menu to see the updated status. Only the
switcher starts at login. Your active Codex account stays the same.

To check the registration from Terminal, run

```sh
switcher="/Applications/Codex Account Switcher.app/Contents/MacOS/CodexAccountSwitcher"
"$switcher" --launch-at-login-status
```

Use `"$switcher" --enable-launch-at-login` to enable it. This leaves an
existing registration in place and exits with a nonzero status if macOS
requires approval or registration fails. Both commands exit before loading
accounts.

## First switch

1. Sign in to Codex in the ChatGPT desktop app and finish any running tasks.
2. In the switcher's menu, click **Save Current Account**. This saves the local
   sign-in in your Mac's login keychain.
3. Click **Add Account…** and choose the other email address in the OpenAI
   browser flow. Complete any verification there. The current desktop session
   stays active during setup.
4. Choose the other account in the menu. The restart begins immediately,
   without a confirmation dialog. After ChatGPT reopens, check the
   selected account in its profile menu before sending a message. Try a
   throwaway local chat first, then switch back and check again.

The checkmark identifies the account in the local login file. Other running
Codex clients, including terminals and editor extensions, may keep a previous
login. Finish those sessions before switching and start new ones afterwards.
Avoid running another account manager or signing in elsewhere during a switch.

## Check remaining usage

The menu shows the remaining percentage and reset time for each usage window
that Codex reports. **As of** tells you when the reading was taken. The app
requests a reading when you save, add or activate an account. Click **Refresh
Usage** to update all saved accounts without switching. If a request fails,
the menu keeps the previous reading and its timestamp.

To renew an inactive login, use **Add Account…** again with that account.
To forget a profile on this Mac, open **Saved Accounts** and choose **Remove**
for that email address.

## What stays on your Mac

| Data | Location |
| --- | --- |
| Saved sign-ins | The macOS login keychain, under `local.codex-account-switcher.profiles` |
| Active sign-in | The existing Codex `auth.json` in `~/.codex` by default |
| Projects and local chats | Their original Codex locations |
| Account IDs, usage snapshots and read times | Local app preferences |

The official CLI handles sign-in and usage requests. The switcher has no
backend and never asks for an email code, password or browser cookies. Treat
the active login file like a password. See [Security](SECURITY.md) for the
storage model and recovery steps.

## Limits

- Every switch is a manual choice. Each account keeps its own limits. Use the
  app in accordance with the [terms that apply to you](https://openai.com/policies/terms-of-use/).
- Session expiry, revocation or an OpenAI security check can require another
  browser sign-in. Saving a login cannot prevent that.
- This version targets one file-backed ChatGPT login at a time. It refuses to
  overwrite Codex's experimental multi-login files. API keys, managed workspace
  requirements, other authentication backends and custom desktop profiles are
  outside the supported setup.
- This is an independent project. OpenAI may change the storage format,
  authentication flow or local history behavior in a future release.

Read the [compatibility notes](docs/compatibility.md) for the reference
versions, sources and verification steps.

## Development

The Swift package has a native AppKit executable and a separate
`SwitcherCore` library. It has no third-party package dependencies.
Keep tests isolated from real accounts and use fabricated credentials.
Run `swift test` and `./scripts/build-app.sh` before submitting a change.

To include the optional integration test with two synthetic profiles in a
temporary macOS keychain, run

```sh
CODEX_SWITCHER_TEST_KEYCHAIN=1 swift test
```

The build uses macOS's file-based keychain for locally signed builds. Xcode
warns about the legacy APIs for opening a specific keychain and creating the
temporary test keychain. A public binary release still needs Developer ID
signing and notarization for a standard Gatekeeper installation.

## License

[MIT](LICENSE) © 2026 Codex Account Switcher contributors.

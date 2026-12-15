# Codex account switching on macOS

Research snapshot from 15 December 2026. The reference installations were
ChatGPT for macOS 26.1209.41427 with Codex CLI 0.177.4 and 26.1212.21740 with
CLI 0.178.0-alpha.5. Both use the bundle identifier `com.openai.codex`.
Checks covered the bundled CLI's experimental JSON schema, the corresponding
public source tags, the local login format and the signed app and CLI paths.
The app-server handshake was exercised with an empty profile. No live account
change was part of this research.

## What the clients support

| Question | Finding | Design consequence |
| --- | --- | --- |
| Can Codex switch two personal logins directly? | The [0.177.4 protocol](https://github.com/openai/codex/blob/rust-v0.177.4/codex-rs/app-server/README.md#workspace-switching-experimental) offers `accountSession/switch` for workspaces within a login. | Do not pass a second person's or account's ID as a workspace. Recheck the protocol with each release. |
| Can sign-ins be reused? | [Codex authentication](https://learn.chatgpt.com/docs/auth#login-caching) supports cached sign-ins and token refresh. A revoked or expired session may require a browser login. | Let Codex handle the browser flow. Preserve refreshed state before switching away. |
| Can both accounts see local chats? | [Local history by account](https://github.com/openai/codex/blob/rust-v0.177.4/codex-rs/app-server/README.md#local-history-by-account) allows clients to filter new chats by their creator. [The CLI picker uses this filter](https://github.com/openai/codex/pull/58918). | A shared home preserves local files. Visibility and permission to resume depend on the client and account. |
| Can the Mac app reopen a chat? | [Desktop deep links](https://learn.chatgpt.com/docs/app/commands#deep-links) address local threads and can start a new chat in a given folder. | A link cannot guarantee access. Never rewrite a chat's creator or modify the history database. |
| Can usage be displayed? | [The app server](https://learn.chatgpt.com/docs/app-server#6-rate-limits-chatgpt) reports usage percentages, windows and reset times for its current login. | Use the returned window lengths. Distinguish stale or missing data from unused quota. |

OpenAI's [ChatGPT account picker](https://help.openai.com/en/articles/20001068-using-multiple-chatgpt-accounts-on-web-and-mobile)
is documented for web and mobile. ChatGPT cloud history, files, subscriptions and
workspace permissions remain separate. A local login change can also affect
other Codex clients sharing the same home. Previous messages or project context
may be processed under the newly selected account when work resumes.

## Options considered

1. **Separate homes.** [A dual-profile launcher](https://github.com/edihasaj/codex-account-switcher)
   can keep both desktop instances open. Separate homes also separate local history.
2. **One home and an explicit login change.** [Still](https://github.com/245678000000/still-codex-switcher)
   and [Codex Account Switcher](https://liuzhao1225.github.io/codex-account-switcher/)
   describe a desktop restart so the new process picks up the selected sign-in.
   This is the closest match for shared local projects. These third-party reports
   are evidence of feasibility, not an OpenAI compatibility guarantee.
3. **Native multi-login support.** The [0.178.0-alpha.5 protocol](https://github.com/openai/codex/blob/rust-v0.178.0-alpha.5/codex-rs/app-server/README.md#saved-accounts-and-workspace-switching-experimental)
   adds `accountSession/add` but still documents workspace switching within
   the active login. The switcher refuses files containing linked logins
   (`other_sessions`) to avoid overwriting them. Verify that a released
   version can activate another login before adopting this path.

## Safety and verification

- Treat a Codex login document like a password. Keep saved sessions local and
  protect them with [macOS Keychain Services](https://developer.apple.com/documentation/security/keychain-services).
  Never collect passwords, email codes or browser cookies.
- Use a separate temporary home for enrollment. Leave the live home in place.
  File-based authentication needs the same locking and private atomic replacement
  as [Codex's storage implementation](https://github.com/openai/codex/blob/rust-v0.177.4/codex-rs/login/src/auth/storage.rs).
  Reject ambiguous stores and unsupported login formats.
- A [normal quit request](https://developer.apple.com/documentation/appkit/nsrunningapplication/terminate%28%29)
  can be refused or delayed. Wait for exit. Never force-quit the desktop app.
  Running terminals, IDE extensions and daemons may keep an earlier identity.
- Keep account choice manual. Each login retains its own limits. Follow the
  applicable [OpenAI terms](https://openai.com/policies/eu-terms-of-use/#using-our-services),
  including restrictions on circumventing rate limits.
- Test file failures, concurrent writers, expired sign-ins and cancelled exits
  on synthetic data. For an end-to-end check, use a harmless local thread and
  two personal accounts. Check the displayed identity, thread visibility and a
  successful reply after each switch in both directions. Check a fresh CLI
  separately if it shares the home.

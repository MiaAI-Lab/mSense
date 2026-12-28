# Changelog

## 29 December 2026

### Added

- **API access** in Settings and System shows which pages and editors your key can read. Refresh permissions after changing privileges, or copy a troubleshooting report.
- **Read-only mode** blocks configuration changes, service commands, VPN changes and firmware updates in mSense. The web console has its own login.
- **Change History** keeps the latest 200 results per firewall on this Mac, with separate demo history. Search by stage, filter by outcome or AI actions, and copy details. **Forget firewall** also clears its history.
- **Linked port forwards** can be switched on or off from My rules or Port Forwards. Review both effects together before confirming. Disabled pairs stay visible.
- **Ask AI** can show a read-only comparison of current and suggested values when editing is restricted. It flags unknown values and skips changes that already match.
- A [local Docker lab](Testing/README.md) supports opt-in API and traffic tests across four OPNsense releases.

### Changed

- mSense supports OPNsense 25.1 and later and adapts API routes and DHCP lease lookups to the release. On 25.1 and 25.7, use the console for port forwards and individual DNS blocklists.
- **OPNsense 26.7 applies rule changes immediately after confirmation.** There is no timed rollback or Keep changes button on this release. Make sure you have another way to reach the firewall before applying rules.
- Editing either default LAN allow rule requires acknowledging the risk of losing access. Ask AI cannot change these rules. Rule review warns when an earlier quick pass could bypass a block.

### Fixed

- mSense checks saved port forward addresses, ports and other restrictions before applying. If they differ, inspect pending settings in the console before reloading the filter.
- After a failed save, mSense can check the saved record without resending the change. **Unconfirmed** means the firewall may have received it. Check the current state before trying again.

## 1.0.0 - 28 December 2026

### Added

- **A ready-made download.** A DMG for Apple silicon and Intel, signed and checked by Apple. You no longer need Xcode.
- **Several firewalls.** Add as many as you like in Settings, give them names, and switch in the **Firewall** menu or at the bottom of the sidebar.
- A privacy policy in Settings.

### Fixed

- Settings scroll when they are taller than the screen.
- Changing the address no longer clears a key you just typed.

## 27 December 2026

### Added

- **Ask AI remembers your conversations.** It opens on the last one, also after you quit the app.
- A clock button lists earlier conversations. You can open them again, or delete one or all of them.
- Changes you applied stay marked as done in earlier conversations.

### Changed

- The newest 100 conversations for each firewall are saved on your Mac only. **Forget firewall** deletes them too.
- **Try again** replaces a failed question instead of repeating it.
- Ask AI says whether ads are being blocked. If it can't read a page, it says why, for example because the API user has no privilege for it.

## First release

- mSense, a native Mac app for OPNsense: live overview, firewall rules, aliases, NAT, DNS, blocklists, services, VPN and updates.
- Ask AI with your own Claude, Gemini or ChatGPT subscription, or your own model. It only suggests, and you review every change.

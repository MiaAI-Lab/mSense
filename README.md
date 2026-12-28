![mSense: your OPNsense firewall, as a native Mac app](Artwork/hero.png)

# mSense: a native Mac app for your OPNsense firewall

See and manage your [OPNsense](https://opnsense.org) firewall from your Mac. Built with SwiftUI and Liquid Glass, with no third-party dependencies.

mSense is an independent project. It is not affiliated with or endorsed by OPNsense or Deciso B.V.

- [What it does](#what-it-does)
- [Screenshots](#screenshots)
- [Requirements](#requirements)
- [Install](#install)
- [Connect your firewall](#connect-your-firewall)
- [Make changes safely](#make-changes-safely)
- [Ask AI](#ask-ai)
- [Using mSense](#using-msense)
- [Privacy and security](#privacy-and-security)
- [Troubleshooting](#troubleshooting)
- [Development](#development)
- [Changelog](CHANGELOG.md)
- [License](#license)

## What it does

- **Overview:** a plain summary of your network with live traffic, gateways, memory and services.
- **Firewall rules:** create, edit, duplicate and switch rules on or off. Every change is reviewed before it is sent. On supported releases the firewall undoes a rule change by itself unless you confirm it.
- **Ask AI:** describe a change or ask about your network. The answer comes from your own Claude, Gemini or ChatGPT subscription, or from your own model. The AI only suggests, and you review every change.
- **Devices, DHCP leases, live log:** see who is on the network and start a rule from any entry.
- **Aliases, port forwards, outbound NAT, DNS overrides, DNS blocklists, services:** the common settings in native screens.
- **VPN:** set up WireGuard, add devices with a QR code, or import a provider's `.conf` file.
- **Updates:** see new OPNsense releases with their notes, and install them from the app.
- **Several firewalls:** keep them all in one app and switch with a click.
- **Legacy rules:** a guided move from OPNsense's old rules to the new ones, with checks and a recovery copy.
- **Everything else:** the OPNsense web interface is available inside the app.
- **Your look:** OLED (true black) with silver by default. Light and dark themes and any accent color are in Settings.
- **Demo mode:** try all of it with sample data, without a firewall.

## Screenshots

All of them show the built-in sample data.

![The mSense overview](Previews/Overview.png)

| Firewall rules | New rule |
| --- | --- |
| ![List of firewall rules](Previews/Rules.png) | ![Creating a firewall rule](Previews/NewRule.png) |
| **Review before sending** | **VPN** |
| ![Reviewing a rule before it is sent](Previews/Review.png) | ![WireGuard VPN with two devices](Previews/VPN.png) |
| **Devices** | **OPNsense updates** |
| ![Devices on the network](Previews/Devices.png) | ![An available OPNsense update](Previews/Update.png) |
| **Settings** | **Light theme** |
| ![Settings with themes and accent colors](Previews/Settings.png) | ![The overview in the light theme](Previews/Light.png) |

## Requirements

| | |
| --- | --- |
| Mac | macOS 26 or later. Apple silicon or Intel. Tested on Apple silicon. |
| Firewall | OPNsense 26.1 is recommended. The minimum supported release is 25.1. Feature availability varies by release. See the [compatibility notes and local test lab](Testing/README.md). |

## Install

1. Download **mSense-1.0.0.dmg** from the [latest release](https://github.com/MiaAI-Lab/mSense-opnsense-mac-app/releases/latest).
2. Open it and drag **mSense** to **Applications**.
3. Open mSense from Applications.

The download is signed, and Apple has checked it for malicious software. You can also [build the app yourself](#build-it-yourself).

The app opens with sample data, so you can look around and practice changes before you connect anything. Nothing in the demo reaches a real firewall. Once you are connected, **Settings → Try demo** brings it back.

**To update:** quit mSense, download the new version and drag it to Applications again. Your saved connections are kept. If you built mSense yourself before, macOS may ask once for access to the Keychain. Choose **Always Allow**.

**To uninstall:** forget each firewall in **Settings**, then delete the app. Remove the API key on OPNsense too.

## Connect your firewall

mSense signs in with an **API key**, never with your OPNsense password.

### 1. Create a user for mSense

In the OPNsense web interface, open **System → Access → Users** and add a user, for example `msense`. A separate user lets you limit what the app can do and remove its access at any time.

### 2. Choose what it may do

Give the user only the privileges you need:

| For | Privilege |
| --- | --- |
| Overview and System | `Lobby: Dashboard`, `Diagnostics: Netstat` |
| Interfaces | `Status: Interfaces` |
| Gateways | `System: Gateways` |
| Devices | `Diagnostics: ARP Table` |
| Firewall rules | `Firewall: Rules [new]` |
| Aliases | `Firewall: Alias: Edit` |
| Port forwards | `Firewall: NAT: Destination NAT` |
| Outbound NAT | `Firewall: NAT: Source NAT` |
| Live log | `Diagnostics: Logs: Firewall: Live View` |
| DHCP leases | `Services: Dnsmasq DNS/DHCP: Settings`, `Services: DHCP: Kea(v4)` |
| DNS overrides and DNS blocklists | `Services: Unbound` |
| Download totals in Ask AI | `Diagnostics: Netflow configuration`, `Diagnostics: Network Insight` |
| Services | `Status: Services` |
| VPN | `VPN: WireGuard: Configuration` |
| Updates | `System: Firmware` |
| Configuration history | `Diagnostics: Configuration History` |
| Legacy rules and the guided move | `All pages` |

**If mSense should be able to save changes**, check that the API user does not have `System: Deny config write`. With this privilege, mSense can still read rules, but saving a change such as renaming a rule or disabling a port forward can return HTTP 500.

Most of these allow changes as well as reading. To make mSense read-only, also add `System: Deny config write`. This stops configuration changes, but not actions such as restarting a service or installing an update, so leave out `Status: Services` and `System: Firmware` too.

`All pages` gives full control of the firewall. Use it only if you need it, and remove it afterwards.

The names are from OPNsense 26.1 and can differ in other releases. A page without its privilege shows an error. The rest of the app keeps working.

### 3. Create the key

In the list of users, use the API key button in the user's row. OPNsense downloads a small text file with a `key=` and a `secret=` line. **It is shown only once.** Treat it like a password.

### 4. Connect

1. In mSense, choose **Connect firewall**.
2. Enter the firewall's address, for example `https://192.168.1.1`. Add the port if you changed it, for example `https://192.168.1.1:8443`.
3. Choose **Import key file** and pick the downloaded file, or paste the key and secret.
4. Press **Connect**.

### 5. Check the certificate

Most firewalls use a certificate they made themselves. mSense then shows its SHA-256 fingerprint and waits. Compare it with the certificate shown under **System → Trust → Certificates** on the firewall, or by a browser on a network you trust. If they match, confirm and press **Connect** again.

mSense accepts only that certificate from then on. If it changes, check the new one before you confirm it.

Finally, delete the downloaded key file and empty the Trash. The key is now in your Keychain.

### More than one firewall

Choose **Add** in **Settings**, or **Firewall → Add Firewall…** in the menu bar, and connect the next one the same way. Switch between them in the **Firewall** menu, or under the name at the bottom of the sidebar. The names can be changed in Settings.

- Each firewall needs its own address. Two at the same address count as one.
- You can't switch while a change waits for your confirmation or OPNsense is being updated.

## Make changes safely

> [!WARNING]
> A wrong rule can lock you out of your firewall or expose your network. Back up the configuration under **System → Configuration → Backups** first, and make sure you can still reach the firewall another way, such as its console.

**OPNsense 26.7 applies firewall rule changes immediately after you confirm.** OPNsense [removed the firewall-side rollback timer](Testing/README.md#why-267-has-no-timed-rollback). **Keep changes** cancels that timer, so it is unavailable on 26.7 too. If a rule cuts off your connection, waiting won’t restore access. Verify that you can reach the firewall through a separate console before applying the change.

- **Timed rollback** was verified on 25.1, 25.7 and 26.1.6. The firewall restores the previous rules after about 60 seconds unless you choose **Keep changes**. The timer runs on the firewall even if mSense loses its connection.
- **Your first rule:** save it switched off, then switch it on. The timer needs an earlier version to go back to.
- **NAT, aliases, DNS and services** have no timed undo. You confirm them directly.
- **Port forwarding** worked through the API on 26.1.6 and 26.7. On the tested 25.1 and 25.7 releases, use the OPNsense console. mSense checks the saved match and redirect fields before applying a forward. If they differ, inspect pending settings before reloading the filter.
- **Rule order matters.** An earlier quick pass can let traffic through before a block runs. On a fresh 26.7 install, the default IPv4 LAN pass already had sequence 1. Assigning a block the same number did not stop our test connection.
- Undoing also reverts other rule changes made since the timer started, so avoid editing in two places at once.
- mSense checks that the settings were saved. It does not test that traffic flows as you intended. Existing connections can outlive a rule change, so test with a new one.
- If the outcome of a change is unclear, mSense does not try again by itself. Check the firewall first.

## Ask AI

mSense is agent-native: say what you want in plain words, and an AI you already use looks at your setup, answers, and prepares the changes for you to approve.

![Asking mSense to make the home network more secure](Previews/AskAI.png)

| Block ads | See how much you downloaded |
| --- | --- |
| ![A DNS blocklist suggested for "Block ads on my network"](Previews/AskAIAds.png) | ![Yesterday's download and upload with a chart of the week](Previews/AskAITraffic.png) |

### Guide

No firewall at hand? Everything below also works in demo mode, with sample data.

**1. Choose your AI**

Press **Ask AI** in the corner of the window, or **⌘J**. Pick one of the four and press **Use**. To change it later, press the sliders button at the top of the panel, or go to **Settings → AI assistant**.

<img src="Previews/AskAIChoose.png" width="420" alt="Choosing between Claude, Gemini, ChatGPT and your own model">

| AI | What you need on your Mac |
| --- | --- |
| Claude | [Claude Code](https://code.claude.com/docs), signed in with `claude auth login` |
| Gemini | The [Antigravity](https://antigravity.google/docs) command-line tool, signed in with `agy login` |
| ChatGPT | [Codex](https://developers.openai.com/codex/cli), signed in with `codex login` |
| Your own model | Ollama, LM Studio or another OpenAI-compatible server |

For your own model, enter the server's address, for example `http://localhost:11434/v1` for Ollama. Press **Find models**, choose one, then press **Use this**. Add a key only if your server needs one.

With a subscription, mSense runs the tool that is already on your Mac and never sees its login. Questions count toward your plan's usage limits, and each company's terms apply.

**2. Read what is sent**

The first time you use an AI, mSense shows what it sends and what it never sends. Press **Continue** to agree. The full list is under [What is sent](#what-is-sent).

**3. Ask**

Type a question or describe a change, then press **Return**. Some to start with:

| You want to | Ask |
| --- | --- |
| Check your setup | "Make my home network more secure" |
| | "Are any of my rules risky?" |
| Change something | "Block ads on my network" |
| | "Block the living room TV from the internet" |
| | "Point files.home.arpa to 192.168.1.25" |
| Find something out | "Show me how much I downloaded yesterday" |
| | "Why can't the guest network reach the printer?" |

You can keep asking in the same conversation, for example "only the TV, not the speaker" or "explain the second step". The pencil button starts a new one.

mSense remembers your conversations. Ask AI opens on the last one, also after you quit the app, and the clock button lists the earlier ones.

**4. Review and apply**

An answer can come with cards, one for each change. Press **Review** on a card to open the normal editor, already filled in. Correct anything you like, press **Review changes** to see exactly what will be sent, then apply it. Nothing changes on your firewall before that.

When access is restricted, **Show** opens a read-only preview. For record edits, compare **Current** with the highlighted **Suggested** values. Unchanged fields are omitted. If the record cannot be read, current values appear as **Unknown**. Verify them on the firewall before making a manual change.

<img src="Previews/AskAIReview.png" width="600" alt="Reviewing a DNS blocklist before it is applied">

- Rule changes have the usual 60-second undo on supported releases. Other changes, such as blocklists, don't undo themselves; edit or delete them on their own page.
- A new rule is saved switched off. The card then offers **Switch on**.
- A suggestion with a value your firewall doesn't offer is refused.

**5. Done**

The card shows a check mark, and the change is on its page and in **Change History**.

To troubleshoot a suggestion, open **Change History** and look for the **AI** badge. Expand **Details** to see which step failed and why. **Unconfirmed** means the firewall may have received the change. Check its current state before retrying. mSense saves the latest 200 entries per firewall on this Mac, with a separate history for the demo. Use **Copy details** to save a record and review it for private network information before sharing.

<img src="Previews/AskAIDone.png" width="420" alt="The applied suggestion marked as done">

### Good to know

- **Blocking ads** uses OPNsense's individual DNS blocklist API. We verified it on 26.1.6 and 26.7. On 25.1 and 25.7 use the Unbound page in the console. It works for devices that use the firewall for DNS. If a website stops working, open the blocklist under **DNS Blocklists** and add the site to **Never block**.
- **Download totals** need **Reporting → NetFlow** switched on in OPNsense, and count from that moment. They cover the whole network, not single devices.
- **It can't do everything.** For settings it can't change, such as updates, the answer has a button that opens the right page.

### What is sent

- **Sent with each question:** firewall rules, aliases, NAT and DNS entries, the state of your interfaces, gateways and services, and the names and local addresses of your devices. The live log, DHCP leases and daily traffic totals are sent only when a question needs them.
- **Never sent:** your OPNsense key and secret, passwords, VPN keys, or the public address of your interfaces. An address you typed into a rule or alias is part of that rule and is sent.
- To keep everything in your own network, use your own model. A server outside it must use HTTPS.
- The tools run without access to your files, commands or the web. mSense deletes the conversation that Antigravity would otherwise keep on your Mac.

### What is kept

- The newest 100 conversations for each firewall are saved on your Mac only. mSense doesn't encrypt them, and leaves them out of Time Machine backups.
- Delete one or all of them from the clock button. **Forget firewall** deletes them too.

AI makes mistakes. Read each suggestion before you apply it, above all one that allows traffic.

## Using mSense

### Rules

- Changing **Default allow LAN to any rule** or **Default allow LAN IPv6 to any rule** could lock you out of your firewall. mSense asks you to acknowledge that risk before editing either rule. Ask AI can explain these rules but cannot change them.
- A new rule starts switched off. Pick a template or fill in the fields, then choose **Review changes**. A port range uses a dash, such as `8000-8100`.
- Lower sequence numbers run first within a priority group. **Run order** shows OPNsense's own list, including automatic rules.
- **Linked port forwards** use the OPNsense **Register rule** option. On 26.1 and 26.7, use the switch in either **My rules** or **Port Forwards**. Review the traffic and confirm both effects. mSense changes the forward once and OPNsense generates or withdraws its firewall rule. Disabled pairs remain visible in **My rules**. **Pass** permits traffic inline. **Manual** keeps the two records independent. On 25.x use the OPNsense console for legacy associations.
- **Legacy** rules open in OPNsense's original editor inside the app. **Copy to native draft** makes a switched-off copy for you to check. The original stays in place.

### VPN

- A checklist opens the firewall rules a VPN needs in the normal editor, so you review each one.
- Device keys are made on your Mac, shown once and not stored in mSense.
- An imported file that covers all internet traffic is added without rerouting your network.
- OpenVPN and IPsec are set up in the OPNsense console.

### Updates

A card shows when new OPNsense software is available. Installing always asks first and may restart the firewall. While it is open, mSense asks the firewall to look for updates once a day. You can turn that off in the update window.

### Keyboard shortcuts

| | |
| --- | --- |
| **⌘K** | Quick search |
| **⌘J** | Ask AI |
| **⌘1** to **⌘9** | Go to a page |
| **⌘N** | New rule |
| **⌘F** | Filter the list |
| **⌘R** | Refresh |
| **⌘Return** | Review an edit |
| **⌘,** | Settings |
| **Esc** | Close the details |

## Privacy and security

- The address, key and secret are stored in your Mac's Keychain. They are not synced.
- Away from home, connect through a VPN. Do not open the firewall's web interface to the internet.
- mSense talks to your firewall, and to an AI only if you set one up and ask it something. It has no accounts, analytics or servers of its own.
- **Forget firewall** deletes that firewall’s saved change history and AI conversations. Change history may include network addresses, configuration values and error messages.
- Ask AI conversations are saved on your Mac only, until you delete them.
- It requires HTTPS and refuses redirects.
- The OPNsense console inside the app has its own sign-in. **End session** clears it from the app. Sign out in OPNsense to end it on the firewall too.
- Exported configurations are not encrypted and contain secrets. Delete them when you no longer need them.
- If a key may have leaked, delete it in OPNsense under **System → Access → Users**.
- Never put a key file, configuration backup or real log in a GitHub issue.

## Troubleshooting

mSense checks API access when you connect. Open **Settings → API access** or **System → API access** and choose **Refresh permissions** after changing privileges. The check reads pages and blank editor forms without saving or applying anything. **Readable** confirms only that read. Denied or unavailable pages and editors are disabled. Expand **Troubleshooting steps** for help. **Copy report** includes the release family, API mode, checks and logical routes. It omits credentials, hostnames and raw errors.

The supported OPNsense APIs do not reliably expose all effective privileges for the current key. For accounts with `System: Deny config write`, enable **Read-only mode** in Settings and click **Connect** to save it. This also blocks service actions, VPN changes and firmware updates in mSense. The web console has its own login and permissions. When OPNsense explicitly reports the write restriction, mSense switches the connection to read-only. An unexplained HTTP 500 alone cannot establish that. A write-specific access denial disables the affected editor. After correcting permissions, refresh and choose **Allow another attempt** in API access. No change is retried automatically.

In **Change History**, select **AI only** and filter by **Failed** or **Unconfirmed**. Search terms match across the title, stage, result and details. For example, enter `save 500` to find saves with HTTP 500 errors.

| Problem | What to do |
| --- | --- |
| "Check your API key and secret" | Import the key file again, or create a new key. |
| "Access denied" | Add the missing privilege from the table above. |
| HTTP 500 during Save | Check the API user for `System: Deny config write` even if the error doesn’t mention permissions. This privilege can cause HTTP 500 on saves while reads still work. Keep it enabled for intentional read-only access. Compare **Change History → Details** with the firewall logs and check for saved or pending changes before retrying. |
| Cannot connect | Open the same address in a browser. Check that it starts with `https://` and has the right port. If macOS blocked it, allow mSense under **System Settings → Privacy & Security → Local Network**. |
| macOS keeps asking for the Keychain | Choose **Always Allow**. If you build the app yourself, the question returns after a rebuild unless the app is signed with an Apple Development certificate. You can create one in Xcode under **Settings → Accounts → Manage Certificates**. |
| "Not installed" next to an AI | Install its command-line tool and open Ask AI again. mSense looks in the usual places, such as `~/.local/bin` and `/opt/homebrew/bin`. |
| The AI needs you to sign in | Run the sign-in command from the table above in Terminal. |
| Legacy rules are missing | They need `All pages`. |

To test a saved connection from Terminal, run this. It only reads, and prints counts and field names.

```sh
/Applications/mSense.app/Contents/MacOS/mSense --check-connection
```

## Development

### Build it yourself

You need Xcode 26 or later. Tested with Xcode 27.3. Install it from the App Store and open it once, so it can finish setting up. Then, in Terminal:

```sh
git clone https://github.com/MiaAI-Lab/mSense-opnsense-mac-app.git
cd mSense-opnsense-mac-app
./build.sh
mv mSense.app /Applications/
```

The script makes an app for the kind of Mac it runs on. To update, quit mSense, run `git pull` and `./build.sh`, and replace the app in Applications.

### Tests

```sh
swift test                          # tests, no firewall needed
open -n mSense.app --args --demo    # demo mode, ignores the saved connection
```

The default tests use made-up records and an OPNsense simulator in memory. The Swift package keeps its original internal name, Harbor.

Use the [Docker lab guide](Testing/README.md) to boot an isolated OPNsense VM, run authenticated API tests and validate firewall changes with traffic between two Linux clients. The guide explains how to [use existing ISOs or extract verified archives](Testing/README.md#choose-installer-media). It also covers [checking the matching release tags](Testing/README.md#check-the-opnsense-api-source) in the [OPNsense API source repository](https://github.com/opnsense/core.git).

| Folder | Contents |
| --- | --- |
| `Sources/Harbor` | The app |
| `Tests/HarborTests` | Tests and the firewall simulator |
| `Testing` | Docker lab, release checks and validation results |
| `Artwork` | The icon, the script that draws it and the README image |

Reference: [API access](https://docs.opnsense.org/development/how-tos/api.html) · [Firewall API](https://docs.opnsense.org/development/api/core/firewall.html) · [Rule order](https://docs.opnsense.org/manual/firewall.html)

## License

[MIT](LICENSE)

# stew on your iPhone

When a request stays open while you are away from your Mac, stew sends it to your iPhone as a notification you can answer. The answer goes back to the Mac, and Claude gets it as if you had answered in the panel.

## How it behaves

- **When it pushes.** A request goes to the phone once it has been open 10 seconds (`phone.after`) and the Mac is idle (no keyboard or mouse input for 2 minutes, `phone.idleAfter`, Settings ▸ Remote ▸ Away after) or its screen is locked. Settings ▸ Remote ▸ Send requests offers "When I'm away" (the default), "Always" and "Never" (`phone.push`: `away`, `always`, `never`). A request you started answering on the Mac (typing a note, an answer or an input's value, moving between its questions or picking an option, see Time to answer in the README) is never sent, in any mode; one that was already sent stays on the phone.
- **Test.** Settings ▸ Remote ▸ Send test sends a test notification to that phone at once, whatever Send requests says, while the relay is connected. Answering it on the phone clears it; it never reaches the panel or the history.
- **The time limit still applies.** The notification shows when the time to answer runs out. More time on the phone adds the same time as ⌘E on the Mac.
- **Late answers.** When the time runs out on a permission request, question or input from a Claude Code session, the phone can still answer it for 24 hours, like a late answer from the Mac's History: an open request screen stays open and says "Time ran out", and History lists the request with Answer now. Approve, Deny, the question's answers or a typed reply then go to the Mac, which passes them to the session as a late answer, exactly as if you answered from its History, and the phone shows "Sent as a late answer". The History row then shows the late outcome, such as "Approved late". More time cannot bring a request back, a secret is typed in the app's masked field, never in a notification, and Approve on a request that is never allowed stays Mac-only. A request answered elsewhere or dismissed stays refused, and the phone says why. A request without a Claude session id (a `stew` call outside Claude Code) cannot take a late answer, so the phone refuses it as too late. The Mac remembers which phone may answer late only while it runs: after a restart, answer late on the Mac.
- **First answer wins.** When the request is answered anywhere (Mac, phone or another phone), times out or is dismissed, the phone's notification is replaced, without a sound, by one that says how it ended ("Answered on Studio", "Approved on Sam's iPhone", "Timed out", "Dismissed on Studio") and has no actions, so a stale Approve never remains. Opening the app clears those, and also clears the notification of any request that ended while no push could reach the phone, such as one that timed out while the Mac slept. A push for a request that already ended on the phone, such as a late update, never brings it back.
- **Opening a request stops the rush.** While a permission request, question or input is open on screen in the stew app, the Mac pauses its clock, the same as while you type a note on the Mac. The Mac panel shows "On <phone name>" with an iPhone symbol in place of the countdown, and the phone shows "No rush: the clock is paused while you answer." The clock runs again 30 seconds after you leave the request or put the app in the background, and other paired phones get the new deadline. Opening it again pauses it again, but only up to 15 minutes from the first open (Settings ▸ Remote ▸ Longest pause while open on iPhone, `phone.viewingCap` in seconds); then the request times out, and Claude is told it was open on your iPhone that long. iOS does not tell the app when you expand a notification, so only an open request screen pauses the clock.
- **More time everywhere.** Permission, question and input notifications offer More time when the request has a time limit, and so do the request, question and input screens in the app. It works like ⌘E on the Mac.
- **Hard denies stay on the Mac.** A call that auto mode or stew's check says is never allowed can be approved on the Mac only. The phone shows it and offers Deny and More time, but no Approve.
- **Severity.** The notification and the request screen show the risk check's level ("High risk") and its line on whether the action can be undone. For high and critical requests, the notification has no Approve: it offers Review, which opens the request in the app, plus Deny and More time. Approve in the app then shows a confirmation sheet that restates the action, the command (secrets masked) and the reversibility line, before Face ID or the passcode. For critical, you hold Approve down for about 1.5 seconds, and the sheet says it cannot be undone. Settings ▸ Agents ▸ Risk check ▸ Extra confirmation on iPhone sets which levels get the sheet: High and critical (the default), Critical only, or Off. The Mac refuses an approval of such a request that does not say it went through the sheet, so a stale notification action cannot skip it, and an app from before severity gets a refusal that asks to update it.
- **Approve needs an unlocked phone.** On a locked phone the Approve action asks for Face ID or the passcode first. On an unlocked phone, and on the Watch while it is unlocked on your wrist, iOS does not ask again. Approve in the app always asks. Deny and More time never ask.
- **Risk check first.** A request waits while its risk check runs, so the phone sees the verdict and a hard deny never arrives with an Approve.
- **Questions.** A single question offers its options (up to 4) and "Other…" with a text field. Several questions, or a multi-select question, open the app.
- **Inputs** (`stew input`) go out under the same rules as questions. The notification shows the question and why, with a **Reply** text field (its placeholder is the input's `--placeholder`). The app shows the same field. With `--pattern`, the phone refuses a reply that does not match before sending it, saying what is expected in the `--format` words when Claude gave them, and the Mac checks it again and refuses it too, so the request stays open for a reply that fits.
- **Secret inputs** (`--secret`) go out too. You type a secret on the Mac or in the stew app, never in a notification: a notification text field cannot hide what you type. The notification shows the question, why, and "Enter it on your Mac or in the stew app.", with three actions that need no Face ID. **Enter in app** opens the request in the app, which has a masked field checked against the same `--pattern` and `--format` as on the Mac. **Give me 5 min** adds 5 minutes to the clock on the Mac and on the phone. **I'll enter it later** ends Claude's wait at once with `"status":"later"`; you then enter the secret on the Mac in History, or in the app from its History, and it reaches the session as a late answer. A secret typed in the app goes to the Mac end-to-end encrypted like any answer, and the phone never writes it anywhere: not to its shared state, its history, its notifications or its logs. The Mac checks it again and handles it exactly like a secret typed in its panel: never in its history, logs or files, and a late one held in the daemon's memory only, until the session's next hook fetches it. The Mac never sends a secret to the phone, and it refuses a secret sent as a plain reply. A Mac from before this feature does not mark its secrets as enterable in the app, so the app then shows "Enter it on your Mac" without a field.
- **Notifications** (`stew notify`) arrive without actions.
- **stew's own notices stay on the Mac.** The notices stew shows by itself, "stew updated to 0.2.0", "stew 0.2.0 is available" and "3 requests timed out while you were away", are about the Mac and never go to the phone.
- **Needs items** (`stew needs`) go out once they have been open 10 seconds, also while you are at the Mac, because they have no deadline and the task often takes you away from the desk. "Never" still sends none. The notification shows the title, why, the steps and the commands with secrets masked, with Done and Not now. When Claude named the Done button (`--done`) or offered other answers (`--answer`), the actions carry those labels: Done with its label, each other answer, then Not now, in a notification category made for that item. Done and the other answers need no Face ID; Done ends the item on the Mac as Done, another answer ends it as Answered, and Claude learns which label was picked. The Mac takes an answer only when the item offers that label, so an answer from a stale or forged notification is refused. Done keeps its old form on the wire, so an iPhone app from before the labels still ends such an item with Done. Not now only clears the notification; the item stays open on the Mac. An item you parked with Not now on the Mac is not sent. The phone's history uses the Mac's labels: Done, Dismissed, Resolved by Claude, Answered in session, Moved on.
- **Apple Watch** shows the same actions, without a watch app.

## Pairing

1. On the Mac: Settings ▸ Remote ▸ Pair device ▸ iPhone. stew shows a QR code. The same code is a `stew://pair?code=…` link that you can copy and paste on the phone instead. The code works for 10 minutes and for one phone; Settings counts down the time it has left. A copied code leaves the clipboard after a minute.
2. On the iPhone: in the stew app, tap Pair a Mac and scan the code, or paste it.
3. The iPhone shows six digits. Type them on the Mac. The Mac never shows them, so they can only come from your phone. If the phone shows none (another device used the code first), reject on the Mac.

![Settings ▸ Remote while a code waits to be scanned](images/settings-remote-pairing-light.png)

![The iPhone shows six digits](images/iphone-app-pair-verify-light.png)

![Settings ▸ Remote asks for the six digits](images/settings-remote-confirm-light.png)

A Mac can pair with several phones and a phone with several Macs. Each pairing has its own id, its own pairing secret and its own key. Unpairing on either side removes the pairing on both.

## Account

The iPhone relay is the one part of stew that needs a plan. Everything else in stew is free and works without an account.

- **Sign in.** Settings ▸ Account ▸ Email, then Send sign-in email. The email has a link and a 6-digit code: click the link, or type the code in Settings. The Mac sends the account service the address and this Mac's name, which the email shows so you can tell where the sign-in came from. The first sign-in creates the account and starts a free trial, no card needed.
- **Plan.** Settings ▸ Account shows the plan: a trial with the days left, stew Pro with its renewal or end date, a payment problem, or expired. Subscribe opens the checkout in your browser, and Settings updates by itself once the payment is through. Manage billing opens Stripe's billing page, where you change the payment method, see invoices or cancel.
- **Where you heard about stew.** Once after sign-in, Settings ▸ Account asks where you heard about stew: pick a source (Other takes a line of text), then Send, or Skip. It is optional, and it does not come back after Send or Skip on this Mac. The account service keeps the answer with the account and deletes it with the account. A server without the question does not show it.
- **Voucher code.** A code typed in Voucher code goes to the checkout with the plan you pick; Stripe's checkout checks it and shows the discount, and you can correct it there.
- **App Store.** A subscription bought in the iPhone app shows as stew Pro (App Store) with its renewal or end date. Apple bills it, so it is managed on the iPhone (Settings ▸ Apple Account ▸ Subscriptions) and Settings has no Manage billing for it. While it renews, Settings says the web plan costs less: to switch, cancel the App Store subscription on the iPhone, then subscribe on the Mac. Once it no longer renews, Subscribe shows again, and the web plan starts when the App Store period ends, so the same days are never paid twice; the voucher code is then typed on the checkout page. Once subscribed, a Web plan row names that plan and when it starts.
- **Gift.** A gifted membership shows as stew Pro (gift) with the date it ends. You can still subscribe during a gift, so stew Pro carries on after it; beside a paid plan, Settings shows the gift only when it lasts past the paid period.
- **Plan needed.** When the relay refuses a pairing for want of a plan, Settings ▸ Remote shows "Plan needed" with Open Account, which goes to Settings ▸ Account.
- **How the relay learns the plan.** With a plan, the account service hands the Mac a signed lease. The Mac asks for the account at launch, once a day, after you sign in, when Settings ▸ Account opens (at most once a minute), and while it waits for a payment; while the relay stops a pairing for want of a plan and the account has none, every 5 minutes, so a subscription bought on the iPhone reconnects the Mac within minutes. It sends each new lease to the relay of every pairing whose relay says it takes leases (`"leases": true` in `/v2/info`), and with each new pairing. The relay checks the lease's signature and keeps its end date on the pairing. The phone link keeps running when that fails; a pairing the relay stopped for want of a plan connects again once its relay has a lease.
- **Session.** The session token is in the login keychain (service `nl.koode.stew.account`). Sign out removes it here and on the server; `stew uninstall` removes it here. Delete account cancels a web subscription at once and deletes the account and its data, but cannot cancel an App Store subscription: cancel that on the iPhone, or Apple keeps billing it; paired iPhones keep working until the relay's copy of the lease runs out.
- **Server.** `account.server` in `~/.config/stew/config.json` sets the account service, `https://account.stewcli.com` by default, for development against a local relay.

## Configuration

The `phone` object in `~/.config/stew/config.json`. Every field is optional.

```json
{ "phone": { "push": "away", "after": 10, "idleAfter": 120, "relay": "https://relay.stewcli.com" } }
```

- `push`: `away`, `always` or `never`. An unknown value counts as `away`.
- `after`: seconds a request must be open before it is sent. `0` sends it at once (stew checks every second). Settings offers Instantly, 3, 5, 10 and 30 seconds, 1 and 2 minutes.
- `idleAfter`: seconds without keyboard or mouse input before the Mac counts as away.
- `relay`: the relay for new pairings, `https://relay.stewcli.com` by default. Each pairing keeps the relay it was made with, so change this before pairing. Settings offers `https://relay.stewcli.com` and `https://relay-next.stewcli.com`, which gets new relay versions first. Any other URL, such as a relay of your own, goes here and shows in Settings as set in config.json.

![Settings ▸ Remote with the relay picker](images/settings-remote-relay-light.png)

## iPhone app

The stew app for the iPhone (`nl.koode.stew.ios`) and its notification service extension use the same `StewLink` code as the Mac for every message, key and sentence, so the phone and the Mac say the same thing. The app is not in this repository; it is distributed through TestFlight while stew is in beta.

![A permission request on the iPhone, with its actions](images/iphone-notification-expanded-permission-light.png)

Needs items show the same parts as the Mac panel: the title, Why, the steps, the commands with secrets masked, and the links. Done (with Claude's label for it) and the other answers tell Claude how to go on and ask for no Face ID, because they run nothing. Not now sends nothing: the notification goes, and the item stays in Requests and on the Mac. Needs items have no time limit, so they never show as missed.

![A needs item on the iPhone, with Done and Not now](images/iphone-notification-expanded-needs-light.png)

Questions follow the Mac panel's rules: a single-select option answers and moves on, multi select toggles until Confirm, and Other… takes typed text. The last question of a set always shows Submit, so a send that failed can be tried again. Submit or Confirm while a question has no answer goes to the first open question and says so ("Q1 has no answer yet."), as ⌘↩ does on the Mac; it never does nothing. While the answer goes out the button shows "Sending…". When it fails or the Mac refuses it, the reason shows on the screen under the buttons, which scroll into view, and the answers stay as they were for another try. The Mac also writes every refusal of a phone answer to its log.

![Submit with a question left open](images/iphone-app-question-incomplete-light.png)

![An answer that could not reach the Mac](images/iphone-app-question-send-error-light.png)

![An answer after the time ran out, sent as a late answer](images/iphone-app-question-late-sent-light.png)

Inputs show the question, Why and an Answer field; Send stays off until the answer fits the pattern. A secret shows a masked Secret field with Send, and Give me 5 min and I'll enter it later under it. From an older Mac it shows "Enter it on your Mac" with only those two.

![A secret input on the iPhone, with its masked field, Give me 5 min and I'll enter it later](images/iphone-app-secret-light.png)

An iPhone app from before inputs cannot read an input request: its notification keeps the relay's generic text ("A request is waiting on your Mac."), and its Requests list skips it. Answer it on the Mac, or update the app.

## Security

- **End to end.** Every message is encrypted with ChaCha20-Poly1305 and signed with the sender's Ed25519 key. The key comes from HKDF-SHA256 over the X25519 shared secret of the two devices, salted with the 32 byte pairing secret from the QR code.
- **What the relay sees.** The pairing id, the phone's push token, the public keys, and for each message: its kind (request, update, resolved, answer, result, hello, unpair), the sender side (mac or phone), the request id, the message id and the expiry. It never sees the session, the command, the question or the answer. Plaintext is padded to 256 byte blocks, so message sizes do not tell approve from deny. Message order still shows one thing: More time is followed by an update, a final answer by a resolved message.
- **What the relay cannot do.** It cannot read or forge a request or an answer: it does not have the pairing secret, so it cannot derive the key, and it does not have the private signing keys. A relay that swapped in its own keys during pairing would fail on the encryption, and the six digits would not match. A relay that holds an answer back cannot apply it later: the Mac refuses answers more than 30 seconds old.
- **Images.** A request's images reach the phone as blobs on the relay. The Mac makes a smaller copy of each (at most 1600 pixels on the long side, JPEG or PNG, without the file's metadata such as location), encrypts it with the pairing's key, and uploads the ciphertext. The relay sees only each blob's size, which request it belongs to and when it goes. It deletes a request's blobs when the Mac says the request ended, and after 24 hours at the latest. A request that timed out and can still be answered late keeps its images until it is answered or dismissed, within those 24 hours; the Mac keeps at most 12 such images there and deletes those of the oldest requests first. Only the pairing's phone, or paired Mac, can download them. A paired Mac downloads a request's images when the request arrives. It deletes them when the request ends, unless the request timed out: its History then keeps them with the entry.
- **Replays.** Each message has a unique id and an expiry. The receiver refuses expired messages and message ids it has already seen, and the Mac takes only the first answer to a request. The Mac keeps seen ids in memory only; request ids are new each run, so an answer from before a restart finds nothing to answer.
- **Keys.** On the Mac, the private keys and pairing records are in the login keychain (service `nl.koode.stew.link`). On the iPhone they are in the app group keychain shared by the app and its notification extension.
- **No self-approval.** A phone counts only after the user types its digits on the Mac. A process on the Mac that took a copied code and registered first gets no further: the real phone shows no digits, so there is nothing to type. Pairing through the socket exists only in the headless test daemon.

## Wire protocol

This section is the contract between the Mac, the relay and the phone. Swift types are in `Sources/StewLink`.

### Encodings

- JSON bodies carry binary fields (keys, ciphertext, signatures) as standard base64 with padding.
- The `authorization` header carries its nonce and signature as base64url without padding.
- Ids (pairing, request, message) are 1 to 64 characters of `A-Z a-z 0-9 - _`.
- Times on the wire are Unix seconds.

### Envelope

```json
{ "v": 1, "pairingId": "…", "kind": "request", "sender": "mac", "requestId": "…",
  "messageId": "…", "replyTo": "", "expiresAt": 1800000000,
  "ciphertext": "<base64>", "signature": "<base64>" }
```

- `kind`: `hello`, `request`, `update`, `resolved`, `answer`, `result`, `unpair`.
- `sender`: `mac` or `phone`.
- `requestId`: the request the message is about; `pairing` for hello and unpair.
- `replyTo`: for a result, the message id of the answer it replies to; empty otherwise.
- `ciphertext`: ChaCha20-Poly1305 combined box (12 byte nonce, ciphertext, 16 byte tag). The associated data is the header below.
- Header: the lines `stew-link/1`, pairingId, kind, sender, requestId, messageId, replyTo, expiresAt, joined with `\n`.
- `signature`: Ed25519 over the header, `\n`, and the ciphertext as the same base64 text the JSON carries.

### Relay

The relay forwards envelopes between the two devices and sends Apple push notifications to the phone. It cannot read or forge them (see Security). The relay protocol has a version of its own, separate from the envelope's `v`: stew speaks version 2, and version 1 with a relay from before version 2. Its paths start with `/v2/pairings/{pairingId}`:

| Method and path | Caller | What it does |
|---|---|---|
| `GET /v2/info` | anyone | Lists the protocol versions the relay serves, with its limits and timers |
| `POST /claim` | Mac | Claims a new pairing id with the Mac's signing key and the SHA-256 of a registration token derived from the pairing secret |
| `POST /device` | phone | Registers the phone's push token and keys with that token (once), later updates the push token with a signed call. Another Mac in the phone's part registers without a push token |
| `GET /socket` | either | The Mac's WebSocket (subprotocol `stew.relay.2`), on which the relay passes on the phone's hello, answers and unpair. Signed with `side=phone`, the phone side's WebSocket, on which another Mac in the phone's part gets the Mac's requests, updates, resolved messages and unpair, with the same `seq` and acks |
| `POST /messages` | either | Takes an envelope. A Mac request is stored until it is resolved and pushed to the phone; a phone answer goes to the Mac and waits up to 10 seconds for the Mac's result |
| `GET /pending` | phone | Returns the open and recently resolved requests |
| `POST /blobs` | Mac | Stores one encrypted request image (see Images) and returns its id |
| `GET /blobs/{blobId}` | phone | Returns that image's ciphertext |
| `DELETE /requests/{requestId}/blobs` | Mac | Deletes every image of a request that ended |

- Before it claims a pairing id or connects, stew asks `GET /v2/info`. It speaks v2 when the relay lists 2, and v1 only when the relay has no `/v2/info`. A relay that answered v2 once is not talked down to v1.
- Every call and the socket upgrade carry `stew-client: mac/<version>` or `stew-client: iphone/<version>`. `GET /v2/info` may list the oldest version it serves per platform, `"minimumVersions": {"mac": "0.4.0", "iphone": "1.1.0"}`, and any other call from an older client gets 426 `client_too_old` with `platform` and `minimumVersion`. Versions compare number by number, with a missing number counting as 0. A client that is too old stops sending to that relay and says to update, and asks `GET /v2/info` again every 10 minutes in case the relay no longer needs it. 426 is also `unsupported_protocol`, so the code tells the two apart; on a refused socket upgrade, whose body the Mac cannot read, `GET /v2/info` does.
- Calls without an envelope carry `authorization: Stew-Ed25519 side=…, ts=…, nonce=…, sig=…`: an Ed25519 signature over the method, path, side, time, a random nonce and the SHA-256 of the body. The relay refuses a time more than 300 seconds off and a nonce it has seen. No credential is ever in a URL.
- The relay checks every envelope's fields, its expiry (at most 7 days ahead), its signature against the sender's stored key and its message id, and limits the rate per pairing and per client address. The same envelope sent again gets its first outcome back, so a phone that lost the response to an answer sends it again and gets the Mac's result, which the relay keeps.
- Errors are JSON, `{"error": "<code>"}`, and both sides act on the code, not the status. v2 never answers 502 or 504, because Cloudflare puts its own page in place of an origin's 502 or 504; an answer the Mac did not confirm within 10 seconds is 503 `mac_timeout`, next to 503 `mac_offline`. A 5xx without a code is a proxy's page, so stew treats it like a dropped connection and sends the same envelope again.
- Every frame on the Mac's socket has a `seq`. The Mac acks the highest one it has handled, and on each connect the relay sends every frame above the last ack again, so nothing for the Mac is lost on a dropping socket.
- The Mac pings every 25 seconds and reconnects when no pong comes within 10. It acts on the relay's close codes: after an unpair it stops and forgets the pairing, after a replaced socket it waits a minute.
- A push carries the envelope when it fits in 4 KB; otherwise the notification extension fetches it from `GET /pending`. When a request ends, a closed push replaces its notification without a sound and without actions. `resolved` is final: an update that arrives after it changes nothing.

Two Macs pair as two pairings, one per direction: each Mac is in the phone's part of the other's. The joining Mac says so in its hello (`isMac`), and after the user allows it on its panel it hands the code of its own pairing over as an answer with request id `peer-link` and the choice `peerLink`. The other Mac joins that pairing, and the first Mac takes it without digits only from the keys it already paired with (`Sources/stew/PeerRelay.swift`).

### Images

A relay that keeps images says so in `GET /v2/info`: `"blobs": true`, with `maxBlobBytes` (ciphertext, 2 MiB on stew's relay), `maxBlobsPerRequest` (3) and `maxBlobLifetimeSeconds` (86400). Without `blobs`, the Mac sends no images and sets `imagesOnMac` in the request, so the phone can say they are on the Mac.

- The Mac seals each image with ChaCha20-Poly1305 under the pairing's key, with the associated data `stew-blob/1`, pairingId, requestId and the image's index, joined with `\n`. The blob is the combined box: 12 byte nonce, ciphertext, 16 byte tag.
- `POST /v2/pairings/{pairingId}/blobs`, signed by the Mac, with `{"requestId", "expiresAt", "ciphertext"}`. `expiresAt` is the request's deadline plus a minute, or 24 hours from now for a request that can be answered late; the relay keeps no blob longer than `maxBlobLifetimeSeconds`. It answers 201 with `{"blobId", "byteSize", "expiresAt"}`. The blob id is 22 characters of base64url, 128 random bits chosen by the relay. Refusals: 413 `blob_too_large`, 409 `too_many_blobs`, 503 `blobs_unavailable`, and the usual auth, pairing, rate and plan codes.
- The request (`LinkRequest.images`, inside the ciphertext) lists, per image: `index`, `blobId`, `byteSize`, `sha256` (lowercase hex of the blob), `width`, `height`, `format` (`jpeg` or `png`), `question` and `option` for an image on a question's option, and `expiresAt`, the expiry the relay answered with. Each phone gets its own copy of the request, since each pairing has its own blobs, once its own uploads ended: at once when its relay keeps no images, and after 30 seconds at the latest, without the images still on the way. `imagesOnMac` counts the images a phone did not get. Once an image's `expiresAt` passed while the request is still open, such as a needs item, the phone counts it as on the Mac.
- `GET /v2/pairings/{pairingId}/blobs/{blobId}`, signed by the phone, returns the blob as `application/octet-stream`, or 404 `unknown_blob` once it is gone. The phone checks the size and the SHA-256 before it decrypts; a missing image leaves the request answerable.
- `DELETE /v2/pairings/{pairingId}/requests/{requestId}/blobs`, signed by the Mac, answers 204. The Mac sends it when the request ended: answered, dismissed, or timed out without a late answer to wait for.

The Mac's side is in `Sources/StewLink` (the v2 header, frames and close codes in `RelayProtocol.swift`), `Sources/stew/RelayConnection.swift` and `Sources/stew/PhoneLink.swift`.

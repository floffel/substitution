# Privacy Policy

**Substitution** is available on Android, iOS, Web, Windows, Linux and macOS.  
Contact: hello@substitution.art

---

## 1. Matrix Protocol

Substitution uses the Matrix protocol. Substitution is a **client only** — it does not host or control any servers. All data (posts, messages, files) is stored on the Matrix homeserver you choose to connect to. The data protection policy of that homeserver applies to you.

For convenience, one or more public servers are offered as defaults. The Substitution developers do not guarantee their trustworthiness. Users are informed of which server they are connecting to before they do so.

More information: [https://matrix.org](https://matrix.org)

## 2. Local Database Cache

Substitution caches some data received from the server in a local SQLite database on your device. This cache is cleared when you log out. You can also delete all locally stored data by deleting the app.

## 3. Encryption

All communication between Substitution and your chosen Matrix homeserver is protected by **transport encryption** (TLS). Substitution additionally supports **end-to-end encryption** (E2EE) for messages, so that only conversation participants can read them.

## 4. App Permissions

### Internet Access
Required to communicate with the Matrix server.

### Read External Storage / Files
Users may share files and images from the device. Files are only uploaded when explicitly chosen by the user.

### Push Notifications
Push notifications are optional and off until you turn them on in **Settings → Push**. Substitution does not use Google Firebase or Apple APNs on Android and Linux: it uses [UnifiedPush](https://unifiedpush.org/), where you install the distributor you trust (ntfy, Conversations, your own) and the app talks to that instead. When push is enabled:

- The distributor issues an endpoint URL, and the app registers it as a Matrix pusher on **your** homeserver. The endpoint is a secret: anyone holding it can wake your device.
- Pushes are sent in `event_id_only` format. They contain at most a room ID and an event ID — never message text — and the app then fetches what to show from your homeserver, where decryption happens on your device.
- Without push, notifications still appear while the app is open, and roughly every 15 minutes in the background through the operating system's own job scheduler. No third party is involved either way.
- Turning push off withdraws the pusher from your homeserver and ends the distributor's registration for this device.
- The Substitution developers operate no push gateway and see no push data; both the gateway and the distributor are your homeserver operator's and your own choice.

On iOS a distributor the user installs cannot deliver to an app, so push there goes through Apple. This is opt-in the same way: you type the address of a push gateway — the one your homeserver operator runs, or one you run — and nothing is registered until you do. When it is:

- The app registers the Apple device token as a Matrix pusher on **your** homeserver, pointing at that gateway. The token is a secret in the same sense the Android endpoint is: whoever holds it can wake your device.
- The wake-up travels to Apple in `event_id_only` format as well, so Apple sees a token and a delivery, never a room, a sender or a message. The app then fetches what to show from your homeserver and decrypts on your device.
- No gateway configured means no push: notifications stay local, while the app runs and through the periodic background refresh.

## 5. Account Deletion & Right to Erasure

You can delete your account at any time from within the app (**Settings → Delete Account**). When you delete your account:

- A request is sent to your homeserver to deactivate the account and erase all associated content (`erase: true`).
- The local database cache is cleared immediately.
- Actual data retention depends on the policy of your chosen homeserver.

This implements your right to erasure under GDPR Art. 17.

## 6. Data We Do Not Collect

Substitution itself (as a client application distributed by Florian Minnecker) does **not** collect, store, or process any personal data on its own servers. There is no analytics SDK, no crash reporting service, and no advertising network integrated into the app.

## 7. Age Restrictions — Not for Children

Substitution is a social networking application intended for users **aged 16 and over**.

- **Australia** (Online Safety Amendment Act 2024): Substitution is not directed at, and is not intended to be used by, persons under **16 years of age**.
- **United Kingdom** (Children's Code / AADC): We apply the principle of high privacy by default. The service is intended for users 16 and over.
- **European Union / GDPR**: The minimum age for digital consent is 16 (or the applicable minimum in your country). Users under this age must not use the service without verifiable parental consent.
- **United States** (COPPA): Substitution is not directed at children under 13. We do not knowingly collect personal information from children under 13.
- **Germany** (JMStV): The service is not intended for users under 16.

If you are aware of a user under the applicable minimum age, please report this to **hello@substitution.art**. We comply with applicable age-related regulations by maintaining this policy and setting appropriate age ratings in app stores (17+ on Apple App Store, Mature 17+ on Google Play).

## 8. Third-Party Services

| Service | Purpose | Privacy Policy |
|---|---|---|
| Your chosen Matrix homeserver | Message storage & delivery | Homeserver operator's policy |
| Your UnifiedPush distributor (only if you enable push) | Waking the device so it can fetch from your homeserver | The distributor operator's policy; the app's own choice of distributor is yours, and no content travels through it |
| Your push gateway and Apple (iOS only, and only if you enter a gateway) | Waking the device the same way, through the one channel iOS allows | The gateway operator's policy and [Apple Privacy](https://www.apple.com/privacy/); the payload carries no content, and the Substitution developers run neither |
| GitHub (for legal documents) | Hosting ToS, Privacy, Imprint | [GitHub Privacy Statement](https://docs.github.com/en/site-policy/privacy-policies/github-privacy-statement) |

## 9. Changes to this Policy

We may update this Privacy Policy. Continued use of the app after changes constitutes acceptance. The latest version is always available at [https://github.com/floffel/substitution/blob/main/PRIVACY.md](https://github.com/floffel/substitution/blob/main/PRIVACY.md).

## 10. Contact

For privacy-related questions: **hello@substitution.art**  
For technical issues: [GitHub Issues](https://github.com/floffel/substitution/issues)

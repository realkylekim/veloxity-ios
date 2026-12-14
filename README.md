# Veloxity for iOS

Open `Veloxity.xcodeproj` and run the Veloxity scheme. The minimum deployment target is iOS 18. The interface uses UIKit and adopts native Liquid Glass from iOS 26. `DESIGN.md` contains the Ivory Tide style card. `Chat/Theme.swift` defines the palette, typography and shared motion values. Dark mode uses a black canvas. The effort control blurs the underlying pixels without a material tint. The tab lens and attachment palette use interruptible animations. Tab changes, effort detents, drawer settling and confirmations use distinct Core Haptics patterns on supported hardware. The app icon uses the striped mark from the chat website.

## Workspace

Chat calls the Veloxity streaming completions endpoint with URLSession. Files, agent messages, skills, connectors, subscriptions and account settings use the chat project's service routes. Use a long press on a message to copy, bookmark, edit, regenerate, branch or open an attachment. Swipe a message left to quote it. Conversation tools include search, timeline, citations, instructions, project assignment, pins, conversation files and memory. Search matches message text, tags, projects and filenames. Appearance and haptic feedback are available before sign-in.

The completion request includes filenames only. Selecting a photo or document keeps the draft attachment in memory until send. Existing conversations save draft text per account and thread. Files and Vault have their own explicit upload or sync actions.

Local history and attachments are stored separately per account with iOS file protection. Preferences includes conversation JSON import and export. Settings → Vault provides explicit synchronization with the service, including sealed conversation bodies and attachments. The app uses the website's Argon2id parameters, Ed25519 proofs, HKDF-SHA512 labels and XChaCha20-Poly1305 envelopes. Swift Sodium is pinned to 0.12.0. Password and security-key operations require the corresponding server configuration. WebKit is used for the third-party Turnstile challenge when the service requests human verification.

## Run and verify

Production chat requests use `chat.veloxity.si` and account requests use `api.veloxity.si/v1`. Debug defaults to the local chat proxy at `http://localhost:3003/api/v1`, backed by Console on port 8080. Set the Xcode Run environment variable `VELOXITY_PRODUCTION=true` to use production in Debug. Release always uses production. `VELOXITY_LOCAL_PORT` overrides the Debug local port for isolated tests. On a device, localhost refers to the device. The full UI suite starts a local test server. For Console-only verification use the filtered commands in [the verification report](docs/verification/README.md).

Signing on a physical device requires a development team. Passkeys require the site's Apple App Site Association file to authorize the signed app. Real camera capture requires camera permission on a device equipped with a camera.

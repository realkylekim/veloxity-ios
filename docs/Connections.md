# Personal connections

The public directory opens the seven provider websites in Safari. Visiting a website does not grant Veloxity access. For a signed-in account the Console policy and saved credentials determine what appears in the same rows. When a provider is registered, **Connect** launches a separate ephemeral web authorization session. Existing accounts can still disable, enable and disconnect saved connections. Disconnect removes the local authorization. Revoke any provider-side permissions separately in the provider's own account settings.

## Deployment

Register web applications with the exact callback `https://chat.veloxity.si/api/connector-return` and deploy that Chat route and the Console changes together. Keep credentials exclusively in the Console environment. Use a distinct registration for connector access, separate from account sign-in.

| Provider | Console settings | Access requested |
| --- | --- | --- |
| [Google](https://developers.google.com/identity/protocols/oauth2/web-server) | CONNECTOR_GOOGLE_CLIENT_ID, CONNECTOR_GOOGLE_CLIENT_SECRET | Gmail metadata, read-only Calendar or read-only Drive metadata, one service per consent |
| [Microsoft](https://learn.microsoft.com/en-us/entra/identity-platform/v2-oauth2-auth-code-flow) | CONNECTOR_MICROSOFT_CLIENT_ID, CONNECTOR_MICROSOFT_CLIENT_SECRET | Teams basic membership or Outlook basic calendar and profile, with offline access |
| [GitHub](https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/authorizing-oauth-apps) | CONNECTOR_GITHUB_CLIENT_ID, CONNECTOR_GITHUB_CLIENT_SECRET | Profile and public repositories |
| [Linear](https://linear.app/developers/oauth-2-0-authentication) | CONNECTOR_LINEAR_CLIENT_ID | Read access using PKCE |

Enable the corresponding APIs in each provider's developer console. Complete provider verification and tenant consent where required. The production Console needs its existing 32-byte base64 VELOXITY_CONNECTOR_KEY. A missing client registration leaves the website available without offering OAuth. Exclude query strings from incoming HTTP logs on the callback endpoint. The callback relays only state and an authorization code or a generic denial. It never receives the Console login session as a parameter.

The Console binds each random state to the account, provider and a server-side verifier for ten minutes. Starting a new attempt for the same account and provider invalidates the old one. Pending grants are process-local, so use a single Console instance or session affinity during the exchange. A restart requires restarting consent. The existing encrypted account connector column holds the access and refresh credentials. On-demand rotation uses a database row lock.

## Brand marks

The iOS catalog contains local PNG renditions at 1×, 2× and 3×. Assets were fetched from [gilbarbara/logos](https://github.com/gilbarbara/logos/tree/main/logos) for google-gmail, google-calendar, google-drive, github-icon, microsoft-teams and linear-icon, and [Worldvectorlogo](https://worldvectorlogo.com/logo/microsoft-outlook-1) for Outlook. The corresponding providers own their trademarks. GitHub and Linear use template rendering for dark mode.

## Verification evidence

[Air comparison](verification/connections/air-comparison.jpg) shows the previous UIKit directory, current light and dark versions, the unsupported Teams browser page, the new Microsoft Teams sign-in page, and the restored list. For the first panel only, a test copy rendered the old cells with the provider names from the Console directory, without an authenticated grant or a simulated API. The updated screenshots use the signed-out Tools → Plugins route. The server still rejects anonymous authorization and exchange attempts, and still enforces account and organization policy.

The Console tests exercise provider registration, account and provider binding, single use, expiration, replacement, encrypted serialization and pre-existing credentials. Chat Web tests cover the fixed redirect target and malformed, ambiguous and denied responses. The iOS tests cover provider-specific authorization URLs, callback validation and bundled assets. No third-party grant was issued. Real consent, renewal, revocation, authorized data access and existing-account migration remain unverified on live providers.

Final signed-out iPhone Air walkthrough on iOS 27.2 used the real app, local Chat and Console, and each external website. [First set](verification/connections/air-websites-1.jpg) includes Tools, Plugins, Gmail and Google Calendar. [Second set](verification/connections/air-websites-2.jpg) includes Google Drive, GitHub, Teams, Outlook Calendar, Linear and the final return to the scrolled directory. The UI test opened each link and returned to its original row. All seven pages rendered provider content. No credentials were entered.

[Dynamic Type](verification/connections/air-dynamic-type.jpg) shows accessibility-medium in dark appearance, including scrolling down to the last website and back.

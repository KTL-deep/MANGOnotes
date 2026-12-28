# Google Drive OAuth setup (developer configuration)

> **Archived since v1.12.0.** Historical reference for the v1.11.0 implementation, not instructions for configuring current builds. Google Drive login and sync are disabled on Android and Windows. Do not register credentials for this release. See [migration and data preservation](../archive/google-drive/README.md).

Google Drive is an optional sync provider. Builds with no registered Google
OAuth client configuration leave the provider unavailable; WebDAV is unchanged.
The following setup does not require or authorize broad access to the user's
Drive, use of a service account, or access to a user's Google password.

## One Google Cloud project, distinct native clients

1. The developer/owner creates a dedicated Google Cloud project and enables the
   Google Drive API.
2. Open **Google Auth Platform » Branding**. Use the actual app name
   MANGOnotes and monitored support/contact details. Add accurate policy and
   app information required for your intended audience.
3. Under **Audience**, choose External/Testing and add consenting test users.
   Testing mode can expire Drive refresh tokens after seven days. For a public
   build, configure the intended production audience and complete applicable
   branding/data-access verification before publication.
4. Under **Data Access**, add only
   `https://www.googleapis.com/auth/drive.file` (non-sensitive, per-file access).
   The app reads its current Drive user's `permissionId,emailAddress` from
   `about.get`; no general profile, email, Drive-wide, or restricted scopes.
5. Under **Clients**, create an Android OAuth client for `studio.folio.app`
   and the signing certificate SHA-1 (production SHA-1 verified from published
   APK v1.9.5:
   `45:7D:E4:15:44:C9:F1:10:FA:CA:F1:E6:AF:A4:16:31:A4:70:2B:3E`).
   Register a separate Android OAuth client for any test/debug signing
   certificate if real test authorization is required. Do not copy release
   keystores or credentials into source control.
6. In the **same project**, create a Desktop app OAuth client. Its client ID
   is a public identifier, distinct from the Android OAuth client. The
   app uses the documented installed-app system-browser loopback flow with
   a random localhost port and PKCE S256 (no custom URI, OOB, or WebView).
   Google's current desktop documentation describes `client_secret`
   as optional, but the registered Desktop client actually requires it.
   For a distributable native build, use the installed-app credential
   via the protected release build input described below. It is an
   extractable public OAuth client credential, not a confidential app
   secret or a user credential. This allows users to sign in with Google
   without manually configuring OAuth. Local Desktop JSON/DPAPI setup
   remains an optional developer fallback only in builds without the
   installed credential.

The same-project requirement is important for cross-platform access to files
managed by this app. A folder with the same spelling that was created by a
different OAuth project or manually by the user is not implicitly authorized
by `drive.file`. Do not request broader scopes to search unrelated files.

## Registered project

The owner configured Google Cloud project `mangonotes` with Drive API enabled,
External audience switched from Testing to In production, with the sole
`drive.file` scope. Branding verification is separate from application access. Public native client IDs:

- Android: `485104184529-l61s0mpahn1u0o3u920o1bb194oktcu8.apps.googleusercontent.com`
- Desktop: `485104184529-kdoe2fsu4mj7jmmuveqcg69226b33pa4.apps.googleusercontent.com`
- Isolated Android QA package `studio.folio.app.qa`: `485104184529-o9rai8q579kn7n337bhv609a572vc9d4.apps.googleusercontent.com`

The draft provider PR builds a separate signed QA Android APK and Windows QA portable package
with these *public* settings scoped only to its pull-request workflow. Official release builds require the registered production configuration;
see the build inputs below. Isolated QA never accesses the production root. Google registration
can take several minutes or hours to propagate. The end user completes
Google consent explicitly.

## Build configuration

Set `MANGO_GOOGLE_ANDROID_ENABLED=true` only after the actual Android app
registration is complete and verified. Build via `build-android.ps1` or
`.github/scripts/build-android-release.sh <version>`; the flag is forwarded as
a Flutter dart-define. Do not enable the flag on an unregistered debug build.

Set `MANGO_GOOGLE_DESKTOP_CLIENT_ID` to the actual desktop OAuth client ID
ending in `.apps.googleusercontent.com`, then use `build-windows.ps1`.
The custom Windows AOT build forwards this public value to the compiler.
CI can use project-owned repository variables for these public flags/ID;
they are not user credentials. For normal one-click Windows sign-in, supply
the matching **Desktop installed-app** credential through the protected
Actions secret `MANGO_GOOGLE_DESKTOP_CLIENT_SECRET`. The Windows build
forwards it to the same-named Dart compile-time value. Do not expose it
in workflow logs or plaintext config artifacts; do not use a Web OAuth
client credential, API service account, or user's tokens/password.
The compiled credential is inherently extractable from a distributed
installed application; do not treat it as an authentication or security
boundary. Developer-local builds without this input retain the optional
DPAPI configuration fallback. Do not set real IDs until the owner has
created and approved the project. Never store a Google password, access
token, refresh token, or web-server client secret in Git, logs, or CI variables.

Without config the apps start normally, show the feature as not configured,
and do not initiate an OAuth flow. Android requires installed/compatible
Google Play services; the app reports unavailability instead of attempting
deprecated Android redirect methods or reusing desktop credentials.

## Token/security behavior

- Android uses Google Identity Services AuthorizationClient, with explicit
  account chooser on connection/switch and a bound account for noninteractive
  renewal. Google Play services manages token caching; the app never obtains
  an Android refresh token or server-side auth code.
- Windows opens Google's HTTPS consent page in the default browser, listens
  exclusively on 127.0.0.1 for a matching state callback, and exchanges the
  code via PKCE. The app stores the desktop refresh token and selected account
  binding using existing Windows DPAPI / Android Keystore local protection.
  Short-lived access tokens remain in memory. Credentials are not part of
  note records, export, backup, or cloud synchronization.
- The authenticated Drive user's stable permission ID must match the saved
  account before any transfer. The app stages authorization and does not
  activate a provider until the user confirms the displayed account.
- Disconnect clears local connection credentials, not files or Google grants
  on other devices. Google project-wide revocation can invalidate grants on
  other devices; users can manage that separately in their Google Account.
- No OAuth prompt is launched by background sync. If the grant expires or is
  revoked, the app requests explicit reconnection.

Before enabling a production release: verify connection + account identity
on a real signed Android device and Windows with consenting test account,
verify both see the same app-managed root, test provider switch/cancel and
expired/revoked access, and verify no notes are transferred before confirmation.
Synthetic tests validate flow and storage behavior but do not validate Google
Console configuration or real cloud authorization.

Official references:
- [Create access credentials](https://developers.google.com/workspace/guides/create-credentials)
- [Choose Drive scopes](https://developers.google.com/workspace/drive/api/guides/api-specific-auth)
- [Drive about.get](https://developers.google.com/workspace/drive/api/reference/rest/v3/about/get)
- [Android authorization](https://developer.android.com/identity/authorization)
- [Desktop OAuth](https://developers.google.com/identity/protocols/oauth2/native-app)
- [Google cross-client identity](https://developers.google.com/identity/protocols/oauth2/cross-client-identity)
- [Manage app audience](https://support.google.com/cloud/answer/15549945)

## Isolated live-test build (not a production release)

The Android QA APK is a separate app, `studio.folio.app.qa`, displayed as
**MANGOnotes Test**. The owner registered the third Android OAuth client in the same project
for that exact package and the same release-signing SHA-1. Set both
`MANGO_GOOGLE_ANDROID_ENABLED=true` and `MANGO_GOOGLE_DRIVE_QA=true` in the
signed QA-only build job. The QA package uses its own Android sandbox,
SQLite/attachment directories and Keystore namespace, with no production
widget, tile, share intent or launcher shortcut. The original Mango package
can remain installed unchanged. No uninstall, downgrade, or clearing app data
is needed. The QA package and Dart namespace flag are cross-checked before
authorization. Production builds omit the QA flag.

The QA sync namespace uses a distinct MANGOnotes Test Drive root, never the
production MANGOnotes root. For Windows, use a separately extracted Portable
test copy and an explicit empty QA directory, e.g.:

```powershell
.\MANGOnotes.exe --portable --data-dir "$env:TEMP\mangonotes-drive-qa"
```

Build that QA-only Windows copy with `MANGO_GOOGLE_DRIVE_QA=true` and the
public Desktop client ID, not into the production application installation
or production library. On both platforms, create only synthetic notes and
attachments and explicitly confirm the selected Google account, then verify
their exchange into the separate test root. Do not enter real notes or
share Google credentials in chat/CI. A test account or a consenting owner
is required for real OAuth, and the QA app must not be published as a stable
release. Cleanup of any test root in Drive is a separate explicit action.

### Windows Desktop token response clarification

A browser callback page confirms that Google's authorization response reached
MANGOnotes, **not** that token exchange or Drive connection succeeded yet.
Some registered Desktop clients require their Desktop client secret even with
PKCE. For this configured client, an unauthenticated synthetic request proved
that Google returns HTTP 400 `invalid_request` with the exact missing-client-
secret description when the field is omitted. If the installed-app credential is built in, the app sends it only in
the HTTPS token exchange/refresh form (not in the browser URL, logs or
diagnostics); stale local configuration is ignored. A rejected build
configuration prompts the user to update/contact support, not to supply
developer credentials. In builds without a credential, that known error
subtype opens the optional locally encrypted developer configuration
dialog. Choose the matching Desktop OAuth JSON or enter only its client
secret locally, then reconnect. The imported JSON is
not copied or retained; only the validated client configuration is encrypted
with DPAPI. An unrelated error description never activates this prompt and
is never shown in logs/UI. Authorization errors expose only fixed phase names,
HTTP status and allowlisted OAuth reason identifiers.

## Public distribution and branding

Set the OAuth application Audience to External / In production only after
the public homepage and privacy policy are published and the verified
owner has confirmed branding, contact and scope configuration. The
`drive.file` scope is non-sensitive; do not add broader scopes to avoid a
setup problem. Google may require brand/identity verification to show the
app name or logo. Follow the actual Verification Center requirements.
Testing mode is limited to listed test users and may expire grants after
seven days.

Proposed GitHub Pages site: `https://ktl-deep.github.io/MANGOnotes/` and
`https://ktl-deep.github.io/MANGOnotes/privacy.html` (deploy main/docs after
owner review, not the QA build). Confirm that the Auth Platform accepts
the owner-controlled authorized domain before entering URLs. Search
Console supports a URL-prefix property with the exact Pages URL and
Google-provided HTML verification file or meta tag. A URL-prefix property
does not guarantee authorized-domain verification; if Google requires a
base domain, verify the owner-controlled user Pages site or use an owned
custom domain and DNS verification. Never invent verification strings.

For distribution, see [Google installed apps](https://developers.google.com/identity/protocols/oauth2/native-app),
[OAuth app audience](https://support.google.com/cloud/answer/15549945),
[Brand verification](https://support.google.com/cloud/answer/13463073),
[Search Console site ownership](https://support.google.com/webmasters/answer/9008080)
and [Google API Services User Data Policy](https://developers.google.com/terms/api-services-user-data-policy).

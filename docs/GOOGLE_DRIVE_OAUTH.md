# Google Drive OAuth setup (developer configuration)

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
   as optional for the token/refresh endpoint; the app does not compile a
   secret into binaries. If the registered client requires additional
   credentials, stop and validate a supported secure configuration first.

The same-project requirement is important for cross-platform access to files
managed by this app. A folder with the same spelling that was created by a
different OAuth project or manually by the user is not implicitly authorized
by `drive.file`. Do not request broader scopes to search unrelated files.

## Build flags (public config only)

Set `MANGO_GOOGLE_ANDROID_ENABLED=true` only after the actual Android app
registration is complete and verified. Build via `build-android.ps1` or
`.github/scripts/build-android-release.sh <version>`; the flag is forwarded as
a Flutter dart-define. Do not enable the flag on an unregistered debug build.

Set `MANGO_GOOGLE_DESKTOP_CLIENT_ID` to the actual desktop OAuth client ID
ending in `.apps.googleusercontent.com`, then use `build-windows.ps1`.
The custom Windows AOT build forwards this public value to the compiler.
CI can use project-owned repository variables for these public flags/ID;
they are not user credentials. Do not set real IDs until the owner has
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

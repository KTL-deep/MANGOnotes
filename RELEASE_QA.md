# Release checks and remaining device checks

A GitHub Release is published only after the Dart/PDF checks, real Windows QA,
the release-only package upgrade smokes, Android native QA and the production
APK checks pass. Use the existing release trigger; a PR or non-release branch
does not try to publish or compare a same-version build against production.
To test the two upgrade smokes without publication, run this workflow manually
on the candidate branch with the boolean test_upgrades input enabled. Smoke
startup polls are bounded (40 seconds Android, 45 seconds Windows), adb calls
have a 100-second timeout, and the native job time limit is 30 minutes.

## Android production APK

On release publication, the authenticated GitHub Actions token fetches the latest
stable release record and downloads that release's public ARM64 APK. There is
no unauthenticated API fallback and no bypass if metadata or the asset cannot
be obtained. The production check runs in the serialized publication job, not
only when the APK is compiled, so it compares against the newest published
baseline at publication time. It checks the previous and candidate canonical APKs with Android Build Tools
35.0.0: valid APK signature, sole signer, publicly observed production signer
fingerprint, package ID, ARM64 ABI and a strictly increasing versionCode.
The candidate versionName must match the intended GitHub tag. Publish exactly one APK, MANGOnotes-Android-arm64-v8a.apk. On a disposable ARM64-compatible emulator, the signed upgrade gate independently installs the latest canonical APK and the actual original v1.11.0 Standard and Voice APKs, creates a synthetic note, updates in place and verifies note retention. The old Voice filename is fetched only as a historical test fixture, never published again.

The pin matches independently downloaded and verified v1.7.3 and v1.7.4 public APKs.
A valid signature with a different certificate is a hard failure. A legitimate
signing-key change is a separately reviewed migration, not a workflow toggle.
The old keystore and its contents are not required to review the pin. SDK
tools report package and certificate information without any private key output.
A recognized transient Maven/Gradle download failure (429 or 5xx) retries the
same build exactly once; signing, analysis, test, and other failures are not bypassed.

## Disposable upgrade checks

| Platform | Automated check | Not covered by that check |
| --- | --- | --- |
| Android APK | Production signature/package/ABI/version continuity, compared to the published ARM64 APK. | Running the production ARM64 binary, real-device keyboard or system UI. |
| Android emulator | Rebuild previous published source and current code as x86_64 debug with the same CI debug key. Install old, open storage, seed an isolated synthetic note and attachment, replace via adb install -r (no downgrade flag or uninstall), open new and verify title/text/tag/attachment bytes. Existing native PDF tests still run. | Production signing/ABI install, actual keyboard gestures, and loss of Android Keystore identity between installations. |
| Windows Setup | Install the previous published installer and the candidate into the same disposable destination. Open both, check an isolated synthetic note and attachment after replacement. | A real user's existing data directory, endpoint protections, installer prompts, file associations and credentials. |
| Windows Portable | Launch the delivered ZIP's launcher with its bundled runtime and verify it initializes portable-data/folio.sqlite next to the executable. | Upgrading a user's existing portable directory or moving between disks. |

## Physical check matrix (using a test profile or device only)

1. Android ARM64: install the previous official APK. Create a plain note with
   Cyrillic, a tag, a small attachment and a linked note. Update to the candidate
   with the standard package installer or Obtainium; **do not uninstall**.
   Confirm notes, tags, backlinks and attachment bytes survive. Do not copy test
   data from anyone's personal library. Record model, Android version,
   keyboard version, old/new package version and observations.
2. On that device with Gboard visible: select text, create a linked note
   without retyping the name, check link display controls appear only in
   edit mode, and rename the target. In a quote, check that the first two
   Enters stay inside, the third exits, Shift+Enter stays inside, and a
   switch away/back does not lose edits.
3. Windows Setup: in a disposable Windows profile, install the previous
   Setup, create the same fixture, install the candidate into the same
   location, launch from the normal shortcut, and compare the fixture.
4. Windows Portable: unpack the previous ZIP, create the fixture, close
   completely, overlay the candidate program without replacing portable-data,
   launch from a path with spaces, and verify the fixture, exports and
   attachment opening. Also try on a clean Windows profile without a separately
   installed desktop runtime. Record the installer or archive version.
5. Where any check is not actually run, mark it "not run"; a passing emulator
   or CI package check does not imply physical coverage.

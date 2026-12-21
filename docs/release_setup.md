# NativeAgent release setup

Prepare public Mac source, sign and notarize the app, publish a verified
DMG and Sparkle feed, and identify the inputs each release step checks.
For the phone archive, see [App Store submission](app_store_submission.md).

## Local signing and products

`project.yml` and `iOS/NativeAgentMobile/project.yml` declare the targets and
copy the reviewed root `Package.resolved` into their generated workspaces.
Install XcodeGen before generating either project. The build scripts use the
resolved versions and skip package updates. [Local installation](../CONTRIBUTING.md)
`script/build_and_run.sh` assembles the signed bundle. Local builds use
incremental Swift compilation in batches for the app and its package targets.
The installer selects optimized Release (`-O`). Direct builds default to Debug
(`-Onone`). Keep the checkout's `DerivedData` between edits so the compiler can
reuse unchanged files. The first build for a configuration or toolchain can
still compile the whole dependency graph. The DMG builder, `script/release.sh`,
keeps its own `DerivedData/ReleaseBundle` and whole-module optimizations.

Local signing defaults
to `development` and requires an Apple Development identity, matching profile,
and entitlements. Explicit `adhoc` mode disables iCloud. The selected signing
mode reports its own failures. [Contributing](../CONTRIBUTING.md)

`script/lib/development_bundle_signing.sh` selects the available Apple
Development identity. Set `NATIVEAGENT_DEVELOPMENT_SIGN_IDENTITY` when
there is more than one. Supply these local inputs at their default
checkout-relative paths or override the paths:

| Input | Default path |
| --- | --- |
| `NATIVEAGENT_PROVISIONING_PROFILE` | `local/NativeAgent.provisionprofile` |
| `NATIVEAGENT_ENTITLEMENTS` | `local/NativeAgent.entitlements` |
| `NATIVEAGENT_WIDGET_PROVISIONING_PROFILE` for `host-with-widget` | `local/NativeAgentWidget.provisionprofile` |

The Mac builders default to `NATIVEAGENT_PRODUCT=host`.
`host-with-widget` selects the embedded widget and requires matching
provisioning for signed distribution. The widget target declares its own
deployment floor. `script/build_inputs.txt` supplies the stamp's source
inventory. `NativeAgentBuildIdentity` reads the installed stamp.

## Public source and prerequisites

`script/make_public_export.sh` exports tracked source into a scrubbed,
single-commit checkout. Pass it a destination directory, for example
`./script/make_public_export.sh /tmp/nativeagent-public-export`. Review that
source and publish the reviewed commit only with authorization. The publisher
checks the public-source marker, clean checkout, matching remote, and
published target commit. Keep signing material,
secrets, and runtime data outside the public source.

| Input | Use |
| --- | --- |
| `NATIVEAGENT_GITHUB_REPOSITORY` | Public `owner/repository`, with authenticated `gh`. The wrapper can derive it from `origin`. |
| `NATIVEAGENT_DEVELOPER_ID`, `NATIVEAGENT_TEAM_ID` | Developer ID Application identity and Apple team. The wrapper can infer a sole identity and its team suffix. |
| `NATIVEAGENT_NOTARY_KEYCHAIN_PROFILE` | Stored notarytool profile |
| `NATIVEAGENT_SPARKLE_ED_PRIV_KEY` | Sparkle signing key file, default `~/.config/nativeagent/sparkle_ed_priv.key` |
| `NATIVEAGENT_PRIVACY_DENYLIST_FILE` | Private identity and privacy rules when they are supplied as a file |
| `NATIVEAGENT_EMBEDDING_MODEL_DIR` | Complete local embedding model directory, default `extras/embedding` |

Use `script/sparkle_keygen.sh` to create signing material for a new update
channel. Preserve the key for an existing channel. The release derives the
public key and stamps `SUPublicEDKey`; `script/generate_appcast.sh` checks
the signing key against the app. In the installed app, `UpdateController`
owns Sparkle state and connects to the Face for presentation. An update notice
keeps the offered build (`sparkle:version`) with its display version and
compares it with the installed `CFBundleVersion`, so a newer build under the
same marketing version is still offered. Download and extraction progress reach
the Face coalesced between transitions; every transition and user decision is
delivered in order.

## Device sync

The GitHub wrapper defaults to `NATIVEAGENT_PUBLIC_DEVICE_SYNC=cloudkit`,
Mac bundle ID `io.github.embwl0x.nativeagent.mac`, CloudKit container
`iCloud.io.github.embwl0x.nativeagent`, and mobile source key `mobile_app`.
Supply `NATIVEAGENT_RELEASE_ENTITLEMENTS`,
`NATIVEAGENT_PROVISIONING_PROFILE`, and a production schema export via
`NATIVEAGENT_PRODUCTION_CLOUDKIT_SCHEMA`. The preflight checks
`NAChatMessage`, `NANotification`, `NAPairingDevice`, and `NAStatus`.
Use the same container in the signed phone app.

`NATIVEAGENT_PUBLIC_DEVICE_SYNC=none` selects a standalone Mac build.
`CloudKitDeviceTransport` supplies the paired message route and the visible
phone notification subscription. [Pairing](ios-device-pairing.md) ·
[Phone alerts](apns-push.md)

## Embedding model

Follow the [public-release bundling law](NORTHSTAR.md#clause-7--as-simple-as-possible-alive-means-easy-to-live-with).
In bundled mode, packaging takes `embedding.json`, `embedding.mlpackage`,
and `vocab.txt` from the selected local model directory. Release packaging
requires the model inputs up front. Bundled mode generates the full DMG feed
without delta or separate model assets.

The explicit `NATIVEAGENT_EMBEDDING_DISTRIBUTION=separate-download` override
packages a separately versioned and hashed model and includes its descriptor
in the signed bundle. `EmbeddingModelDownload` owns verification and
installation of that asset on the Mac. The public bundling law still governs
public releases.

For a development install using the downloader, set
`NATIVEAGENT_EMBEDDING_DISTRIBUTION=separate-download` and
`NATIVEAGENT_EMBEDDING_DOWNLOAD_MANIFEST` to the local release descriptor
when invoking `script/install_app.sh`. `script/build_and_run.sh` requires
that readable descriptor before assembly.

For Sparkle deltas in separate-download mode, keep the previous shipped DMG
outside the appcast output directory and give it a different filename from
the current DMG. Run `script/generate_appcast.sh` with
`NATIVEAGENT_EMBEDDING_DISTRIBUTION=separate-download` and pass the baseline path
as `NATIVEAGENT_SPARKLE_PREVIOUS_DMG` or `--previous-dmg`. An explicit missing
baseline fails. The script uses the baseline locally and records the number
of generated patches in `delta_count`.

## Preflight, publication, and verification

From the reviewed public source, use `./script/release_github.sh --preflight`
for the wrapper's prerequisite checks. When authorized to publish, use
`./script/release_github.sh`. The wrapper's `--artifact-only` spelling
still selects publication.

`script/release.sh --publish-appcast` assembles, verifies, signs, notarizes,
and staples the app and packages the DMG. The GitHub wrapper selects an
unsigned DMG wrapper containing the signed app. Its artifact receipt and
attestation bind the final DMG's identity. The receipt filename ends in
`.test-receipt.json` and records the artifact gate with `ios_result: "not_run"`.

`script/publish_github_release.sh` verifies the draft assets before making
the release public. The bundled asset set is the DMG, `appcast.xml`, the
artifact receipt, and the release attestation. `script/generate_appcast.sh`
checks the live, unauthenticated feed and payload against the artifacts.
`dist/.pending-publish/` holds the artifacts until live verification succeeds.

For a signed local rehearsal, `./script/release.sh --dry-run` stops before
notarization and DMG creation. For an existing release DMG, use
`./script/verify_release_artifact.sh --dmg <path> --require-notarized --require-sparkle-key`.
After release assembly, install and check the intended changed behavior in
the actual app as prescribed by [AGENTS.md](../AGENTS.md#how-we-work).

# NativeAgent release setup

How the Mac app is signed, notarized and published as a DMG with a Sparkle feed, and what each step
needs. For the phone archive, see [App Store submission](app_store_submission.md).

## Local signing and products

`project.yml` and `iOS/NativeAgentMobile/project.yml` declare the targets and copy the reviewed root
`Package.resolved` into their generated workspaces. Install XcodeGen before generating either
project. The build scripts use the resolved versions and skip package updates. [Local
installation](../CONTRIBUTING.md) `script/build_and_run.sh` assembles the signed bundle. Local
builds compile incrementally, so keep the checkout's `DerivedData` between edits. The installer
builds optimized Release; a direct build defaults to Debug. `script/release.sh`, which makes the
DMG, keeps its own `DerivedData/ReleaseBundle`.

Local signing defaults to `development` and requires an Apple Development identity, matching
profile, and entitlements. Explicit `adhoc` mode disables iCloud. The selected signing mode reports
its own failures. [Contributing](../CONTRIBUTING.md)

`script/lib/development_bundle_signing.sh` selects the available Apple Development identity. Set
`NATIVEAGENT_DEVELOPMENT_SIGN_IDENTITY` when there is more than one. Supply these local inputs at
their default checkout-relative paths or override the paths:

| Input | Default path |
| --- | --- |
| `NATIVEAGENT_PROVISIONING_PROFILE` | `local/NativeAgent.provisionprofile` |
| `NATIVEAGENT_ENTITLEMENTS` | `local/NativeAgent.entitlements` |
| `NATIVEAGENT_WIDGET_PROVISIONING_PROFILE` for `host-with-widget` | `local/NativeAgentWidget.provisionprofile` |

Both Mac builders select the product before running XcodeGen. The default
`NATIVEAGENT_PRODUCT=host` uses `project.yml` alone. For `host-with-widget`,
`project.widget.yml` includes that base and adds the macOS 27 extension, its embed step and
the shared App Group. Signed distribution requires matching provisioning for both targets.
The app bundles have separate output directories within each configuration. Staging checks the
extension and group against the selection before stamping the host, Face and any embedded widget.
The generated project and Mac Info plists stay out of Git.
`script/build_inputs.txt` supplies the stamp's source inventory.
`NativeAgentBuildIdentity` reads the installed stamp.

## Public source and prerequisites

`script/make_public_export.sh` exports tracked source into a scrubbed, single-commit checkout. Pass
it a destination directory, for example
`./script/make_public_export.sh /tmp/nativeagent-public-export`. Review that source and publish the
reviewed commit only with authorization. The publisher checks the public-source marker, clean
checkout, matching remote, and published target commit. Keep signing material, secrets, and runtime
data outside the public source.

| Input | Use |
| --- | --- |
| `NATIVEAGENT_GITHUB_REPOSITORY` | Public `owner/repository`, with authenticated `gh`. The wrapper can derive it from `origin`. |
| `NATIVEAGENT_DEVELOPER_ID`, `NATIVEAGENT_TEAM_ID` | Developer ID Application identity and Apple team. The wrapper can infer a sole identity and its team suffix. |
| `NATIVEAGENT_NOTARY_KEYCHAIN_PROFILE` | Stored notarytool profile |
| `NATIVEAGENT_SPARKLE_ED_PRIV_KEY` | Sparkle signing key file, default `~/.config/nativeagent/sparkle_ed_priv.key` |
| `NATIVEAGENT_PRIVACY_DENYLIST_FILE` | Private identity and privacy rules when they are supplied as a file |
| `NATIVEAGENT_EMBEDDING_MODEL_DIR` | Complete local embedding model directory, default `extras/embedding` |

Use `script/sparkle_keygen.sh` to create signing material for a new update channel. Preserve the key
for an existing channel. The release derives the public key and stamps `SUPublicEDKey`;
`script/generate_appcast.sh` checks the signing key against the app. In the installed app,
`UpdateController` owns the update. It compares the offered build (`sparkle:version`) with the
installed `CFBundleVersion`, so a newer build under the same marketing version is still offered.

## Device sync

The GitHub wrapper defaults to `NATIVEAGENT_PUBLIC_DEVICE_SYNC=cloudkit`, Mac bundle ID
`io.github.embwl0x.nativeagent.mac`, CloudKit container `iCloud.io.github.embwl0x.nativeagent`, and
mobile source key `mobile_app`. Supply `NATIVEAGENT_RELEASE_ENTITLEMENTS`,
`NATIVEAGENT_PROVISIONING_PROFILE`, and a production schema export via
`NATIVEAGENT_PRODUCTION_CLOUDKIT_SCHEMA`. The preflight checks `NAChatMessage`, `NANotification`,
`NAPairingDevice`, and `NAStatus`. Use the same container in the signed phone app.

`NATIVEAGENT_PUBLIC_DEVICE_SYNC=none` selects a standalone Mac build.
[Pairing](ios-device-pairing.md) · [Phone alerts](apns-push.md)

## Embedding model

Follow the [public-release bundling
law](NORTHSTAR.md#clause-7--as-simple-as-possible-alive-means-easy-to-live-with). In bundled mode,
both paths pack only `embedding.json`, `embedding.mlpackage` and `vocab.txt` from the selected
model directory. A local build fetches an absent directory with `script/fetch_embedding_model.sh`.
Release packaging requires the directory up front. Both stop on an incomplete directory.

The explicit `NATIVEAGENT_EMBEDDING_DISTRIBUTION=separate-download` override packages a separately
versioned and hashed model and includes its descriptor in the signed bundle.
`EmbeddingModelDownload` owns verification and installation of that asset on the Mac. The public
bundling law still governs public releases.

For a development install using the downloader, set
`NATIVEAGENT_EMBEDDING_DISTRIBUTION=separate-download` and `NATIVEAGENT_EMBEDDING_DOWNLOAD_MANIFEST`
to the local release descriptor when invoking `script/install_app.sh`. `script/build_and_run.sh`
requires that readable descriptor before assembly.

## The update patch

A new user downloads the whole DMG with the model inside. An install of the previous version
downloads a Sparkle patch instead: the files that changed, published beside the DMG as
`NativeAgent<version>-<previous>.delta`. An unchanged model is not in it. Sparkle downloads the
whole DMG for an older install, or when the patch does not apply.

Keep the DMG of each published release outside the appcast output directory. Pass its path as
`NATIVEAGENT_SPARKLE_PREVIOUS_DMG`; `script/release_github.sh` checks that it is byte for byte the
last published image and stops before the build if it is missing or different. The first release
needs none. For a local rehearsal, `script/generate_appcast.sh` also takes it as `--previous-dmg`.
`appcast.manifest.txt` records the number of patches as `delta_count`. With a previous image given,
a patch that could not be built or signed stops the release with Sparkle's reason; only one no
smaller than the whole DMG is left out and the release goes on.

## Preflight, publication, and verification

From the reviewed public source, use `./script/release_github.sh --preflight` for the wrapper's
prerequisite checks. When authorized to publish, use `./script/release_github.sh`. The wrapper's
`--artifact-only` spelling still selects publication.

`script/release.sh --publish-appcast` assembles, verifies, signs, notarizes, and staples the app and
packages the DMG. The GitHub wrapper selects an unsigned DMG wrapper containing the signed app. Its
artifact receipt and attestation bind the final DMG's identity. The receipt filename ends in
`.test-receipt.json` and records the artifact gate with `ios_result: "not_run"`.

`script/publish_github_release.sh` verifies the draft assets before making the release public. With
`--beside-latest` it goes public while Latest and the update feed stay on the release before it, for an iPhone
app still in review; a plain run then makes it Latest. The
asset set is the DMG, the update patch, `appcast.xml`, the artifact receipt, and the release
attestation. `script/generate_appcast.sh` checks the live, unauthenticated feed and payload against
the artifacts. `dist/.pending-publish/` holds the artifacts until live verification succeeds.

For a signed local rehearsal, `./script/release.sh --dry-run` stops before notarization and DMG
creation. For an existing release DMG, use
`./script/verify_release_artifact.sh --dmg <path> --require-notarized --require-sparkle-key`. After
release assembly, install and check the intended changed behavior in the actual app as prescribed by
[AGENTS.md](../AGENTS.md#how-we-work).

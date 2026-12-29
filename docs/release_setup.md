# NativeAgent release setup

How the Mac app is signed, notarized and published as a DMG with a Sparkle feed, and what each step
needs. For the phone archive, see [App Store submission](app_store_submission.md).

## Local signing and products

`project.yml` and `iOS/NativeAgentMobile/project.yml` declare the targets and copy the reviewed root
`Package.resolved` into their generated workspaces. Install XcodeGen before generating either
project. The build scripts use the resolved versions and skip package updates. [Local
installation](../CONTRIBUTING.md) `script/build_and_run.sh` assembles the signed bundle. Local
builds compile incrementally, so keep the checkout's `DerivedData` between edits. A build that stops on an
error or is ended leaves nothing behind: the next one starts from the last state that built whole. The installer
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

In the private checkout only, `script/make_public_export.sh` exports tracked source into a scrubbed, single-commit checkout. Pass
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
`NATIVEAGENT_PRODUCTION_CLOUDKIT_SCHEMA`. The operator must supply a fresh production
`cktool` export from the intended container. Both this preflight and the iOS preflight
compare each transport record and its application fields and types with
[`NativeAgent.ckdb`](../distribution/cloudkit/NativeAgent.ckdb). Extra fields are allowed.
The comparison excludes system fields, Users, grants and indexes. It cannot establish
freshness, deployment or device compatibility. Inspect the signed entitlements and
verify pairing and a message round trip on the actual builds.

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

A new user downloads the whole DMG with the model inside. Sparkle can offer a smaller
`NativeAgent<version>-<previous>.delta` to an installation of the previous version.
When no patch applies, Sparkle downloads the whole DMG.

Keep the DMG of each published release outside the appcast output directory. Pass its path as
`NATIVEAGENT_SPARKLE_PREVIOUS_DMG`; `script/release_github.sh` checks that it is byte for byte the
last published image and stops before the build if it is missing or different. The first release
needs none. For a local rehearsal, `script/generate_appcast.sh` also takes it as `--previous-dmg`.
`appcast.manifest.txt` records the number of patches as `delta_count`. With a previous image given,
a patch that could not be built or signed stops the release with Sparkle's reason; only one no
smaller than the whole DMG is left out and the release goes on.

## Preflight, publication, and verification

### Verify a download

Find the matching `v<version>` tag in the [official Mac releases](https://github.com/embwl0x/native-agent/releases)
and choose its `NativeAgent-<version>.dmg`. Run `shasum -a 256` followed by the path to
the downloaded file. Compare the full result with the asset's published SHA-256 digest
when available. If it differs, stop. If macOS blocks the app, keep the warning in place
and [report the problem](../SUPPORT.md).

### Maintainer checks

From the matching release checkout, run
`./script/verify_release_artifact.sh --dmg <path> --require-notarized --require-sparkle-key`.
The verifier compares both app versions with the checkout's `VERSION`. The GitHub wrapper
leaves the DMG unsigned, so the container warning is expected. The app inside must pass
signature, notarization ticket and Gatekeeper checks. The Sparkle check establishes key
format only. It cannot identify the publisher.

Use `./script/release.sh --dry-run` for local assembly without notarization or DMG creation.
From reviewed public source, `./script/release_github.sh --preflight` checks prerequisites
including GitHub access. **Running the wrapper without that flag publishes by default.**
Only run it with authorization. The wrapper invokes `script/release.sh --publish-appcast`
and sets the update URL to GitHub's `releases/latest/download/appcast.xml`.

### Tag, Latest and live feed

The wrapper sets `NATIVEAGENT_APPCAST_PUBLISH_CMD` to `script/publish_github_release.sh`
unless the caller supplied a command. The publisher checks the annotated tag and draft
asset sizes and digests. The assets include the DMG, signed `appcast.xml`, any referenced
deltas, the artifact receipt (`.test-receipt.json`, iOS result `not_run`) and the release
attestation. The receipt keeps its historical gate label for existing readers.

To make a tag public while the previous version stays Latest, use a holding command
as the publish hook. With authorization for that step, it calls the **publisher** with
`--beside-latest`. Confirm the public tag and assets and check which release is Latest.
Keep the hook open with the original environment, source revision and exact files.
Only with separate authorization to change Latest should it call the publisher without
arguments on those same bytes. Confirm Latest before returning success. The wrapper
itself takes no `--beside-latest` option.

A successful hook return immediately starts unauthenticated verification of the Latest
feed and the advertised DMG against local bytes. Returning during the hold can therefore
check the previous feed. Only live proof allows promotion into `dist/`.

If publication or verification fails, **check the tag and asset digests first**.
The release may already be public. Check Latest separately and compare the live feed
and DMG with the retained files. Preserve the run directory under
`dist/.pending-publish/<version>/<revision>/`, including its `appcast/` subdirectory.
Do not rebuild, upload by hand or promote unverified files. A publisher retry requires
the same artifact environment and identical assets, including the timestamped receipts.
A retry that changes public state still needs authorization.

After release assembly, install and check the intended behavior in the actual app
as prescribed by [AGENTS.md](../AGENTS.md#how-we-work).

# NativeAgent iOS distribution

This directory contains non-secret App Store distribution inputs. It does not
contain an Apple team ID, certificates, provisioning profiles, API keys, or an
App Store Connect session.

See [App Store submission](../../docs/app_store_submission.md) for identifiers,
capabilities, listing requirements and the [current review notes draft](../../docs/app_store_submission.md#review-notes-draft).

Run the fail-closed readiness check from the repository root:

```bash
export NATIVEAGENT_PRODUCTION_CLOUDKIT_SCHEMA=/secure/path/production.ckdb
./script/ios_release.sh --preflight
```

When the preflight is green, create an archive and an IPA in the same shell
without uploading. This command runs preflight again and needs the exported path:

```bash
./script/ios_release.sh --archive --export
```

The export-options template uses `__NATIVEAGENT_TEAM_ID__`. The release script
replaces that marker in a temporary copy with the resolved local development
team. The committed template therefore stays reusable and identity-neutral.

## Account owner steps

- Select the production container and deploy its reviewed schema deliberately.
  [Device sync](../../docs/release_setup.md#device-sync) explains what preflight checks.
- Inspect the signed app and extensions. Upload the chosen IPA only with authorization.
  Verify the processed build on a real device with the matching Mac release.
- Check the listing against `metadata/en-US`, current screenshots and the build's support
  and privacy URLs. Fill in the review draft for this pair of builds. Keep contact details,
  access credentials and requested recordings in App Store Connect.
- Complete privacy, age rating, availability and export answers. Submit separately
  when authorized. The local script never uploads.

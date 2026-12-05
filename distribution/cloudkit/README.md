# NativeAgent CloudKit schema

`NativeAgent.ckdb` is the versioned production schema for Mac/iPhone device
continuity. It declares four transport record types and the `Users` type. MemoryV2 remains Mac-owned.
The permanent shared container is
`iCloud.io.github.embwl0x.nativeagent`.

Validate the checked-in schema in development:

```bash
xcrun cktool validate-schema \
  --team-id "$NATIVEAGENT_TEAM_ID" \
  --container-id "iCloud.io.github.embwl0x.nativeagent" \
  --environment development \
  --file distribution/cloudkit/NativeAgent.ckdb
```

Import the validated file into development with `cktool import-schema
--validate`. Apple does not expose production schema promotion through
`cktool`; deployment changes the live container and must be performed
deliberately in CloudKit Console. After promotion, point `NATIVEAGENT_PRODUCTION_CLOUDKIT_SCHEMA` at a fresh production export. The iOS preflight checks the four transport types, required string fields, and `payloadAsset` as `ASSET` on chat and notification records.

CloudKit creates ordinary alerts from Mac-to-phone `NANotification` records. Chat changes wake sync silently. Optional direct APNs can send a background wake. Processing the signed event on the phone does not post a duplicate local alert.

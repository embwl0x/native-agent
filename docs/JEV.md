# Protected credential path

This page identifies the protected Jev credential and private data that can
still be present under the data root.

`MacControlSensitivePathFence` classifies `<dataRoot>/jev/credential.json`
as protected.
`FileSystemActions` checks it in the file path fence and the repository
read exclusion list. See [canonical data paths](canonical_data_paths.md)
for the data root.

Retained `<dataRoot>/jev/log.jsonl` and `<dataRoot>/jev/log.1.jsonl` can
contain user excerpts. Treat those files and the credential as private when
backing up, sharing or cleaning the data root.

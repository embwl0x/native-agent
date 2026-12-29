NATIVEAGENT_RECEIPT_GATE="script/release.sh --artifact-only"

nativeagent_verify_release_receipt() {
  local dmg="$1" receipt="$2" revision="$3"
  DMG_SHA256="$(shasum -a 256 "$dmg" | awk '{print $1}')"
  DMG_BYTES="$(wc -c < "$dmg" | tr -d '[:space:]')"
  jq -e \
    --arg revision "$revision" --arg gate "$NATIVEAGENT_RECEIPT_GATE" \
    --arg name "$(basename "$dmg")" --arg sha256 "$DMG_SHA256" --argjson bytes "$DMG_BYTES" \
    '.schema_version == 1
     and .source_revision == $revision
     and .source_dirty == false
     and (.canonical_gate == $gate and .ios_required == false and .ios_result == "not_run")
     and (.completed_at | type == "string" and length > 0)
     and .artifact.name == $name and .artifact.sha256 == $sha256 and .artifact.byte_length == $bytes' \
    "$receipt" >/dev/null \
    || fail "release receipt does not prove the exact clean source and artifact gate"
}

nativeagent_record_release() {
  local stage="$1" product="$2" dmg="$3" revision="$4" short="$5"
  local receipt_tmp STAGED_TEST_RECEIPT RELEASE_ATTESTATION
  STAGED_TEST_RECEIPT="$stage/$product.test-receipt.json"
  receipt_tmp="$STAGED_TEST_RECEIPT.tmp.$$"
  jq -n --arg revision "$revision" --arg gate "$NATIVEAGENT_RECEIPT_GATE" \
    --arg completed_at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --arg name "$(basename "$dmg")" \
    --arg sha256 "$(shasum -a 256 "$dmg" | awk '{print $1}')" \
    --argjson bytes "$(stat -f %z "$dmg")" \
    '{schema_version:1, source_revision:$revision, source_dirty:false,
      canonical_gate:$gate, ios_required:false,
      ios_result:"not_run", completed_at:$completed_at,
      artifact:{name:$name, sha256:$sha256, byte_length:$bytes}}' > "$receipt_tmp"
  if [[ -n "$NATIVEAGENT_PUBLISH_MODEL_ASSET" ]]; then
    jq --slurpfile model "$stage/$product.embedding.json" \
      '. + {model_asset:$model[0]}' "$receipt_tmp" > "$receipt_tmp.model"
    mv "$receipt_tmp.model" "$receipt_tmp"
  fi
  chmod 0644 "$receipt_tmp"
  mv -f "$receipt_tmp" "$STAGED_TEST_RECEIPT"
  RELEASE_ATTESTATION="$stage/$product.release-attestation.json"
  local signed=true
  if [[ "${NATIVEAGENT_SKIP_DMG_SIGN:-0}" == "1" ]]; then signed=false; fi
  "$ROOT/script/create_release_attestation.sh" \
    --dmg "$dmg" \
    --test-receipt "$STAGED_TEST_RECEIPT" \
    --source-revision "$revision" \
    --version "$VERSION" \
    --short-version "$short" \
    --dmg-signature-required "$signed" \
    --dmg-notarized "$signed" \
    --dmg-stapled "$signed" \
    --out "$RELEASE_ATTESTATION"
  if [[ -n "$NATIVEAGENT_PUBLISH_MODEL_ASSET" ]]; then
    jq --slurpfile model "$stage/$product.embedding.json" \
      '. + {model_asset:$model[0]}' "$RELEASE_ATTESTATION" > "$RELEASE_ATTESTATION.tmp"
    mv -f "$RELEASE_ATTESTATION.tmp" "$RELEASE_ATTESTATION"
  fi
  export NATIVEAGENT_PUBLISH_ATTESTATION="$RELEASE_ATTESTATION"
  export NATIVEAGENT_PUBLISH_TEST_RECEIPT="$STAGED_TEST_RECEIPT"
}

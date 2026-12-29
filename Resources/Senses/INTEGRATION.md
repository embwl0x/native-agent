# Bundled authoring kit

`project.yml` copies this folder intact to `Contents/Resources/Senses/`.
[The package manifest](builtin.json) lists the shipped JavaScript readers.
Parse each `corner` with SenseCorner(key:) and construct a built_in SenseRecord
using the declared mode, version and verbs. Source comes from the matching
ability file or the bundled built-in source. Preserve existing grown senses.
[The site example](builtin/site.js) is outside the manifest.
The helper installs the shared libraries once per sense realm before evaluating the manifest entry.
The SDK's local `sense.redactText(text)` uses the shared Swift policy before
source fragments are composed into news. It sends no plug messages and grants
no progress credit. The SDK lives in sense.js.

The program helper creates callable app and host members on first access through
JavaScriptCore class callbacks. Reflecting on an app namespace asks its host
for admitted names. The part kit supplies JavaScript request and batch semantics.
Only parts load [the drawing kit](face-kit.js).
The helper uses Acorn's exact-source line when a call has one proven location.
For an indirect or ambiguous call it reads the active authored frame from JSC.

Sense app reads, acts, notebook operations, page publication, presentation and
news put their JSON fields in the flag-2 payload. The header carries the type,
entry id and call id. App, act and notebook results and non-file source replies
return raw JSON in the same payload, including a literal null. JSC parses that
payload once. File replies keep their flag-1 binary attachment. The app answers
publication and presentation with `publish_reply` and `present_reply` after
checking the submitted value. A failure travels in the reply header.

The host must supply file data bytes (as the documented Uint8Array), derive
the published page's corner from its SenseRecord, and accept the documented
synchronous source.read/publish calls. `file:<encoded path>#document/...`
addresses are sense-owned. The door preserves the full thing/more address,
and source.read() gives the reader the file already admitted for that address.
Directory-style iWork and RTFD packages need ZIP material from the source
owner; filesystem access is deliberately absent in the kit.

## Supported boundaries

- OOXML: DOCX paragraphs, controls, tables, headers, footers and notes;
  XLSX worksheet cells, shared/inline strings, formulas and named table
  ranges; PPTX slides in presentation order, shape text, tables and notes.
  Word and PowerPoint select the first markup-compatibility choice whose required
  namespaces the reader supports, or the declared fallback.
  XLSX preserves sheet order, lists chartsheets and recovers omitted cell coordinates
  from worksheet rows. Supported date, time and elapsed formats label the raw serial
  using the workbook date system. Other numbers retain their stored value. Shared
  formula followers identify an available in-range master and report their cache.
  Rendered pictures/charts, formula translation and recalculation are outside the reader.
- iWork 2013+: ZIP or nested Index.zip, Apple-framed raw Snappy, bounded
  protobuf, TSWP text, Numbers sheets/tables/v5 BNC cell tiles, Pages body
  and drawable text/tables (including text boxes attached inline to the body),
  Keynote slide tree and drawable text/tables.
  Plain strings, rich text references, decimal128, double, boolean, date
  and duration cells are decoded. Formula evaluation, visual layout,
  legacy pre-BNC cells and incremental/diff archives are unsupported.
  Cell errors are explicitly marked; their detailed error codes are not
  decoded. Table styling, merged-cell display and chart rendering are not
  interpreted. Pages drawable order is archive order, not rendered pages.
- EPUB: OPF spine order and XHTML blocks. External resources, DRM and
  non-XHTML spine items are unsupported. No network or script execution.
  XHTML spine chapters also decode the XHTML named entities.
- DOCX, PPTX, EPUB and RTF tables publish table, row and cell things;
  table text joins cells with ` | ` and rows with newlines. Pages, Numbers
  and XLSX retain their existing table/sheet and coordinate-addressed cells.
  DOCX, PPTX, EPUB, RTF and RTFD print each table once. Row and cell text is available on direct addressed
  reads. PPTX shape labels use declared placeholder roles or ordered Text
  names, with separate paragraph things. Keynote labels use slide/placeholder
  roles or ordered Text names; Pages and Numbers text labels also avoid archive
  IDs. Numbers table dimensions describe the populated data extent, and empty
  cells are omitted from both text and things.
- RTF version 1 supports Unicode escapes, Windows-1252, MacRoman and strict UTF-8
  in paragraphs and table cells. Unsupported code pages and nested tables fail explicitly.
  RTFD reads TXT.rtf from ZIP material and names attachments without rendering
  their bytes.
- Figma canvas: named AX nodes/targets plus retained on-device window text,
  labelled with its recognition provenance and position. The helper receives
  redacted AX and recognized text, never raw pixels; no mutation verbs or
  visual-layout understanding. Identifiers win over AX paths. Paths are
  explicitly described as dependent on tree layout. The read fails visibly
  when neither AX nor recognized text yields readable rows.
- ZIP open accepts bounded single-disk ZIP and ZIP64 and rejects encryption and duplicate paths. Reading a member
  checks compression, size and checksum. Limits are 8,000 ZIP members,
  16 MiB captured source/ZIP input, 32 MiB per decoded member and 128 MiB
  cumulative decoded expansion.

## Bounded check after integration and install

1. Confirm the installed bundle contains Senses/builtin.json, frame.js,
   AUTHORING.md and each [manifest entry](builtin.json) path. Confirm the
   registry has those corners and provenance matches the declared modes/versions.
2. Through `files.read`, read one existing small
   document of each supported kind, using its real path. Confirm a known
   paragraph, worksheet A1, named Numbers table/cell, slide and EPUB
   chapter match the source. Use a real Numbers document with at least
   one plain string, number and date, and check the shown coordinates.
3. Read a returned thing address and a returned more address (use an
   existing long document for more). Confirm focused content and next
   text appear, text stays at or below 40,000 UTF-8 bytes and thing
   addresses are identical across repeated reads of unchanged material.
4. With Figma already open, read its canvas once through mac.look; match
   one named AX layer against its existing layer list. Check that no
   mutation verbs are advertised. Do not open apps to perform this check.
5. On an existing unsupported/corrupt sample, confirm the sense reports
   failure and the raw route stays available. Do not generate workloads,
   run suites, or claim Swift compilation proves the JS document views.

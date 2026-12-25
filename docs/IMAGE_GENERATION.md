# Image generation

How to generate or edit an image, which Work route draws it, and what the receipt establishes.

## Request

```json
{"action":"image.generate","args":{"prompt":"A brass telescope on a teal base","output_format":"png"}}
```

An edit, on the Codex route, passes its references by path. Look at them first.

```json
{"action":"image.generate","args":{"prompt":"Change only the base to violet","action":"edit","referenced_image_paths":["/absolute/path/from/previous/result.png"]}}
```

Each edit needs its own references, in order: up to four local PNG, JPEG or WebP files, 8 MiB and 40 megapixels each, 20 MiB together. The output
is `png` (default), `jpeg` or `webp`; any other format fails before routing.

## Route and controls

`ImageGenerationAdmission` checks the saved image policy or the turn's Full Mac authority. The saved Work choice picks the route: OpenAI draws
through `openai_api`, Codex and OpenAI OAuth Direct through `codex`. When that choice cannot draw and the ChatGPT sign-in file exists, Codex draws;
otherwise a model-choice card offers only routes that take the requested controls. An inline pick applies to this picture.
With no such pick, the card opens Providers for a saved Work choice. A provider's failure stays with its route.

- **OpenAI** (`SwiftOpenAIImageGenerationClient`): generation with the configured API key, 180 seconds. Edits, references and background are
  refused.
- **Codex** (`SwiftCodexImageGenerationClient`): the same Codex installation that Providers finds, using the existing ChatGPT sign-in.
  With no executable the request stops before preparing a worker. The built-in `image_gen.imagegen` runs with a fresh empty folder, a read-only sandbox
  and every other tool off. Size, quality (`low`, `medium`, `high`, `auto`), format and background are only wishes in the prompt. 600 seconds,
  30 to 1800 if asked.

`n` is 1 to 4 on both.

## Results and settlement

Files settle through the [Stop law](STOP.md), so a stopped or partly failed run keeps what it made.

- `images` lists the paths under `<dataRoot>/generated_images` with format, dimensions and bytes. `unmet` names a size or format that did not come
  out as asked.
- `pictures` answers for each picture asked for: `on_shelf` with its Make `ref` and `version`, kept only as the file at `path` with `why`, or not
  `made` with `why`. A run with a picture that is only a file is `partial`.
- `failures` names the `stage` (`decode`, `worker`, `inspect` or `worker_output_write`) with its cause.
- `receipt_path` is the run's full record. Without one the run is `partial` and `detail` says where the record should be and why it is not there: read
  the `images` instead of generating again.

On the Codex route the evidence is the exact thread (`codexThreadId` in the record) and its image folder. Which image model drew it, and at what quality, is
unknown. The reply text is read only from the worker's final-message file.

Every picture goes on the Make shelf with what it was made from: sources, size, settings and what came out. Try again uses all of it, checked
against access when used, and a supplied Make ref appends to that piece.

## Screenshot attachments

Both composers use `NativeScreenCapture`: at most 1,600 pixels on the long edge, JPEG at quality 0.78, up to 6 MiB.

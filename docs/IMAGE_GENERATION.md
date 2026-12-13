# Image generation

This guide answers how to generate or edit an image, which Work route draws
it, and what the returned artifacts and receipt establish.

## Request

`AppActions` exposes `image.generate` on Chat. Discover it with
`app {"find":"image"}`.

```json
{"action":"image.generate","args":{"prompt":"A brass telescope on a teal base","output_format":"png"}}
```

For an edit on the Codex route, inspect the reference and pass its path.

```json
{"action":"image.generate","args":{"prompt":"Change only the base to violet","action":"edit","referenced_image_paths":["/absolute/path/from/previous/result.png"]}}
```

Each edit needs its own references. `ToolDispatcher` checks their path
authority, preserves their order and admits up to four local PNG, JPEG or
WebP files. `CodexImageReference` checks an 8 MiB and 40-megapixel limit per
file. The dispatcher checks 20 MiB for the batch.
`ImageGenerationOutputFormat` accepts PNG, JPEG (including JPG) and WebP,
ignoring case and surrounding whitespace. Omission selects PNG. An invalid
supplied format fails before routing.

## Route and controls

`ImageGenerationAdmission` checks the saved image policy or the invoking
turn's admitted Full Mac authority. `ToolDispatcher` reads the checked
Work routing snapshot. `FirstPartyModelCatalog` maps OpenAI to `openai_api`
and Codex or OpenAI OAuth Direct to `codex`. When the saved Work choice has
no drawing route and the ChatGPT sign-in file exists, the dispatcher selects
Codex with its default controller model. Otherwise a route without image
support can return a model-choice card. The resumed choice applies to that
request. A failed routing read retains its cause.

- `SwiftOpenAIImageGenerationClient` sends a generation request with the
  configured API key and a 180-second request timeout. Edit, references and
  background controls are refused on this route.
- `SwiftCodexImageGenerationClient` runs the built-in `image_gen.imagegen`
  tool in a Codex worker with a fresh, empty working directory. Edit
  references are staged in the surrounding run directory. The worker uses a
  read-only sandbox and allowlisted environment, ignores user config and
  rules, and skips host skill discovery. Shell and unified exec, agents,
  apps, plugins, hooks, image viewing, browser, computer and local automation,
  skill search and installation, tool suggestions, permission requests,
  MCP apps, goals, sleep, web search and plan updates are disabled. Size,
  quality, format and background are prompt preferences. The action accepts
  `low`, `medium`, `high` and `auto` quality. Its worker timeout defaults to
  600 seconds and is bounded to 30–1800 seconds.

Both transports bound `n` to 1–4. Provider failure stays with the admitted
route.

## Results and settlement

`ToolDispatcher` settles produced files through the [Stop law](STOP.md).
The receipt's `images` lists committed paths under
`<dataRoot>/generated_images` with inspected raster format, dimensions,
byte count and alpha-channel evidence. Alpha alone establishes channel
presence. Healthy siblings stay available in a partial result. OpenAI decode
failures appear in `failures` with `index`, `stage: decode` and `error`.
A Codex worker failure with retained output adds `stage: worker` and
`exitCode`. A Codex raster check failure carries `stage: inspect`, the index
and the source path. `receiptPersistence` records `committed` with
`receiptPath` or `failed` with the path and cause in `receiptWriteFailure`.
Inspect that path and the retained `images` to reconcile the receipt
without generating the images again.

The Codex client gathers outputs from the exact thread's image directory.
Its evidence identifies `transport=codex_builtin`, `sourceTool=image_gen.imagegen`
and `codexThreadId`. Image-model identity and quality fulfillment remain
unknown. `CodexFinalReply` reads reply text solely from the declared
final-message file. The run's `output.json` records `finalReplyError` even
when no raster passes inspection. If the output write fails, collection
continues and `failures` includes `stage: worker_output_write`, the path, and
the cause. `providerToolReceipts` carry final-reply evidence for each verified
raster. A no-image receipt retains that failure's reason and `output_path`
even when the terminal receipt write also fails.

On a successful generation `ToolDispatcher` calls `make-generated`,
which invokes `make.add` for each image. A supplied Make ref lets Try again
append to that piece. A stopped or partial generation skips Make registration.
If the part fails, `ToolDispatcher` returns `make_registration_failed`
with the generated paths. Per-image `make.add` failures appear in
`make_failed` with their path and error, alongside `make_ref` if any image
registered.

## Screenshot attachments

Both composers use `NativeScreenCapture` for screenshot attachments. It
checks physical display geometry and the capture dimensions, scales to at
most 1,600 pixels on the longest edge and encodes JPEG at quality 0.78 with
a 6 MiB limit. Geometry, resize and encoding failures have separate causes.

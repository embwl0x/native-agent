# Manual visual fixtures

These pages are opened deliberately during installed-runtime computer-use
development. Nothing runs them automatically.

- `readpage-{hn-front,hn-comments,article,forecast}.html` are small authored,
  HTML examples for reading pages. They preserve
  representative nested HN layout tables, omitted closing tags, inline prose,
  relative links, cookie chrome and forecast rows without storing a live site's
  changing content. `readpage-saved-hn-front.html` and `readpage-saved-hn-comments.html`
  preserve the original layout of a public HN front page and comment thread.

- `visual-navigation-check.html` is a local, pixel-only input surface. Actual
  right-button drag pans its grid, left drag moves the orange circle, held
  WASD keys pan, vertical wheel changes zoom, and horizontal wheel pans.
  Visible counters distinguish
  button semantics and release state. No networking, persistence, automation
  API, or runtime code depends on it; use only during an explicit native-input
  observation.

- `visual-world-check.html` presents several coloured moving objects, one
  stationary coloured destination, one moving occluder, and a visible meter.
  Clicking the yellow object increments Hits and lowers Energy; every other
  click increments Misses.
  Optional URL query parameters are `speed=1` (0.25–50 times the original
  60Hz pace), `teleport=0` (continuous trajectory after a hit), and `seed=1`
  (repeatable relocation sequence). The speed/mode is printed on the canvas.
  Motion uses elapsed frame time, capped after pauses so a background tab does
  not create a giant jump. Keep any requested installed-app observation to a
  small number of native input actions; this page is not a campaign entry point.
  Some OS file-open handlers discard the query: use the browser address bar
  with the full `file:///...` URL and verify the visible mode before acting.

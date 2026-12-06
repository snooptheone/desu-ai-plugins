# grill-ui: notes for editing the page

- The method stays in mattpocock's `grilling` and `domain-modeling`. A page send never authorizes anything outside the grill.
- Question order: rounds by number, questions by id. A round with no levels keeps its order. Level is only a badge. The code is `rounds()` and `orderRound` in `page.html`.
- Tests read `page.html` directly through `tests/grill-ui/load-page.mjs`: `page-markdown.test.mjs` (markdown renderer) and `page-order.test.mjs` (order, and that the script compiles).
- Port choice: the saved port, then 4747-4846, then an OS port. `GRILL_TEST_PORT_BASE` and `GRILL_TEST_PORT_SPAN` move that range for the tests only; do not set them for real use.
- Server tests: `tests/grill-ui/server.test.mjs`. Helpers: `startServe` (spawns `serve`, fails in 10 s without a ready line), `newSession`, `freeBase` (a window of free ports for the base-range test), `occupy` (holds a port until the test ends).

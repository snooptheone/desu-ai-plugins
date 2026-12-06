# grill-ui: notes for editing the page

- The method stays in mattpocock's `grilling` and `domain-modeling`. A page send never authorizes anything outside the grill.
- Question order: rounds by number, questions by id. A round with no levels keeps its order. Level is only a badge. The code is `rounds()` and `orderRound` in `page.html`.
- Tests read `page.html` directly through `tests/grill-ui/load-page.mjs`: `page-markdown.test.mjs` (markdown renderer) and `page-order.test.mjs` (order, and that the script compiles).

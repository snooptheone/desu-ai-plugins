// Question order inside a round lives in page.html (issue #12). Pull rounds() out and run it.
import { test } from "node:test";
import assert from "node:assert/strict";
import vm from "node:vm";
import { pageHtml } from "./load-page.mjs";

// shortcut: slices page.html between two text markers; move them and this fails, then switch to real parsing.
function loadRounds(questions) {
  const rounds = pageHtml.match(/^const rounds = .*$/m);
  const start = pageHtml.indexOf("const LEVEL_NAMES");
  const end = pageHtml.indexOf("// Ratings:");
  assert.ok(rounds && start !== -1 && end > start, "rounds/level code missing in page.html");
  const sandbox = { qs: () => questions };
  vm.createContext(sandbox);
  vm.runInContext(`${pageHtml.slice(start, end)}\n${rounds[0]}\nglobalThis.__rounds = rounds;`, sandbox);
  return sandbox.__rounds();
}

// Array.from copies out of the vm realm: deepEqual rejects arrays from another context.
const ids = (list) => Array.from(list, (q) => q.id);

test("mixed levels sort by id inside a round, rounds by number", () => {
  const out = loadRounds([
    { id: "Q5", round: 1, level: "skim" },
    { id: "Q2", round: 1, level: "careful" },
    { id: "Q1", round: 1, level: "yours" },
    { id: "Q10", round: 1, level: "check" },
    { id: "Q3", round: 2, level: "careful" },
  ]);
  assert.deepEqual(Array.from(out, ([r]) => r), [1, 2]);
  assert.deepEqual(ids(out[0][1]), ["Q1", "Q2", "Q5", "Q10"]);
});

test("a round with no levels keeps its order", () => {
  const out = loadRounds([{ id: "Q5", round: 1 }, { id: "Q2", round: 1 }]);
  assert.deepEqual(ids(out[0][1]), ["Q5", "Q2"]);
});

test("page script compiles", () => {
  const script = pageHtml.match(/<script>([\s\S]*?)<\/script>/)?.[1];
  assert.ok(script, "script block missing in page.html");
  // A repeated const/let/function name is a SyntaxError here, as in the browser.
  assert.doesNotThrow(() => new vm.Script(script));
});

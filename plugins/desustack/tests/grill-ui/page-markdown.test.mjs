// The markdown renderer lives inside page.html (issue #9). These tests pull it out and run it.
import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const pageHtml = fs.readFileSync(path.join(here, "..", "..", "skills", "grill-ui", "page.html"), "utf8");

// The page's own escape function: md() builds on it, so the parity check
// must run against what the page actually ships, not a copy.
function loadPageEsc() {
  const line = pageHtml.match(/^const esc = .*$/m);
  assert.ok(line, "const esc missing in page.html");
  const sandbox = {};
  vm.createContext(sandbox);
  vm.runInContext(`${line[0]}; globalThis.__esc = esc;`, sandbox);
  assert.equal(typeof sandbox.__esc, "function", "esc not defined in page.html");
  return sandbox.__esc;
}

const pageEsc = loadPageEsc();

function loadPageMd() {
  const begin = pageHtml.indexOf("// ---- markdown BEGIN ----");
  const end = pageHtml.indexOf("// ---- markdown END ----");
  assert.ok(begin !== -1 && end !== -1 && end > begin, "markdown markers missing in page.html");
  const snippet = pageHtml.slice(begin, end);
  const sandbox = { esc: pageEsc, console };
  vm.createContext(sandbox);
  vm.runInContext(`${snippet}; globalThis.__md = md;`, sandbox);
  assert.equal(typeof sandbox.__md, "function", "md not defined in page.html snippet");
  return sandbox.__md;
}

const pageMd = loadPageMd();

test("backticks render as code and HTML is escaped", () => {
  assert.equal(pageMd("Use `code` here"), "Use <code>code</code> here");
  assert.equal(
    pageMd("<b>hi</b> `a<b`"),
    "&lt;b&gt;hi&lt;/b&gt; <code>a&lt;b</code>"
  );
});

test("asterisks and underscores render bold and italic", () => {
  assert.equal(pageMd("**bold**"), "<strong>bold</strong>");
  assert.equal(pageMd("*italic*"), "<em>italic</em>");
  assert.equal(pageMd("_italic_"), "<em>italic</em>");
  assert.equal(pageMd("**bold `code`**"), "<strong>bold <code>code</code></strong>");
  assert.equal(pageMd("my_variable_name"), "my_variable_name");
  assert.equal(pageMd("a _real_ emphasis"), "a <em>real</em> emphasis");
});

test("emphasis needs non-whitespace at the edges", () => {
  assert.equal(pageMd("2 * 3 * 4 equals 24"), "2 * 3 * 4 equals 24");
  assert.equal(pageMd("** bold**"), "** bold**");
  assert.equal(pageMd("**bold **"), "**bold **");
  assert.equal(pageMd("* italic*"), "* italic*");
  assert.equal(pageMd("*italic *"), "*italic *");
  assert.equal(pageMd("a *real* emphasis"), "a <em>real</em> emphasis");
});

test("links render as anchors, unsafe URLs stay literal", () => {
  assert.equal(
    pageMd("[docs](https://example.com)"),
    '<a href="https://example.com" target="_blank" rel="noopener noreferrer">docs</a>'
  );
  assert.equal(
    pageMd("[x](javascript:alert(1))"),
    "[x](javascript:alert(1))"
  );
  assert.equal(
    pageMd("[x](ftp://example.com/x)"),
    "[x](ftp://example.com/x)"
  );
  assert.equal(
    pageMd("[x](data:text/plain,hi)"),
    "[x](data:text/plain,hi)"
  );
  assert.equal(
    pageMd("`[x](https://example.com)`"),
    '<code>[x](https://example.com)</code>'
  );
});

test("only absolute http and https links render; everything else stays plain text", () => {
  assert.equal(
    pageMd("[docs](https://example.com/a?b=1)"),
    '<a href="https://example.com/a?b=1" target="_blank" rel="noopener noreferrer">docs</a>'
  );
  assert.equal(
    pageMd("[docs](http://example.com)"),
    '<a href="http://example.com" target="_blank" rel="noopener noreferrer">docs</a>'
  );
  // Protocol-relative: would load another origin.
  assert.equal(pageMd("[x](//evil.com)"), "[x](//evil.com)");
  // Relative path: /visual would open the agent's visual unsandboxed.
  assert.equal(pageMd("[x](/visual)"), "[x](/visual)");
  assert.equal(pageMd("[x](#q3)"), "[x](#q3)");
  assert.equal(pageMd("[x](javascript:alert(1))"), "[x](javascript:alert(1))");
  assert.equal(pageMd("[x](data:text/html,hi)"), "[x](data:text/html,hi)");
  assert.equal(pageMd("[x](mailto:a@example.com)"), "[x](mailto:a@example.com)");
});

test("placeholder-shaped input stays literal", () => {
  assert.equal(pageMd("\0LINK7\0 and \0CODE3\0"), "\0LINK7\0 and \0CODE3\0");
});

test("formatting never rewrites link URLs", () => {
  assert.equal(
    pageMd("[guide](https://example.com/_docs_/x)"),
    '<a href="https://example.com/_docs_/x" target="_blank" rel="noopener noreferrer">guide</a>'
  );
  assert.equal(
    pageMd("[**bold** guide](https://example.com)"),
    '<a href="https://example.com" target="_blank" rel="noopener noreferrer"><strong>bold</strong> guide</a>'
  );
});

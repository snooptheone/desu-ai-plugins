// Shared by the grill-ui page tests: the page source, read once from the shipped file.
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
export const pageHtml = fs.readFileSync(path.join(here, "..", "..", "skills", "grill-ui", "page.html"), "utf8");

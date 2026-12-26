// Use the same local KaTeX bundle as the reader. No DOM or network required.
const fs = require("node:fs");
const path = require("node:path");

const [bundle, ...files] = process.argv.slice(2);
if (!bundle || !files.length) {
    console.error("Usage: node tools/check_math_render.cjs <katex.min.js> <article.json> [...]");
    process.exit(2);
}
const katex = require(path.resolve(bundle));
const counts = { display: 0, inline: 0, tableCells: 0 };
let errors = 0;
let fallbacks = 0;
for (const file of files) {
    const { formulas } = JSON.parse(fs.readFileSync(file, "utf8"));
    if (!formulas) throw new Error(file + " has no formula data. Export with --latex.");
    for (const kind of Object.keys(counts)) {
        for (const [index, group] of (formulas[kind] ?? []).entries()) {
            if (kind === "display" && !group.formulas.length) fallbacks++;
            for (const { latex, number } of group.formulas) {
                counts[kind]++;
                try {
                    katex.renderToString(latex, {
                        strict: "error", throwOnError: true, trust: false, displayMode: kind === "display"
                    });
                } catch (error) {
                    console.error(file, kind, index, number ?? "", error.message);
                    errors++;
                }
            }
        }
    }
}
console.log({ files: files.length, ...counts, fallbacks, errors });
if (errors || !Object.values(counts).some(Boolean)) process.exitCode = 1;

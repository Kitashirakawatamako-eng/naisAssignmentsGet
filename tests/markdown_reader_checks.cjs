const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const desktop = path.join(__dirname, "../Desktop");
const context = vm.createContext({});
for (const file of ["MarkdownReader/markdown-it.min.js", "KaTeX/katex.min.js", "MarkdownReader/reader.js"]) {
    vm.runInContext(fs.readFileSync(path.join(desktop, file), "utf8"), context);
}
const render = source => {
    context.markdown = source;
    return vm.runInContext("md.render(markdown)", context);
};
const equations = output => (output.match(/<math\b/g) || []).length;
const sample = [
    "# 联立方程", "", "1. 行内 $x_i$ 和 \\(y^2\\)。", "   - 说明", "",
    "$$", "\\begin{aligned}a &= \\frac{1}{2} \\\\ b &= \\sqrt{x}\\end{aligned}", "$$", "",
    "\\[ z^2 \\]", "", "| 量 | 值 |", "| --- | --- |", "| 速度 | $v$ |"
].join("\n");
const rich = render(sample);
assert.equal(equations(rich), 5);
for (const tag of ["<ol>", "<ul>", "<table>", "<mfrac>", "<msqrt>", "<msub>"]) assert.ok(rich.includes(tag), tag);

const code = render(["`$x$`", "~~~swift", "let price = \"$x$\"", "~~~", "    $z$"].join("\n"));
assert.equal(equations(code), 0);
assert.match(code, /<code>\$x\$<\/code>/);
assert.equal(equations(render(String.raw`Cost $5 and $10; escaped \$20; solve $a+b$.`)), 1);
assert.equal(equations(render(["```math", "a^2", "```"].join("\n"))), 1);
assert.match(render(String.raw`$\unknownMacro{a}$`), /class="math-error"/);
assert.match(render("<script>alert(1)</script>"), /&lt;script&gt;/);
assert.doesNotMatch(render("[link](javascript:alert)"), /href="javascript:/);
assert.match(render("![图](img/figure.png)"), /src="md-asset:/);
assert.doesNotMatch(render("![图](https://example.org/image.jpg)"), /<img/);
assert.match(render("[下一页](另一份.md)"), /href="md-asset:/);
console.log("Passed Markdown structures, inline and display math, code boundaries, prices, links and local images.");

/* The page only loads bundled scripts. Document text is passed as a WebKit argument. */
const md = markdownit({ html: false });
const escapeHTML = md.utils.escapeHtml;

function escapedAt(text, index) {
    let backslashes = 0;
    while (index > 0 && text[--index] === "\\") backslashes++;
    return backslashes % 2 !== 0;
}

md.inline.ruler.before("escape", "math", (state, silent) => {
    const text = state.src;
    const start = state.pos;
    const pair = [["$$", "$$"], ["\\[", "\\]"], ["\\(", "\\)"], ["$", "$"]]
        .find(([open]) => text.startsWith(open, start));
    if (!pair) return false;
    const [open, close] = pair;
    const first = start + open.length;
    if (open === "$" && /[\s$]/.test(text[first] || " ")) return false;
    let end = text.indexOf(close, first);
    while (end >= first && end + close.length <= state.posMax) {
        const content = text.slice(first, end);
        if (open === "$" && content.includes("\n")) return false;
        if (!escapedAt(text, end)) {
            // Spaces before a dollar or a digit after it usually indicate a price.
            if (!content.trim() || (open === "$" &&
                (/\s/.test(text[end - 1]) || /[0-9$]/.test(text[end + 1] || "")))) return false;
            if (!silent) {
                const token = state.push(open === "$$" || open === "\\[" ? "math_display" : "math_inline", "", 0);
                token.content = content;
            }
            state.pos = end + close.length;
            return true;
        }
        end = text.indexOf(close, end + close.length);
    }
    return false;
});

md.block.ruler.before("fence", "display_math", (state, start, limit, silent) => {
    if (state.sCount[start] - state.blkIndent >= 4) return false;
    const line = i => state.src.slice(state.bMarks[i] + state.tShift[i], state.eMarks[i]).trimEnd();
    const first = line(start);
    const close = first === "$$" ? "$$" : first === "\\[" ? "\\]" : null;
    if (!close) return false;
    for (let end = start + 1; end < limit; end++) {
        if (line(end) && state.sCount[end] < state.blkIndent) return false;
        if (line(end) !== close) continue;
        if (!silent) {
            const token = state.push("math_display", "", 0);
            token.content = state.getLines(start + 1, end, state.blkIndent, false);
            state.line = end + 1;
        }
        return true;
    }
    return false;
}, { alt: ["paragraph", "reference", "blockquote", "list"] });

function mathHTML(tex, displayMode) {
    try {
        const formula = katex.renderToString(tex, { displayMode, trust: false, strict: "ignore", maxSize: 25 });
        return displayMode ? '<span class="display-math">' + formula + "</span>" : formula;
    } catch {
        return '<code class="math-error">' + escapeHTML(tex) + "</code>";
    }
}
md.renderer.rules.math_inline = (tokens, i) => mathHTML(tokens[i].content, false);
md.renderer.rules.math_display = (tokens, i) => mathHTML(tokens[i].content, true);
const codeFence = md.renderer.rules.fence;
md.renderer.rules.fence = (tokens, i, ...args) => tokens[i].info.trim() === "math"
    ? mathHTML(tokens[i].content, true) : codeFence(tokens, i, ...args);
md.renderer.rules.table_open = () => '<div class="table-wrap"><table>';
md.renderer.rules.table_close = () => "</table></div>";

// Local references are resolved by the app relative to the selected document.
function localReference(path) {
    return !!path && !/^(?:[a-z][a-z\d+.-]*:|[/#])/i.test(path);
}
function assetURL(path) {
    return "md-asset://document/" + encodeURIComponent(path);
}
md.renderer.rules.image = (tokens, i, options, env, renderer) => {
    const token = tokens[i];
    const path = token.attrGet("src");
    const alt = renderer.renderInlineAsText(token.children || [], options, env);
    if (!localReference(path)) return escapeHTML(alt || path || "");
    return '<img loading="lazy" src="' + escapeHTML(assetURL(path)) + '" alt="' + escapeHTML(alt) + '">';
};
md.renderer.rules.link_open = (tokens, i, options, env, renderer) => {
    const href = tokens[i].attrGet("href");
    if (localReference(href)) tokens[i].attrSet("href", assetURL(href));
    return renderer.renderToken(tokens, i, options);
};

function displayDocument(markdown, sourceMode) {
    const reading = document.getElementById("reading");
    const source = document.getElementById("source");
    if (source.textContent !== markdown || !reading.dataset.loaded) {
        source.textContent = markdown;
        reading.innerHTML = md.render(markdown);
        const used = new Set();
        for (const heading of reading.querySelectorAll("h1,h2,h3,h4,h5,h6")) {
            const base = heading.textContent.trim().toLowerCase().replace(/[^\p{L}\p{N}\s_-]/gu, "").replace(/\s+/g, "-");
            let id = base;
            for (let n = 1; used.has(id); n++) id = base + "-" + n;
            heading.id = id;
            used.add(id);
        }
        reading.dataset.loaded = "1";
    }
    reading.hidden = sourceMode;
    source.hidden = !sourceMode;
}

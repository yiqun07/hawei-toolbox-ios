if (!["http:", "https:"].includes(location.protocol) || location.hostname !== "jwts.hitwh.edu.cn") return "";
const normalizePath = path => path.split(";")[0].replace(/\/$/, "");
const path = normalizePath(target);
const documents = [document];
for (let i = 0; i < documents.length && i < 16; i++) {
    for (const frame of documents[i].querySelectorAll("frame,iframe")) {
        try {
            const child = frame.contentDocument;
            if (child?.location.origin === location.origin && documents.length < 16) documents.push(child);
        } catch {}
    }
}
const matches = doc => normalizePath(doc.location.pathname) === path;
const queryDocument = documents.find(matches);
const bodyText = (queryDocument ?? document).body?.innerText.trim() ?? "";
if (/服务器内部错误|NestedServletException/.test(bodyText.slice(0, 2000))) return "error";
if (queryDocument) return "query";
const controls = documents.flatMap(doc => [...doc.querySelectorAll("a,button")]);
const safe = control => {
    const href = control.getAttribute("href");
    if (!href || href.startsWith("#") || /^javascript:/i.test(href)) return true;
    try { return new URL(href, control.ownerDocument.baseURI).origin === location.origin; }
    catch { return false; }
};
const label = element => element.textContent.replace(/\s/g, "");
const visible = element => element.getClientRects().length && getComputedStyle(element).visibility !== "hidden";
const query = controls.find(control => visible(control) && safe(control) &&
    ((control.pathname && normalizePath(control.pathname) === path) || (queryLabel && label(control) === queryLabel)));
if (query && canOpenQuery) {
    query.click();
    return "opened";
}
const menu = controls.find(control => visible(control) && safe(control) && menuLabels.includes(label(control)));
if (menu && canOpenMenu && !query) {
    menu.click();
    return "menu";
}
return "";

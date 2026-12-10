// The docked window's marker page (dock.html, CFG-1328 Q-1328-9): the title is the marker from the address (#AFOS dock <hex>),
// nothing else — the worker loads the site here once the owner helper has found the window by it.
const marker = decodeURIComponent(location.hash.slice(1));
if (/^AFOS dock [0-9a-f]{12}$/.test(marker)) document.title = marker;

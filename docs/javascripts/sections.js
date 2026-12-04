const SEEN_MS = 3000;

let observer = null;
const timers = new Map();

function headingText(heading) {
    const copy = heading.cloneNode(true);
    copy.querySelectorAll(".headerlink").forEach((link) => link.remove());
    return copy.textContent.trim();
}

function send(heading) {
    (function () { window.dataLayer.push(arguments); })("event", "section_view", {
        page: location.pathname,
        section: headingText(heading),
        section_id: heading.id,
    });
}

document$.subscribe(() => {
    observer?.disconnect();
    timers.forEach(clearTimeout);
    timers.clear();
    if (!window.dataLayer) return;

    const headings = document.querySelectorAll(".md-content article h2[id], .md-content article h3[id]");
    if (!headings.length) return;

    observer = new IntersectionObserver((entries) => {
        for (const { target, isIntersecting } of entries) {
            if (isIntersecting && !timers.has(target)) {
                timers.set(target, setTimeout(() => {
                    observer.unobserve(target);
                    send(target);
                }, SEEN_MS));
            } else if (!isIntersecting && timers.has(target)) {
                clearTimeout(timers.get(target));
                timers.delete(target);
            }
        }
    });
    headings.forEach((heading) => observer.observe(heading));
});

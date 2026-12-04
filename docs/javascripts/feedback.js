const FORM_URL =
    "https://docs.google.com/forms/d/e/1FAIpQLSf98jat6a9wu19b5SRQIs0Y5sln3Z6wIf_mRwkX1vD8o4IgdQ/formResponse";
const ENTRY_PAGE = "entry.1505061080";
const ENTRY_FEEDBACK = "entry.1945724675";
const ENTRY_CONTACT = "entry.1503144522";

const RATINGS = {
    2: { name: "Helpful", prompt: "Anything we could add or improve?" },
    1: { name: "Okay", prompt: "What could be clearer?" },
    0: { name: "Confusing", prompt: "What was unclear or missing?" },
};

function buildPanel(rating) {
    const panel = document.createElement("div");
    panel.className = "chrono-feedback";
    panel.innerHTML = `
        <label for="chrono-feedback-text">${RATINGS[rating].prompt}</label>
        <textarea id="chrono-feedback-text" rows="4" maxlength="4000"></textarea>
        <label for="chrono-feedback-contact">Discord or other contact (optional)</label>
        <input id="chrono-feedback-contact" type="text" maxlength="200">
        <div class="chrono-feedback__actions">
            <button type="button" class="md-button md-button--primary">Send feedback</button>
            <span class="chrono-feedback__status" role="status"></span>
        </div>`;

    const text = panel.querySelector("textarea");
    const contact = panel.querySelector("input");
    const button = panel.querySelector("button");
    const status = panel.querySelector(".chrono-feedback__status");

    button.addEventListener("click", async () => {
        const feedback = text.value.trim();
        if (!feedback) {
            status.textContent = "Please write something first.";
            text.focus();
            return;
        }
        const body = new URLSearchParams();
        body.set(ENTRY_PAGE, location.origin + location.pathname);
        body.set(ENTRY_FEEDBACK, `[${RATINGS[rating].name}] ${feedback}`);
        body.set(ENTRY_CONTACT, contact.value.trim());

        button.disabled = true;
        status.textContent = "Sending…";
        try {
            await fetch(FORM_URL, { method: "POST", mode: "no-cors", body });
            panel.replaceChildren(Object.assign(document.createElement("p"), {
                textContent: "Thanks! Your feedback was sent.",
            }));
        } catch {
            button.disabled = false;
            status.textContent = "Couldn't send. Please try again.";
        }
    });
    return panel;
}

document$.subscribe(() => {
    const form = document.forms.feedback;
    if (!form) return;
    if (!window.dataLayer) {
        for (const button of form.querySelectorAll("[type=submit]")) {
            button.addEventListener("click", (event) => {
                event.preventDefault();
                form.firstElementChild.disabled = true;
                const value = button.getAttribute("data-md-value");
                const note = form.querySelector(`.md-feedback__note [data-md-value="${value}"]`);
                if (note) note.hidden = false;
            });
        }
        form.hidden = false;
    }
    for (const rating of Object.keys(RATINGS)) {
        const button = form.querySelector(`[type=submit][data-md-value="${rating}"]`);
        button?.addEventListener("click", () => {
            if (form.nextElementSibling?.classList.contains("chrono-feedback")) return;
            const panel = buildPanel(rating);
            form.after(panel);
            panel.querySelector("textarea").focus();
        });
    }
});

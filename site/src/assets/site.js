// Each block is independent, so any of them can be removed without touching the others.

// Status bar: marks the window (section) currently on screen, like tmux marks the active window.
(() => {
  const links = Array.from(window.document.querySelectorAll(".tmux-windows a"));
  const sections = Array.from(window.document.querySelectorAll("section[data-window]"));
  if (!links.length || !("IntersectionObserver" in window)) {
    return;
  }
  const mark = (id) => {
    for (const link of links) {
      link.setAttribute("aria-current", String(link.dataset.window === id));
    }
  };
  const visible = new Map();
  const observer = new window.IntersectionObserver(
    (entries) => {
      for (const entry of entries) {
        visible.set(entry.target.dataset.window, entry.intersectionRatio);
      }
      const best = Array.from(visible.entries()).sort((a, b) => b[1] - a[1])[0];
      mark(best && best[1] > 0 ? best[0] : "");
    },
    { threshold: [0, 0.15, 0.35, 0.6, 1] },
  );
  sections.forEach((s) => observer.observe(s));
})();

// Status bar clock, in the visitor's local time.
(() => {
  const clock = window.document.querySelector(".tmux-clock");
  if (!clock) {
    return;
  }
  const tick = () => {
    const now = new Date();
    const pad = (n) => String(n).padStart(2, "0");
    clock.textContent = `${pad(now.getHours())}:${pad(now.getMinutes())} ${pad(now.getDate())}-${now.toLocaleString("en", { month: "short" })}`;
  };
  tick();
  window.setInterval(tick, 15000);
})();

// Video chapters: seek on click and highlight the chapter that is playing.
(() => {
  const video = window.document.getElementById("tour-video");
  const buttons = Array.from(window.document.querySelectorAll(".chapters button"));
  if (!video || !buttons.length) {
    return;
  }
  const starts = buttons.map((b) => Number(b.dataset.t));
  for (const button of buttons) {
    button.addEventListener("click", () => {
      video.currentTime = Number(button.dataset.t);
      video.play().catch(() => {});
    });
  }
  video.addEventListener("timeupdate", () => {
    let current = 0;
    starts.forEach((t, i) => {
      if (video.currentTime >= t) {
        current = i;
      }
    });
    buttons.forEach((b, i) => b.setAttribute("aria-current", String(i === current && video.currentTime > 0)));
  });
})();

// Keys bar replica: explains each key; CTRL and ALT stay on until the next key, as in the app.
(() => {
  const keys = Array.from(window.document.querySelectorAll(".keys .key"));
  const info = window.document.querySelector(".key-info");
  if (!keys.length || !info) {
    return;
  }
  for (const key of keys) {
    key.addEventListener("click", () => {
      if (key.classList.contains("sticky")) {
        const on = key.getAttribute("aria-pressed") !== "true";
        key.setAttribute("aria-pressed", String(on));
        info.textContent = on ? key.dataset.info : `${key.textContent} released.`;
        return;
      }
      const held = keys.filter((k) => k.getAttribute("aria-pressed") === "true");
      // Quick-command slots send a saved line, so modifiers do not combine with them.
      if (key.classList.contains("q")) {
        info.textContent = key.dataset.info;
        held.forEach((k) => k.setAttribute("aria-pressed", "false"));
        return;
      }
      const combo = held.map((k) => k.textContent).concat(key.textContent.trim()).join("+");
      info.textContent = held.length ? `${combo} sent. Sticky modifiers released.` : key.dataset.info;
      held.forEach((k) => k.setAttribute("aria-pressed", "false"));
    });
  }
})();

// Copy buttons for the checksum.
(() => {
  for (const button of window.document.querySelectorAll("[data-copy]")) {
    button.addEventListener("click", () => {
      const source = window.document.getElementById(button.dataset.copy);
      if (!source || !window.navigator.clipboard) {
        return;
      }
      window.navigator.clipboard.writeText(source.textContent.trim()).then(() => {
        button.textContent = "Copied";
        window.setTimeout(() => {
          button.textContent = "Copy";
        }, 1600);
      });
    });
  }
})();

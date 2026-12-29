/* The clips, the tour and the copy buttons. Without scripting the page still
   works: the clips show their poster, and the four workspaces stand one under
   another. */

(function clips() {
  const still = matchMedia('(prefers-reduced-motion: reduce)');
  const demo = document.getElementById('demo');
  const sound = document.getElementById('demoSound');
  const clips = document.querySelectorAll('video.clip');

  /* A clip plays, silently, only while it can be seen. Somebody who asked for
     less motion gets the browser's own controls instead. */
  function manual(clip) { clip.controls = true; clip.pause(); }

  const watch = new IntersectionObserver((entries) => {
    for (const { target, isIntersecting } of entries) {
      if (target.controls) {
        if (!isIntersecting && !target.muted) target.pause();
        continue;
      }
      if (isIntersecting) target.play().catch(() => manual(target));
      else target.pause();
    }
  }, { threshold: 0.35 });

  for (const clip of clips) {
    if (still.matches) manual(clip);
    watch.observe(clip);
  }

  if (demo && sound) {
    sound.hidden = false;
    sound.addEventListener('click', () => {
      demo.controls = true;
      demo.loop = false;
      demo.muted = false;
      demo.currentTime = 0;
      demo.play();
      sound.hidden = true;
      demo.focus();
    });
  }
})();

(function tour() {
  const root = document.getElementById('tour');
  if (!root) return;
  const list = root.querySelector('[role="tablist"]');
  const tabs = [...list.querySelectorAll('[role="tab"]')];
  const panel = (tab) => document.getElementById(tab.getAttribute('aria-controls'));

  function show(tab, focus) {
    for (const other of tabs) {
      const chosen = other === tab;
      other.setAttribute('aria-selected', String(chosen));
      other.tabIndex = chosen ? 0 : -1;
      panel(other).hidden = !chosen;
    }
    if (focus) tab.focus();
  }

  for (const tab of tabs) {
    panel(tab).setAttribute('role', 'tabpanel');
    panel(tab).setAttribute('aria-labelledby', tab.id);
    tab.addEventListener('click', () => show(tab));
  }
  list.addEventListener('keydown', (event) => {
    const step = { ArrowRight: 1, ArrowLeft: -1 }[event.key];
    const at = tabs.indexOf(document.activeElement);
    if (at < 0) return;
    if (step) show(tabs[(at + step + tabs.length) % tabs.length], true);
    else if (event.key === 'Home') show(tabs[0], true);
    else if (event.key === 'End') show(tabs[tabs.length - 1], true);
    else return;
    event.preventDefault();
  });
  list.hidden = false;
  show(tabs[0]);
})();

(function copyButtons() {
  for (const button of document.querySelectorAll('.copy')) {
    button.addEventListener('click', async () => {
      const text = button.dataset.copy || '';
      try {
        await navigator.clipboard.writeText(text);
        button.dataset.state = 'done';
        button.textContent = 'Copied';
      } catch (error) {
        /* Clipboard access can be refused; say so rather than lying. */
        button.textContent = 'Select it';
        return;
      }
      setTimeout(() => {
        delete button.dataset.state;
        button.textContent = 'Copy';
      }, 1600);
    });
  }
})();

const THEME_KEY = 'watchdog_admin_theme';
const THEME_META_COLOR = {
  daylight: '#F4F6F9',
  'night-tactical': '#0B0F14',
};

export function initTheme(toggleBtn, iconEl, labelEl) {
  let current = 'daylight';
  try {
    const saved = localStorage.getItem(THEME_KEY);
    if (saved === 'night-tactical' || saved === 'daylight') current = saved;
  } catch {
    // ignore
  }

  const toggleButtons = Array.from(document.querySelectorAll('[data-theme-toggle]'));
  if (toggleBtn && !toggleButtons.includes(toggleBtn)) {
    toggleButtons.push(toggleBtn);
  }

  function syncToggleUI(theme) {
    const isNight = theme === 'night-tactical';
    const labelText = isNight ? '暗曜指挥' : '昼白指挥';

    for (const btn of toggleButtons) {
      btn.setAttribute('aria-pressed', isNight ? 'true' : 'false');
      const sun = btn.querySelector('.theme-icon-sun');
      const moon = btn.querySelector('.theme-icon-moon');
      if (sun) sun.toggleAttribute('hidden', isNight);
      if (moon) moon.toggleAttribute('hidden', !isNight);
      const lbl = btn.querySelector('[data-theme-label]');
      if (lbl) lbl.textContent = labelText;
    }

    if (labelEl && !labelEl.hasAttribute('data-theme-label')) {
      labelEl.textContent = labelText;
    }
    if (iconEl && !iconEl.querySelector('svg')) {
      iconEl.textContent = isNight ? '暗' : '昼';
    }
  }

  function apply(theme) {
    current = theme === 'night-tactical' ? 'night-tactical' : 'daylight';
    document.documentElement.setAttribute('data-theme', current);

    const metaTheme = document.querySelector('meta[name="theme-color"]');
    if (metaTheme) {
      metaTheme.setAttribute('content', THEME_META_COLOR[current]);
    }

    syncToggleUI(current);

    try {
      localStorage.setItem(THEME_KEY, current);
    } catch {
      // ignore
    }
  }

  apply(current);

  const handleToggle = () => {
    apply(current === 'daylight' ? 'night-tactical' : 'daylight');
  };

  for (const btn of toggleButtons) {
    btn.addEventListener('click', handleToggle);
  }

  return {
    getTheme: () => current,
    setTheme: apply,
  };
}

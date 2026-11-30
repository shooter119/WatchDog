const VALID_ROUTES = new Set(['sites', 'panos', 'hazmats', 'water-sources', 'access']);

export function extractHandoffTicket(hash = window.location.hash) {
  const raw = String(hash || '');
  const match = raw.match(/^#handoff=(.*)$/);
  if (!match) return null;
  let decoded = '';
  try {
    decoded = decodeURIComponent(match[1]);
  } catch {
    decoded = match[1];
  }
  return decoded.trim();
}

export function createHandoffConsumer({
  getHash = () => window.location.hash,
  replaceUrl = (url) => history.replaceState(null, '', url),
  exchangeTicket,
  onSuccess,
  onFailure,
}) {
  let inFlight = false;
  return async function consumeHandoffIfPresent() {
    const ticket = extractHandoffTicket(getHash());
    if (ticket === null) return false;
    replaceUrl('/admin/#/sites');
    if (inFlight) return true;
    if (!ticket) {
      onFailure?.('手机一键登录链接无效，请切回火场智控 App → 我的 → 打开管理后台重新进入');
      return true;
    }
    inFlight = true;
    try {
      const data = await exchangeTicket(ticket);
      if (data?.member) {
        onSuccess?.(data.member, data.csrf);
      } else {
        onFailure?.('手机一键登录失败，请切回火场智控 App → 我的 → 打开管理后台重试');
      }
    } catch (err) {
      onFailure?.(err?.message || '手机一键登录链接已失效，请切回火场智控 App → 我的 → 打开管理后台重试');
    } finally {
      inFlight = false;
    }
    return true;
  };
}

export function parseRouteFromHash(hash = window.location.hash) {
  const cleaned = String(hash || '').replace(/^#\/?/, '').split('?')[0].split('/')[0].trim();
  return VALID_ROUTES.has(cleaned) ? cleaned : 'sites';
}

export function createRouter({ getMember, onBeforeLeave, onRouteChange }) {
  let current = 'sites';
  let navigating = false;

  function canAccess(route) {
    if (!VALID_ROUTES.has(route)) return false;
    if (route === 'access') {
      return getMember()?.admin_role === 'platform_admin';
    }
    return true;
  }

  async function navigate(targetRoute, { syncHash = true, force = false } = {}) {
    if (navigating) return false;
    const resolved = canAccess(targetRoute) ? targetRoute : 'sites';
    if (!force && resolved === current) {
      if (syncHash && parseRouteFromHash() !== resolved) {
        history.replaceState(null, '', `#/${resolved}`);
      }
      return true;
    }

    navigating = true;
    try {
      if (!force && onBeforeLeave) {
        const allowed = await onBeforeLeave(current, resolved);
        if (!allowed) {
          if (parseRouteFromHash() !== current) {
            history.replaceState(null, '', `#/${current}`);
          }
          return false;
        }
      }
      const prev = current;
      current = resolved;
      if (syncHash && parseRouteFromHash() !== resolved) {
        history.pushState(null, '', `#/${resolved}`);
      }
      await onRouteChange(resolved, prev);
      return true;
    } finally {
      navigating = false;
    }
  }

  function resetToDefault() {
    current = 'sites';
  }

  window.addEventListener('hashchange', () => {
    if (extractHandoffTicket(window.location.hash) !== null) return;
    if (!getMember()) return;
    const target = parseRouteFromHash();
    if (target !== current) {
      navigate(target, { syncHash: false });
    }
  });

  return {
    getCurrent: () => current,
    canAccess,
    navigate,
    resetToDefault,
  };
}

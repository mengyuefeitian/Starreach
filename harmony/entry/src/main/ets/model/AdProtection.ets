// Count DOM slots separately from ArkWeb's resource callbacks. These selectors
// only match explicit ad infrastructure and the verified IPPure ad container.
// When generic filtering is active, also neutralize transparent click-capture
// overlays stacked above <video> players without removing DOM nodes.
export function scanAdSlots(generic: boolean, supplemental: boolean): string {
  return `(() => {
  const selectors = [];
  if (${generic}) selectors.push('ins.adsbygoogle, iframe[id^="google_ads_iframe_"]');
  if (${supplemental} && /(^|\\.)ippure\\.com$/.test(location.hostname)) selectors.push('.ippure-ads');
  const state = window.__starreachAdSlots ||= { hidden: new Map(), passthrough: new Map(), seen: new WeakSet(), total: 0 };
  for (const [slot, previous] of state.hidden) {
    if (!slot.isConnected) {
      if (slot.style.getPropertyValue('display') === 'none' && slot.style.getPropertyPriority('display') === 'important') {
        slot.style.setProperty('display', previous.value, previous.priority);
      }
      state.hidden.delete(slot);
    }
  }
  for (const [overlay, previous] of state.passthrough) {
    if (!overlay.isConnected) {
      if (overlay.style.getPropertyValue('pointer-events') === 'none' &&
        overlay.style.getPropertyPriority('pointer-events') === 'important') {
        overlay.style.setProperty('pointer-events', previous.value, previous.priority);
      }
      state.passthrough.delete(overlay);
    }
  }
  if (selectors.length) {
    const selector = selectors.join(', ');
    for (const slot of document.querySelectorAll(selector)) {
      if (slot.parentElement?.closest(selector)) continue;
      if (!state.hidden.has(slot)) {
        if (getComputedStyle(slot).display === 'none') continue;
        state.hidden.set(slot, {
          value: slot.style.getPropertyValue('display'), priority: slot.style.getPropertyPriority('display')
        });
      }
      slot.style.setProperty('display', 'none', 'important');
      if (getComputedStyle(slot).display !== 'none') continue;
      const ads = slot.classList.contains('ippure-ads') ? slot.querySelectorAll(':scope > a') : [slot];
      for (const ad of ads) {
        if (!state.seen.has(ad)) {
          state.seen.add(ad);
          state.total++;
        }
      }
    }
  }
  if (${generic} && typeof document.elementsFromPoint === 'function') {
    const isTransparentColor = (color) => !color || color === 'transparent' || /rgba\\([^)]*,\\s*0(?:\\.0+)?\\s*\\)/i.test(color);
    const hasNoVisibleBorder = (style) => {
      const width = parseFloat(style.borderTopWidth) + parseFloat(style.borderRightWidth) +
        parseFloat(style.borderBottomWidth) + parseFloat(style.borderLeftWidth);
      return !(width > 0) || isTransparentColor(style.borderTopColor);
    };
    const isTransparentOverlay = (el, style) => {
      const opacity = parseFloat(style.opacity);
      if (Number.isFinite(opacity) && opacity <= 0.05) {
        return true;
      }
      if (!isTransparentColor(style.backgroundColor) || style.backgroundImage !== 'none' || !hasNoVisibleBorder(style)) {
        return false;
      }
      if (el.textContent && el.textContent.trim().length > 0) {
        return false;
      }
      if (el.querySelector('img, svg, button, input, select, textarea, video, canvas, iframe')) {
        return false;
      }
      return true;
    };
    const vw = window.innerWidth || 0;
    const vh = window.innerHeight || 0;
    for (const video of document.querySelectorAll('video')) {
      const vr = video.getBoundingClientRect();
      if (vr.width < 120 || vr.height < 80) continue;
      const left = Math.max(0, vr.left);
      const right = Math.min(vw, vr.right);
      const top = Math.max(0, vr.top);
      const bottom = Math.min(vh, vr.bottom);
      if (right - left < 80 || bottom - top < 60) continue;
      const vArea = (right - left) * (bottom - top);
      const cy = top + (bottom - top) * 0.5;
      const points = [
        [left + (right - left) * 0.5, cy],
        [left + (right - left) * 0.25, cy],
        [left + (right - left) * 0.75, cy]
      ];
      for (const [px, py] of points) {
        for (const el of document.elementsFromPoint(px, py)) {
          if (el === video || el.contains(video)) break;
          if (el === document.documentElement || el === document.body) break;
          const tag = el.tagName ? el.tagName.toLowerCase() : '';
          if (tag !== 'div' && tag !== 'a' && tag !== 'span' && tag !== 'section') continue;
          const style = getComputedStyle(el);
          if (style.pointerEvents === 'none') continue;
          if (style.position !== 'fixed' && style.position !== 'absolute') continue;
          const er = el.getBoundingClientRect();
          const ox = Math.max(0, Math.min(er.right, right) - Math.max(er.left, left));
          const oy = Math.max(0, Math.min(er.bottom, bottom) - Math.max(er.top, top));
          const coversVideo = vArea > 0 && (ox * oy) / vArea >= 0.6;
          const coversViewport = vw > 0 && vh > 0 && er.width >= vw * 0.85 && er.height >= vh * 0.85;
          if (!coversVideo && !coversViewport) continue;
          const z = parseInt(style.zIndex, 10);
          if (tag !== 'a' && !(Number.isFinite(z) && z >= 1)) continue;
          if (!isTransparentOverlay(el, style)) continue;
          if (!state.passthrough.has(el)) {
            state.passthrough.set(el, {
              value: el.style.getPropertyValue('pointer-events'),
              priority: el.style.getPropertyPriority('pointer-events')
            });
          }
          el.style.setProperty('pointer-events', 'none', 'important');
          if (!state.seen.has(el)) {
            state.seen.add(el);
            state.total++;
          }
        }
      }
    }
  }
  return state.total;
})()`;
}

export const clearAdSlots = `(() => {
  const state = window.__starreachAdSlots;
  if (!state) return;
  for (const [slot, previous] of state.hidden) {
    if (slot.style.getPropertyValue('display') === 'none' && slot.style.getPropertyPriority('display') === 'important') {
      slot.style.setProperty('display', previous.value, previous.priority);
    }
  }
  state.hidden.clear();
  if (state.passthrough) {
    for (const [overlay, previous] of state.passthrough) {
      if (overlay.style.getPropertyValue('pointer-events') === 'none' &&
        overlay.style.getPropertyPriority('pointer-events') === 'important') {
        overlay.style.setProperty('pointer-events', previous.value, previous.priority);
      }
    }
    state.passthrough.clear();
  }
})()`;

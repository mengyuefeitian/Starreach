// Count DOM slots separately from ArkWeb's resource callbacks. These selectors
// only match explicit ad infrastructure and the verified IPPure ad container.
export function scanAdSlots(generic: boolean, supplemental: boolean): string {
  return `(() => {
  const selectors = [];
  if (${generic}) selectors.push('ins.adsbygoogle, iframe[id^="google_ads_iframe_"]');
  if (${supplemental} && /(^|\\.)ippure\\.com$/.test(location.hostname)) selectors.push('.ippure-ads');
  if (!selectors.length) return 0;
  const selector = selectors.join(', ');
  const state = window.__starreachAdSlots ||= { hidden: new Map(), seen: new WeakSet(), total: 0 };
  for (const [slot, previous] of state.hidden) {
    if (!slot.isConnected) {
      if (slot.style.getPropertyValue('display') === 'none' && slot.style.getPropertyPriority('display') === 'important') {
        slot.style.setProperty('display', previous.value, previous.priority);
      }
      state.hidden.delete(slot);
    }
  }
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
})()`;

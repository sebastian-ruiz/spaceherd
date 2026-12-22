// Stand-in for the CSS anchor positioning VS Code uses to place webviews.
if (window === top && !CSS.supports('anchor-name', '--x')) {
  const owner = new WeakMap(), anchors = new Map(), placed = new Map();
  const d = Object.getOwnPropertyDescriptor(HTMLElement.prototype, 'style') || Object.getOwnPropertyDescriptor(ElementCSSInlineStyle.prototype, 'style');
  Object.defineProperty(HTMLElement.prototype, 'style', { ...d, get() { const s = d.get.call(this); owner.set(s, this); return s; } });
  const P = CSSStyleDeclaration.prototype, set = P.setProperty, get = P.getPropertyValue, rm = P.removeProperty, names = new WeakMap();
  P.setProperty = function (k, v, p) {
    const el = owner.get(this);
    if (el && k === 'anchor-name') { names.set(el, v); anchors.set(v, new WeakRef(el)); return; }
    if (el && k === 'position-anchor') { placed.set(el, v); schedule(); return; }
    return set.call(this, k, v, p); };
  P.getPropertyValue = function (k) { const el = owner.get(this); return el && k === 'anchor-name' ? names.get(el) || '' : get.call(this, k); };
  P.removeProperty = function (k) { const el = owner.get(this); if (el && k === 'position-anchor') placed.delete(el); return rm.call(this, k); };
  let on = false;
  const schedule = () => { if (!on) { on = true; requestAnimationFrame(tick); } };
  const put = (s, k, v) => { if (get.call(s, k) !== v) set.call(s, k, v); };
  function tick() {
    on = false;
    for (const [el, name] of placed) {
      const a = anchors.get(name)?.deref();
      if (!a) { placed.delete(el); continue; }
      if (!el.isConnected || !a.isConnected) continue;
      const r = a.getBoundingClientRect(), s = d.get.call(el), fixed = s.position === 'fixed';
      const o = fixed ? { left: 0, top: 0 } : el.offsetParent?.getBoundingClientRect() || { left: 0, top: 0 };
      put(s, 'left', `${r.left - o.left}px`); put(s, 'top', `${r.top - o.top}px`); put(s, 'width', `${r.width}px`); put(s, 'height', `${r.height}px`);
    }
    if (placed.size) schedule();
  }
}

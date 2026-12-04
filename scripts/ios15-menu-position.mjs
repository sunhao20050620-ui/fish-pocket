// The menus are portaled to body. Older WebKit needs their fixed coordinates
// calculated from the same trigger elements the native CSS anchors use.
if (!CSS.supports('anchor-name', '--dsh-test') || !CSS.supports('top', 'anchor(bottom)')) {
  const triggerProperty = '--dsh-legacy-menu-trigger';
  const targetProperty = '--dsh-legacy-menu-target';
  const modelProperty = '--dsh-model-anchor';
  const styleSelector = [triggerProperty, targetProperty, modelProperty]
    .map((property) => '[style*="' + property + ':"]')
    .join(',');
  const margin = 12;
  let frame;
  let observed = new Set();
  const sizes = new ResizeObserver(schedule);

  function schedule() {
    if (frame === undefined) frame = requestAnimationFrame(update);
  }

  function setStyle(element, property, value) {
    if (element.style.getPropertyValue(property) !== value) {
      element.style.setProperty(property, value, 'important');
    }
  }

  function clamp(value, lower, upper) {
    return Math.min(Math.max(value, lower), Math.max(lower, upper));
  }

  function place(menu, trigger, model, bounds) {
    const anchor = trigger.getBoundingClientRect();
    const gap = model ? 8 : 4;
    const topEdge = menu.hasAttribute('data-context-menu') || menu.hasAttribute('data-contextual')
      ? bounds.top
      : Math.max(bounds.top, parseFloat(getComputedStyle(menu).getPropertyValue('--dsh-frame-overlay-top')) || 0);
    const submenu = menu.dataset.submenuLayout;
    const side = submenu === 'side' ? 'right' : (model ? 'top' : menu.dataset.anchorSide);
    const alignEnd = model || menu.dataset.anchorAlign === 'end';
    const maxWidth = Math.max(0, bounds.right - bounds.left);
    const computed = getComputedStyle(menu);
    const cssMaxWidth = parseFloat(computed.maxWidth) || maxWidth;
    setStyle(menu, 'right', 'auto');
    setStyle(menu, 'bottom', 'auto');
    if (submenu === 'page' || menu.hasAttribute('data-match-anchor-width')) {
      setStyle(menu, 'min-width', Math.min(anchor.width, maxWidth) + 'px');
    }
    // Respect the menu's stylesheet sizing. This only matters when the visible
    // viewport is narrower than the layout viewport, for instance while zoomed.
    const naturalWidth = menu.offsetWidth;
    if (naturalWidth > maxWidth) {
      setStyle(menu, 'min-width', Math.min(parseFloat(computed.minWidth) || 0, maxWidth) + 'px');
      setStyle(menu, 'max-width', Math.min(cssMaxWidth, maxWidth) + 'px');
    } else if (menu.style.getPropertyValue('max-width')) {
      setStyle(menu, 'max-width', Math.min(maxWidth, model ? 420 : 360) + 'px');
    }
    const width = menu.offsetWidth;
    const below = Math.max(0, bounds.bottom - (anchor.bottom + gap));
    const above = Math.max(0, anchor.top - gap - topEdge);
    const heightLimit = model ? 360 : Infinity;
    const contentHeight = submenu ? menu.scrollHeight : Math.max(menu.offsetHeight,
      (menu.querySelector('[role="presentation"]')?.scrollHeight || 0) + menu.offsetHeight -
      (menu.querySelector('[role="presentation"]')?.offsetHeight || 0));
    const desiredHeight = Math.min(contentHeight, heightLimit);
    let left = alignEnd ? anchor.right - width : anchor.left;
    let top;
    let availableHeight;
    if (submenu === 'page') {
      top = clamp(anchor.top, topEdge, bounds.bottom - desiredHeight);
      availableHeight = bounds.bottom - top;
    } else if (side === 'right' && (anchor.right + gap + width <= bounds.right || anchor.left - gap - width >= bounds.left)) {
      left = anchor.right + gap + width <= bounds.right ? anchor.right + gap : anchor.left - gap - width;
      const rowOffset = submenu === 'side' ? parseFloat(computed.getPropertyValue('--dsh-submenu-row-offset')) || 0 : 0;
      top = clamp(anchor.top + rowOffset, topEdge, bounds.bottom - desiredHeight);
      availableHeight = bounds.bottom - top;
    } else {
      const preferAbove = side === 'top';
      const preferredSpace = preferAbove ? above : below;
      const otherSpace = preferAbove ? below : above;
      const useAbove = preferredSpace >= desiredHeight || preferredSpace >= otherSpace
        ? preferAbove : !preferAbove;
      availableHeight = useAbove ? above : below;
      const viewportHeight = bounds.bottom - topEdge;
      if (availableHeight === 0) availableHeight = viewportHeight;
      setStyle(menu, 'max-height', Math.max(0, Math.min(availableHeight, heightLimit)) + 'px');
      top = useAbove ? anchor.top - gap - menu.offsetHeight : anchor.bottom + gap;
    }
    setStyle(menu, 'max-height', Math.max(0, Math.min(availableHeight, heightLimit)) + 'px');
    if (submenu) setStyle(menu, 'overflow-y', 'auto');
    setStyle(menu, 'left', clamp(left, bounds.left, bounds.right - width) + 'px');
    setStyle(menu, 'top', clamp(top, topEdge, bounds.bottom - menu.offsetHeight) + 'px');
  }

  function update() {
    frame = undefined;
    const triggers = new Map();
    const menus = [];
    for (const element of document.querySelectorAll(styleSelector)) {
      const target = element.style.getPropertyValue(targetProperty);
      const trigger = element.style.getPropertyValue(triggerProperty);
      const model = element.style.getPropertyValue(modelProperty);
      if (target) menus.push([element, target, false]);
      else if (trigger) triggers.set(trigger, element);
      else if (element.matches('button[aria-controls]')) triggers.set(model, element);
      else if (model && element.id) menus.push([element, model, true]);
    }
    const viewport = window.visualViewport;
    const left = viewport?.offsetLeft ?? 0;
    const top = viewport?.offsetTop ?? 0;
    const bounds = {
      left: left + margin,
      top: top + margin,
      right: left + (viewport?.width ?? window.innerWidth) - margin,
      bottom: top + (viewport?.height ?? window.innerHeight) - margin,
    };
    const next = new Set();
    for (const [menu, target, model] of menus) {
      const trigger = triggers.get(target);
      if (!trigger || !menu.getClientRects().length) continue;
      place(menu, trigger, model, bounds);
      next.add(menu);
      next.add(trigger);
    }
    for (const element of observed) if (!next.has(element)) sizes.unobserve(element);
    for (const element of next) if (!observed.has(element)) sizes.observe(element);
    observed = next;
  }

  function start() {
    new MutationObserver(schedule).observe(document.body, {
      childList: true,
      subtree: true,
      attributes: true,
      attributeFilter: ['style', 'class', 'aria-controls', 'data-anchor-side', 'data-anchor-align', 'data-submenu-layout'],
    });
    window.addEventListener('scroll', schedule, true);
    window.addEventListener('resize', schedule);
    window.visualViewport?.addEventListener('resize', schedule);
    window.visualViewport?.addEventListener('scroll', schedule);
    schedule();
  }

  if (document.body) start();
  else document.addEventListener('DOMContentLoaded', start, { once: true });
}

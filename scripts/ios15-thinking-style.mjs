// Older WebKit cannot clip or mask the moving copy of the running label.
// Hide that decorative layer while keeping the label and its live clock visible.
if (!CSS.supports('overflow', 'clip') || !CSS.supports('mask-image', 'linear-gradient(black, transparent)')) {
  const style = document.createElement('style');
  style.textContent = `
    [data-chat-running] [data-shimmer] > [aria-hidden="true"][inert] {
      display: none;
    }
  `;
  if (document.head) {
    document.head.append(style);
  } else {
    document.addEventListener('DOMContentLoaded', () => document.head.append(style), { once: true });
  }
}

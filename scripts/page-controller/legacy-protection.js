const privateAutocomplete = /^(?:new-password|current-password|one-time-code|webauthn)$/;
const privateFieldName = /^(?:password|passcode|passwd|pwd|otp|otppin|mfa|mfacode|2fa|2facode|onetimecode|verificationcode)(?:\d+)?$/;
let actionGeneration = 0;

export function isCredentialField(node) {
  if (node?.localName === 'label') return isCredentialField(node.control);
  if (node?.localName !== 'input' && node?.localName !== 'textarea' && !node?.isContentEditable) return false;
  if (node.type === 'password') return true;
  const tokens = (node.getAttribute('autocomplete') || '').toLowerCase().split(/\s+/);
  if (tokens.some((token) => privateAutocomplete.test(token))) return true;
  return ['id', 'name', 'aria-label', 'placeholder'].some((attribute) => {
    const words = (node.getAttribute(attribute) || '').toLowerCase().split(/[^a-z0-9]+/);
    return privateFieldName.test(words.join('')) || words.some((word) => privateFieldName.test(word));
  });
}

export function containsCredentialFields() {
  const pending = [document];
  while (pending.length) {
    const node = pending.pop();
    if (isCredentialField(node)) return true;
    for (const child of node.children) pending.push(child);
    if (node.shadowRoot) pending.push(node.shadowRoot);
    if (node.localName === 'iframe' && node.contentDocument) pending.push(node.contentDocument);
  }
  return false;
}

export function cancelActions() {
  actionGeneration++;
}

export function checkAction(action, ...nodes) {
  if (action !== actionGeneration) throw new Error('Browser control changed while the action was pending.');
  for (const node of nodes) {
    if (!node.isConnected) throw new Error('The page changed. Read it again to refresh element numbers.');
    if (isCredentialField(node) || isCredentialField(node.closest('label'))) {
      throw new Error('Enter credentials by taking over the browser.');
    }
  }
}

export function startAction(element) {
  checkAction(actionGeneration, element);
  return actionGeneration;
}

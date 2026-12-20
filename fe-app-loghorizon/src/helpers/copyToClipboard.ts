import { showToast } from './showToast';

export function copyToClipboard(text: string) {
  const textarea = document.createElement('textarea');
  textarea.value = text;
  document.body.appendChild(textarea);
  textarea.select();
  try {
    document.execCommand('copy');
    showToast(_('Copied'), 'success');
  } catch {
    showToast(_('Failed to copy!'), 'error');
  }
  document.body.removeChild(textarea);
}

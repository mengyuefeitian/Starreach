import { url } from '@kit.ArkTS';

export function isWebAddress(value: string): boolean {
  if (!/^https?:\/\/[^/\s?#]+/i.test(value) || /[\s\\\x00-\x1f\x7f]/.test(value)) {
    return false;
  }
  try {
    const parsed = url.URL.parseURL(value);
    return parsed.hostname.length > 0 && !parsed.username && !parsed.password &&
      !/^https?:\/\/[^/?#]*@/i.test(value);
  } catch {
    return false;
  }
}

export function resolveAddress(input: string, engine: string): string {
  const value = input.trim();
  if (!value) {
    return '';
  }
  if (/^https?:/i.test(value)) {
    return isWebAddress(value) ? value : '';
  }
  const hostname = /^(?:(?:[\p{L}\p{N}-]+\.)+[\p{L}\p{N}-]+|localhost|\[[0-9a-f:]+\])(?::\d+)?(?:[/?#].*)?$/iu;
  if (hostname.test(value)) {
    const address = 'https://' + value;
    return isWebAddress(address) ? address : '';
  }
  if (/^[a-z][a-z0-9+.-]*:/i.test(value)) {
    return '';
  }
  const prefix = engine === 'baidu' ? 'https://www.baidu.com/s?wd=' : 'https://www.bing.com/search?q=';
  return prefix + encodeURIComponent(value);
}

export function authorized(requestState: string, state: string | undefined, code: string | undefined): boolean {
  return requestState.length > 0 && requestState === state && Boolean(code?.trim());
}

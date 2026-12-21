export function cleanUserAgent(value: string): string {
  if (value.length > 512 || /[^\x20-\x7e]/.test(value)) {
    return '';
  }
  return value.trim();
}

export function userAgentFor(profile: string, custom: string, native: string): string {
  if (profile === 'custom') {
    return cleanUserAgent(custom) || native;
  }
  if (profile === 'chrome' || profile === 'edge') {
    const major = native.match(/Chrome\/(\d+)/)?.[1];
    if (!major) {
      return native;
    }
    const version = major + '.0.0.0';
    const mobile = 'Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/' +
      version + ' Mobile Safari/537.36';
    return profile === 'edge' ? mobile + ' EdgA/' + version : mobile;
  }
  return native;
}

interface HttpRequestHeader {
  headerKey: string;
  headerValue: string;
}

export function shouldDisplayHttpError(mainFrame: boolean, requestUrl: string, pageUrl: string,
  headers: HttpRequestHeader[] = []): boolean {
  if (!mainFrame || !pageUrl || requestUrl.split('#')[0] !== pageUrl.split('#')[0]) {
    return false;
  }
  // ArkWeb may report a speculative navigation as a main-frame error.
  return !headers.some(header => {
    const name = header.headerKey.toLowerCase();
    return (name === 'sec-purpose' || name === 'purpose') && /\b(?:prefetch|prerender)\b/i.test(header.headerValue);
  });
}

export function transientErrorDelayMs(isHttpError: boolean, code: number): number {
  if (isHttpError && code === 503) {
    return 450;
  }
  if (!isHttpError && (code === -102 || code === -101 || code === -7)) {
    return 250;
  }
  return 0;
}

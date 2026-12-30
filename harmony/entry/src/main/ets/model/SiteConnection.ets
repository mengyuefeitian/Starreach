export enum ConnectionSignal {
  Unconfirmed,
  Verified,
  Warning,
  Rejected
}

export enum ConnectionState {
  Unconfirmed,
  Encrypted,
  Plaintext,
  Warning,
  Rejected
}

export function siteConnection(address: string, signal: ConnectionSignal): ConnectionState {
  if (signal === ConnectionSignal.Rejected) {
    return ConnectionState.Rejected;
  }
  if (/^http:\/\//i.test(address)) {
    return ConnectionState.Plaintext;
  }
  if (/^https:\/\//i.test(address)) {
    if (signal === ConnectionSignal.Verified) {
      return ConnectionState.Encrypted;
    }
    if (signal === ConnectionSignal.Warning) {
      return ConnectionState.Warning;
    }
  }
  return ConnectionState.Unconfirmed;
}

// The ArkWeb network stack reserves -200 through -218 for certificate errors;
// -219 (ARKWEB_ERR_CERT_END) is a sentinel rather than an error.
export function certificateRejected(code: number): boolean {
  return (code <= -200 && code > -219) || code === -150 || code === -167;
}

// https 和 wss 共用一张证书；返回“主机:端口”，别的地址返回空
function secureOrigin(address: string): string {
  const found = /^(?:https|wss):\/\/([^\/?#]+)/i.exec(address.trim());
  if (!found) {
    return '';
  }
  const authority = found[1].slice(found[1].lastIndexOf('@') + 1).toLowerCase();
  return /:\d+$/.test(authority) ? authority : authority + ':443';
}

export function sameSecureOrigin(first: string, second: string): boolean {
  const origin = secureOrigin(first);
  return origin !== '' && origin === secureOrigin(second);
}

// 用户在警告页放行过的证书错误。只放在内存里，应用重启后重新警告
export class CertificateExceptions {
  private readonly allowed: Set<string> = new Set();
  private ordinaryOrigins: Set<string> = new Set();
  private privateOrigins: Set<string> = new Set();

  allow(privateMode: boolean, address: string, error: number, certificate: string): void {
    const origin = secureOrigin(address);
    if (!origin) {
      return;
    }
    this.allowed.add(this.key(privateMode, origin, error, certificate));
    (privateMode ? this.privateOrigins : this.ordinaryOrigins).add(origin);
  }

  // 证书换了、错误类型变了都要重新警告
  allows(privateMode: boolean, address: string, error: number, certificate: string): boolean {
    const origin = secureOrigin(address);
    return origin !== '' && this.allowed.has(this.key(privateMode, origin, error, certificate));
  }

  // 这个网站放行过证书错误：地址栏标不安全，也不代填密码
  covers(privateMode: boolean, address: string): boolean {
    return (privateMode ? this.privateOrigins : this.ordinaryOrigins).has(secureOrigin(address));
  }

  forgetPrivate(): void {
    const stale: string[] = [];
    this.allowed.forEach((key: string) => {
      if (key.startsWith('private ')) {
        stale.push(key);
      }
    });
    stale.forEach((key: string) => this.allowed.delete(key));
    this.privateOrigins = new Set();
  }

  private key(privateMode: boolean, origin: string, error: number, certificate: string): string {
    return (privateMode ? 'private ' : 'ordinary ') + origin + ' ' + error + ' ' + certificate;
  }
}

export const certificateExceptions: CertificateExceptions = new CertificateExceptions();

// 数值是系统的 SslError
export function certificateReason(error: number): string {
  if (error === 1) {
    return '证书与网址不匹配，可能访问到了冒充的网站。';
  }
  if (error === 2) {
    return '证书已过期或尚未生效。请同时检查手机时间是否正确。';
  }
  if (error === 3) {
    return '证书的颁发机构不受信任，连接可能被他人拦截。';
  }
  return '证书无法通过验证。';
}

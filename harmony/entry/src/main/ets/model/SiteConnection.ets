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

// 代发请求的系统部分：读取扩展的权限和改头规则、解析域名、用 rcp 连接。判断都在 ProxyPolicy.ets、HeaderRules.ets 和
// ProxyFetch.ets 里。以下是在模拟器上确认过的：
// - dnsRules 让 http 和 https 都只连接给出的地址，连不上时不会改用系统解析，所以连接的就是检查过的地址。
//   同一会话会复用已有连接，那条连接的地址当时也检查过。
// - 不设 cookieRepository 时，rcp 不保存、也不发送之前响应里的 Cookie。
// - 内容已解压；状态码和响应头谁先到不一定，都早于内容。
// - 默认的 TLS 设置连不上一部分 Cloudflare 上的网站（握手失败，沉浸式翻译的配置服务器就是其中之一），列出加密套件后正常，
//   原因不明。证书过期、自签名仍会被拒绝。
// 不使用系统代理：经过代理时域名由代理解析，检查过的地址就不算数。只能通过代理上网的网络里，代发请求会失败。
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { webview } from '@kit.ArkWeb';
import { BusinessError } from '@kit.BasicServicesKit';
import { i18n } from '@kit.LocalizationKit';
import { connection } from '@kit.NetworkKit';
import { rcp } from '@kit.RemoteCommunicationKit';
import { applyHeaderRules, Header, HeaderRule, parseHeaderRules, ruleFiles, sendableHeaders } from './HeaderRules';
import { isPackagePath } from './InstallFlow';
import { matchesPattern } from './MatchPattern';
import { logFailure } from './PackagePlatform';
import { Hop, HopEvents, ProxyAccess, ProxyFetch } from './ProxyFetch';
import { hostPermissions, privateAddress, proxyProblem, proxyTarget, resolveRedirect } from './ProxyPolicy';
import { readManifestText, readPackaged } from './SchemePlatform';
import { chromeLanguage } from './ShimData';

// 沉浸式翻译的规则文件约 20 KB。拦截广告的规则有几 MB，用不到，解析会卡住界面
const MAX_RULE_BYTES = 256 * 1024;
const CONNECT_MS = 15000;
// AI 接口可能很久才给出下一段
const IDLE_MS = 120000;
const TOTAL_MS = 600000;
const TLS: rcp.TlsVersionRangeOptions = {
  min: 'TlsV1.2', max: 'TlsV1.3',
  cipherSuite: [
    'TLS_AES_128_GCM_SHA256', 'TLS_AES_256_GCM_SHA384', 'TLS_CHACHA20_POLY1305_SHA256',
    'TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256', 'TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256',
    'TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384', 'TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384',
    'TLS_ECDHE_ECDSA_WITH_CHACHA20_POLY1305_SHA256', 'TLS_ECDHE_RSA_WITH_CHACHA20_POLY1305_SHA256'
  ]
};

function later(run: () => void, ms: number): () => void {
  const timer = setTimeout(run, ms);
  return (): void => clearTimeout(timer);
}

function requestHeaders(headers: Header[]): rcp.RequestHeaders {
  // 名字由扩展决定，直接查对象会把 constructor 这样的当成已有的
  const merged: Map<string, string> = new Map();
  headers.forEach((header: Header): void => {
    const before = merged.get(header.name);
    merged.set(header.name, before === undefined ? header.value : before + ', ' + header.value);
  });
  const made: Record<string, string> = {};
  merged.forEach((value: string, name: string): void => { made[name] = value; });
  return made;
}

function headerPairs(headers: rcp.ResponseHeaders): string[][] {
  const pairs: string[][] = [];
  const given = headers as Record<string, string | string[] | undefined>;
  Object.keys(given).forEach((name: string): void => {
    const value: string | string[] | undefined = given[name];
    if (value !== undefined) {
      (Array.isArray(value) ? value as string[] : [value as string])
        .forEach((one: string): void => { pairs.push([name, one]); });
    }
  });
  return pairs;
}

function requestBody(hop: Hop): ArrayBuffer | undefined {
  if (hop.body === undefined) {
    return undefined;
  }
  // 解码结果可能只是一块更大内存的一部分
  const bytes = new util.Base64Helper().decodeSync(hop.body);
  return bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength) as ArrayBuffer;
}

export class ExtensionNetwork {
  readonly proxy: ProxyFetch;
  private readonly context: common.UIAbilityContext;
  private readonly known: Map<string, Promise<ProxyAccess>> = new Map();
  private session: rcp.Session | undefined = undefined;
  private usual: Header[] | undefined = undefined;

  constructor(context: common.UIAbilityContext, push: (token: string, type: string, id: string, data: string) => boolean,
    drained: (token: string) => Promise<void> | undefined) {
    this.context = context;
    this.proxy = new ProxyFetch({
      access: (id: string): Promise<ProxyAccess> => this.access(id),
      resolve: async (host: string): Promise<string[]> =>
        (await connection.getAddressesByName(host)).map((found: connection.NetAddress): string => found.address),
      send: (hop: Hop, events: HopEvents): () => void => this.send(hop, events),
      push: push,
      drained: drained,
      encode: (data: ArrayBuffer): string => new util.Base64Helper().encodeToStringSync(new Uint8Array(data)),
      defaults: (): Header[] => this.defaults(),
      later: later,
      failed: (reason: string): void => logFailure('proxying an extension request', new Error(reason)),
      matches: matchesPattern
    }, {
      proxyProblem: proxyProblem, proxyTarget: proxyTarget, privateAddress: privateAddress,
      resolveRedirect: resolveRedirect, sendableHeaders: sendableHeaders, applyHeaderRules: applyHeaderRules
    });
  }

  // 扩展停止时调用：文件随后可能被替换，下次重新读取
  forget(id: string): void {
    this.known.delete(id);
  }

  private access(id: string): Promise<ProxyAccess> {
    const known = this.known.get(id);
    if (known !== undefined) {
      return known;
    }
    const reading = this.read(id);
    this.known.set(id, reading);
    // 读取失败的不留着
    reading.catch((): void => {
      if (this.known.get(id) === reading) {
        this.known.delete(id);
      }
    });
    return reading;
  }

  private async read(id: string): Promise<ProxyAccess> {
    const folder = this.context.filesDir + '/extensions/' + id;
    const manifest = await readManifestText(folder);
    if (manifest === undefined) {
      throw new Error('unreadable manifest');
    }
    let rules: HeaderRule[] = [];
    for (const path of ruleFiles(manifest)) {
      const text = isPackagePath(path) ? await readPackaged(folder, path, MAX_RULE_BYTES) : undefined;
      rules = rules.concat(text === undefined ? [] : parseHeaderRules(text, id));
    }
    const access: ProxyAccess = { hosts: hostPermissions(manifest), rules: rules };
    return access;
  }

  private defaults(): Header[] {
    if (this.usual === undefined) {
      const languages = i18n.System.getPreferredLanguageList().map((tag: string): string => chromeLanguage(tag))
        .filter((tag: string, index: number, all: string[]): boolean => tag !== '' && all.indexOf(tag) === index);
      const accepted = languages.map((tag: string, index: number): string =>
        index === 0 ? tag : tag + ';q=' + Math.max(1 - index / 10, 0.1).toFixed(1)).join(',');
      const headers: Header[] = [
        { name: 'accept', value: '*/*' }, { name: 'accept-language', value: accepted },
        { name: 'user-agent', value: webview.WebviewController.getDefaultUserAgent() }
      ];
      this.usual = headers.filter((header: Header): boolean => header.value !== '');
    }
    return this.usual;
  }

  private configuration(hop: Hop, events: rcp.HttpEventsHandler): rcp.Configuration {
    const pinned: rcp.StaticDnsRule = { host: hop.host, port: hop.port, ipAddresses: hop.addresses };
    const configuration: rcp.Configuration = {
      transfer: {
        autoRedirect: false, timeout: { connectMs: CONNECT_MS, inactivityMs: IDLE_MS, transferMs: TOTAL_MS }
      },
      proxy: 'no-proxy',
      security: { tlsRange: TLS },
      // 不加 happyEyeballOnDnsRule 时只用最后一个地址。host 本身是 IPv6 地址时，写进去会失败
      dns: hop.addresses.length === 0 ? undefined : { dnsRules: [pinned], happyEyeballOnDnsRule: true },
      tracing: { httpEventsHandler: events }
    };
    return configuration;
  }

  private send(hop: Hop, events: HopEvents): () => void {
    let status = 0;
    let headers: string[][] | undefined = undefined;
    let isReplied = false;
    const reply = (code: number, pairs: string[][] | undefined): void => {
      // 1xx 之后还有正式的响应
      if (code >= 200 && pairs !== undefined && !isReplied) {
        isReplied = true;
        events.replied(code, pairs);
      }
    };
    const request = new rcp.Request(hop.url, hop.method as rcp.HttpMethod, requestHeaders(hop.headers), requestBody(hop));
    request.configuration = this.configuration(hop, {
      onStatusCodeReceive: (code: number): void => {
        status = code;
        reply(status, headers);
      },
      onHeaderReceive: (given: rcp.ResponseHeaders): void => {
        headers = headerPairs(given);
        reply(status, headers);
      },
      // rcp 等返回的 Promise 完成才给下一块
      onDataReceive: (data: ArrayBuffer): Promise<void> | void => events.received(data)
    });
    this.session = this.session ?? rcp.createSession();
    const session = this.session;
    session.fetch(request).then((response: rcp.Response): void => {
      reply(response.statusCode, headerPairs(response.headers));
      events.ended('');
    }).catch((error: BusinessError): void => events.ended('network error ' + String(error.code)));
    return (): void => session.cancel(request);
  }
}

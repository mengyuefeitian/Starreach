// 注册扩展协议，并用安装目录里的文件应答请求。
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { WebNetErrorList, webview } from '@kit.ArkWeb';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { moduleOpening, modulePrologue, moduleWrapper } from './Injection';
import { Bell } from './Mailbox';
import { CHUNK_BYTES, logFailure } from './PackagePlatform';
import {
  bellNumber, contentType, EarlyRequest, ExpectedPage, EXTENSION_SCHEME, extensionPageCsp, hostedFile, ExtensionUrl, isModulePart, isServed,
  isHopeless, moduleParts, ModuleUrls, parseExtensionUrl, requestKind, resourceAccess, ResourceRequest, siteOrigin
} from './Resources';
import { isPreparedAddress, PreparedFile, PreparedFiles, PreparedRequest } from './PreparedFiles';
import { canRun } from './Registry';
import { sharedExtensions } from './SharedQueuePlatform';

// 与安装时读取 manifest.json 的上限一致
const MAX_MANIFEST_BYTES = 1024 * 1024;
const OK = 200;
const REDIRECT = 307;
const FORBIDDEN = 403;
const NOT_FOUND = 404;
const WRONG_METHOD = 405;
const HANDLER_INVALID = 17100021;
// 只发一个字节时网页收不到，见设计文档 4.3.1
const RING_BYTES = 16;
const READ_BYTES = 256 * 1024;
const UTF8 = 'utf-8';
// 停用、删除和一次性地址都要立即生效，全部不缓存
const COMMON_HEADERS: Header[] = [
  { headerKey: 'Cache-Control', headerValue: 'no-store' },
  { headerKey: 'X-Content-Type-Options', headerValue: 'nosniff' }
];
// 网页跨域 import()、fetch 需要
const PAGE_HEADERS: Header[] = [
  { headerKey: 'Access-Control-Allow-Origin', headerValue: '*' },
  { headerKey: 'Cross-Origin-Resource-Policy', headerValue: 'cross-origin' }
];

// 平台没有写明会保留处理器，由这里引用着，与 controller 同时释放
const attached: WeakMap<webview.WebviewController, webview.WebSchemeHandler> = new WeakMap();

// 一个网页组件的门铃，见 Bridge.connectBell 和 Bridge.stoppedBell
export interface Bells {
  connect: (extensionId: string, frameUrl: string, number: string, bell: Bell) => boolean;
  // 拒绝了一个用这个号码的请求，要在应答之前调用
  refused: (number: string) => void;
  // 号码有效，还没有人用
  isFree: (number: string) => boolean;
  stopped: (number: string) => void;
}

export interface ExtensionServing {
  context: common.UIAbilityContext;
  bells: Bells;
  // 每个网页组件单独一个。应用要在主页面打开扩展页面时，先调用 pages.expect 再加载
  pages: ExpectedPage;
  // 每个网页组件单独一个，用 createModuleUrls 创建
  modules: ModuleUrls;
  // 每个网页组件单独一个，用 createPreparedFiles 创建。组件的 onInterceptRequest 要调用 interceptExtension
  prepared: PreparedFiles;
  // 这个网页组件属于哪个扩展，有 files 时必填
  id?: string;
  // 只在这个网页组件里提供的文件：包内路径 → 内容，优先于包内文件。可能含密钥，只应答 id 自己的页面
  files?: Map<string, string>;
  // 加在用 pages.expect 打开的页面最前面。扩展自己的 HTML 不能改，用它让垫片最先执行
  preface?: string;
}

// interceptExtension 要用的，与同一个网页组件的 ExtensionServing 相同
export interface ExtensionIntercepting {
  context: common.UIAbilityContext;
  bells: Bells;
  modules: ModuleUrls;
  prepared: PreparedFiles;
  incognito: boolean;
  // 已经读好的 manifest。没有时返回 undefined，不提前拒绝
  manifest: (id: string) => string | undefined;
}

// 必须在任何网页组件或 WebviewController 静态方法使用之前调用。
// 绕过 CSP 才能在严格 CSP 的网站上 import()，所以网页能取哪些文件全靠 resourceAccess 限制。
export function registerExtensionScheme(): void {
  const scheme: webview.WebCustomScheme = {
    schemeName: EXTENSION_SCHEME,
    isSupportCORS: true,
    isSupportFetch: true,
    isStandard: true,
    isSecure: true,
    isCspBypassing: true,
    isLocal: false,
    isDisplayIsolated: false,
    isCodeCacheSupported: false
  };
  try {
    webview.WebviewController.customizeSchemes([scheme], true);
  } catch (error) {
    logFailure('registering the extension scheme', error as Error);
  }
}

export function createModuleUrls(): ModuleUrls {
  return new ModuleUrls((): string => util.generateRandomUUID(false));
}

export function createPreparedFiles(): PreparedFiles {
  return new PreparedFiles((): string => util.generateRandomUUID(false).replace(/-/g, ''),
    (run: () => void, ms: number): () => void => {
      const timer = setTimeout(run, ms);
      return (): void => clearTimeout(timer);
    });
}

function reason(status: number): string {
  return status === OK ? 'OK' : status === REDIRECT ? 'Temporary Redirect' : 'Refused';
}

function answer(status: number, mimeType: string): webview.WebSchemeHandlerResponse {
  const response = new webview.WebSchemeHandlerResponse();
  // 不设 NET_OK 请求会失败；也不要调用 setUrl（真机验证过的组合）
  response.setNetErrorCode(WebNetErrorList.NET_OK);
  response.setStatus(status);
  response.setStatusText(reason(status));
  response.setMimeType(mimeType);
  setHeaders(response, COMMON_HEADERS);
  return response;
}

function refuse(handler: webview.WebResourceHandler, status: number): void {
  handler.didReceiveResponse(answer(status, 'text/plain'));
  handler.didFinish();
}

function setHeaders(response: webview.WebSchemeHandlerResponse, headers: Header[]): void {
  headers.forEach((header: Header): void => response.setHeaderByName(header.headerKey, header.headerValue, true));
}

function isText(mimeType: string): boolean {
  return mimeType.startsWith('text/') || mimeType === 'application/json' || mimeType === 'image/svg+xml';
}

function fileHeaders(path: string, csp: string, toPage: boolean): Header[] {
  const mimeType = contentType(path);
  const headers: Header[] = [
    { headerKey: 'Content-Type', headerValue: isText(mimeType) ? mimeType + '; charset=utf-8' : mimeType },
    // 与 Chrome 一样每个文件都带：HTML、SVG 和 Worker 脚本都会用到
    { headerKey: 'Content-Security-Policy', headerValue: csp }
  ];
  return toPage ? headers.concat(PAGE_HEADERS) : headers;
}

function accept(path: string, csp: string, toPage: boolean): webview.WebSchemeHandlerResponse {
  const mimeType = contentType(path);
  const response = answer(OK, mimeType);
  if (isText(mimeType)) {
    response.setEncoding(UTF8);
  }
  setHeaders(response, fileHeaders(path, csp, toPage));
  return response;
}

// 逐级检查，任何一级是符号链接都不打开。找不到或不是普通文件时返回 undefined
async function openPackaged(folder: string, path: string): Promise<fileIo.File | undefined> {
  const parts = path.split('/');
  let current = folder;
  try {
    for (const part of parts) {
      if (!(await fileIo.lstat(current)).isDirectory()) {
        return undefined;
      }
      current += '/' + part;
    }
    if (!(await fileIo.lstat(current)).isFile()) {
      return undefined;
    }
    return await fileIo.open(current, fileIo.OpenMode.READ_ONLY | fileIo.OpenMode.NOFOLLOW);
  } catch {
    return undefined;
  }
}

// 找不到、超过 limit 或没读全时返回 undefined
export async function readPackaged(folder: string, path: string, limit: number): Promise<string | undefined> {
  const file = await openPackaged(folder, path);
  if (file === undefined) {
    return undefined;
  }
  try {
    const size = (await fileIo.stat(file.fd)).size;
    if (size > limit) {
      return undefined;
    }
    const bytes = new ArrayBuffer(size);
    if (await fileIo.read(file.fd, bytes) !== size) {
      return undefined;
    }
    return util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(bytes));
  } finally {
    await fileIo.close(file);
  }
}

export function readManifestText(folder: string): Promise<string | undefined> {
  return readPackaged(folder, 'manifest.json', MAX_MANIFEST_BYTES);
}

function sendText(text: string, handler: webview.WebResourceHandler): void {
  if (text !== '') {
    handler.didReceiveResponseBody(new util.TextEncoder().encodeInto(text).slice().buffer as ArrayBuffer);
  }
}

// 分块异步读取，几 MB 的脚本不会卡住界面。请求已取消时 handler 会抛错，读取随之停止
async function sendFile(file: fileIo.File, handler: webview.WebResourceHandler): Promise<void> {
  while (true) {
    const chunk = new ArrayBuffer(CHUNK_BYTES);
    const count = await fileIo.read(file.fd, chunk);
    if (count <= 0) {
      return;
    }
    handler.didReceiveResponseBody(count === chunk.byteLength ? chunk : chunk.slice(0, count));
  }
}

// 整个文件只占一份内存，页面脚本约 5 MB
async function moduleContent(url: ExtensionUrl, file: fileIo.File): Promise<ArrayBuffer> {
  if (url.part !== 'body') {
    const parts = moduleParts(url);
    const text = url.part === 'open' ? moduleOpening(url.id, url.run) : moduleWrapper(url.id, url.run, parts.opening, parts.body);
    return new util.TextEncoder().encodeInto(text).slice().buffer as ArrayBuffer;
  }
  const size = (await fileIo.stat(file.fd)).size;
  const start = new util.TextEncoder().encodeInto(modulePrologue(url.id, url.run, size));
  const content = new Uint8Array(start.length + size);
  content.set(start);
  const chunk = new ArrayBuffer(READ_BYTES);
  let at = start.length;
  while (at < content.length) {
    const count = await fileIo.read(file.fd, chunk);
    if (count <= 0) {
      throw new Error('The file could not be read');
    }
    content.set(new Uint8Array(chunk, 0, Math.min(count, content.length - at)), at);
    at += count;
  }
  return content.buffer as ArrayBuffer;
}

// 每次都读登记表，停用后马上生效。正在替换文件的也不给
function isServedNow(context: common.UIAbilityContext, id: string, incognito: boolean): boolean {
  const shared = sharedExtensions(context);
  return shared.held.indexOf(id) < 0 && isServed(shared.store.read().filter(canRun), id, incognito);
}

// 正文，见 moduleContent。找不到文件时返回 undefined
async function moduleBody(folder: string, url: ExtensionUrl, csp: string, toPage: boolean): Promise<PreparedFile | undefined> {
  const file = await openPackaged(folder, url.path);
  if (file === undefined) {
    return undefined;
  }
  try {
    const body: PreparedFile = {
      location: folder + '/' + url.path, path: url.path, csp: csp, toPage: toPage, content: await moduleContent(url, file)
    };
    return body;
  } finally {
    await fileIo.close(file);
  }
}

async function serve(address: string, url: ExtensionUrl, request: ResourceRequest, incognito: boolean, serving: ExtensionServing,
  handler: webview.WebResourceHandler): Promise<void> {
  // 恢复完成之前，安装目录可能是更新到一半的
  await sharedExtensions(serving.context).recovered();
  const version = serving.prepared.version(url.id);
  if (!isServedNow(serving.context, url.id, incognito)) {
    refuse(handler, FORBIDDEN);
    return;
  }
  const folder = serving.context.filesDir + '/extensions/' + url.id;
  const manifest = await readManifestText(folder);
  const access = manifest === undefined ? '' : resourceAccess(url, request, manifest);
  if (manifest === undefined || access === '') {
    refuse(handler, FORBIDDEN);
    return;
  }
  // consume 是同步的，两个同时到达的请求只有一个能取到
  const isModule = isModulePart(url);
  if (isModule && !serving.modules.consume(url)) {
    refuse(handler, FORBIDDEN);
    return;
  }
  const csp = extensionPageCsp(manifest);
  const builtIn = hostedFile(url, access, serving.id, serving.files);
  if (builtIn !== undefined) {
    handler.didReceiveResponse(accept(url.path, csp, false));
    sendText(builtIn, handler);
    handler.didFinish();
    return;
  }
  const toPage = access === 'page';
  const origin = siteOrigin(request.frameUrl);
  if (url.part === 'body') {
    moveTo(serving.prepared, await serving.prepared.share(address, origin, version,
      (): Promise<PreparedFile | undefined> => moduleBody(folder, url, csp, toPage)), origin, toPage, handler);
    return;
  }
  const file = await openPackaged(folder, url.path);
  if (file === undefined) {
    refuse(handler, NOT_FOUND);
    return;
  }
  try {
    // 网页的地址不能变，所以只有 HTML 仍由这里发送，通常只有几 KB
    if (request.kind === 'main' || request.kind === 'sub') {
      handler.didReceiveResponse(accept(url.path, csp, toPage));
      sendText(request.expected ? serving.preface ?? '' : '', handler);
      await sendFile(file, handler);
      handler.didFinish();
      return;
    }
    const prepared: PreparedFile = {
      location: folder + '/' + url.path, path: url.path, csp: csp, toPage: toPage,
      content: isModule ? await moduleContent(url, file) : undefined
    };
    moveTo(serving.prepared, serving.prepared.add(address, prepared, origin, version), origin, toPage, handler);
  } finally {
    await fileIo.close(file);
  }
}

// address 来自 PreparedFiles：没有文件时为 undefined，期间扩展已停用时为空
function moveTo(files: PreparedFiles, address: string | undefined, origin: string, toPage: boolean,
  handler: webview.WebResourceHandler): void {
  if (address === undefined || address === '') {
    refuse(handler, address === '' ? FORBIDDEN : NOT_FOUND);
    return;
  }
  const response = answer(REDIRECT, 'text/plain');
  response.setHeaderByName('Location', address, true);
  if (toPage) {
    setHeaders(response, PAGE_HEADERS);
  }
  try {
    handler.didReceiveResponse(response);
    handler.didFinish();
  } catch (error) {
    // 请求已取消，不会有人来取
    files.release(address, origin);
    throw error as Error;
  }
}

function interceptAnswer(status: number, mimeType: string, headers: Header[], data: number | ArrayBuffer): WebResourceResponse {
  const response = new WebResourceResponse();
  response.setResponseCode(status);
  response.setReasonMessage(reason(status));
  response.setResponseMimeType(mimeType);
  response.setResponseEncoding(UTF8);
  response.setResponseHeader(COMMON_HEADERS.concat(headers));
  response.setResponseData(data);
  response.setResponseIsReady(true);
  return response;
}

function headerOf(headers: Header[], name: string): string {
  const found = headers.filter((header: Header): boolean => header.headerKey.toLowerCase() === name);
  return found.length === 1 ? found[0].headerValue : '';
}

function refusal(): WebResourceResponse {
  return interceptAnswer(FORBIDDEN, 'text/plain', [], new ArrayBuffer(0));
}

// 在 onInterceptRequest 里调用，它先于 WebSchemeHandler，网页的每个请求都会问。返回 null 时请求照常进行
export function interceptExtension(request: WebResourceRequest, work: ExtensionIntercepting): WebResourceResponse | null {
  const address = request.getRequestUrl();
  if (!address.startsWith(EXTENSION_SCHEME + ':')) {
    return null;
  }
  const headers = request.getRequestHeader();
  const asked: EarlyRequest = {
    method: request.getRequestMethod(), origin: headerOf(headers, 'origin'), site: headerOf(headers, 'sec-fetch-site'),
    destination: headerOf(headers, 'sec-fetch-dest')
  };
  const url = parseExtensionUrl(address);
  // 从检查到现在，扩展可能已经停用
  const isServing = url !== undefined && isServedNow(work.context, url.id, work.incognito);
  if (isPreparedAddress(address)) {
    const wanted: PreparedRequest = {
      address: address, method: asked.method, origin: asked.origin, destination: asked.destination
    };
    return preparedAnswer(isServing ? work.prepared.take(wanted) : undefined);
  }
  if (url === undefined || !isServing) {
    return isHopeless(undefined, asked, undefined) ? refusal() : null;
  }
  const number = bellNumber(url);
  const isUnknown = (number !== undefined && !work.bells.isFree(number)) || (isModulePart(url) && !work.modules.has(url));
  return isHopeless(isUnknown ? undefined : url, asked, work.manifest(url.id)) ? refusal() : null;
}

function preparedAnswer(file: PreparedFile | undefined): WebResourceResponse {
  if (file === undefined) {
    return refusal();
  }
  let data: number | ArrayBuffer;
  try {
    // 文件由系统读完后关闭；File 对象被回收时不会再关一次，两点都在模拟器上确认过
    data = file.content ?? fileIo.openSync(file.location, fileIo.OpenMode.READ_ONLY | fileIo.OpenMode.NOFOLLOW).fd;
  } catch {
    return interceptAnswer(NOT_FOUND, 'text/plain', [], new ArrayBuffer(0));
  }
  return interceptAnswer(OK, contentType(file.path), fileHeaders(file.path, file.csp, file.toPage), data);
}

function fail(handler: webview.WebResourceHandler, error: Error): void {
  if ((error as BusinessError).code === HANDLER_INVALID) {
    // 网页已取消请求
    return;
  }
  logFailure('serving an extension file', error);
  try {
    handler.didFail(WebNetErrorList.ERR_FAILED, true);
  } catch {
    // 请求已经取消或结束
  }
}

// 不结束的响应，由会话结束。没有内容，拿到也没有用
function bellOf(handler: webview.WebResourceHandler): Bell {
  const bell: Bell = {
    open: (): void => {
      const response = answer(OK, 'application/octet-stream');
      setHeaders(response, PAGE_HEADERS);
      handler.didReceiveResponse(response);
    },
    ring: (): void => handler.didReceiveResponseBody(new ArrayBuffer(RING_BYTES)),
    finish: (): void => handler.didFinish()
  };
  return bell;
}

function fetchSite(request: webview.WebSchemeHandlerRequest): string {
  const found = request.getHeader().filter((header: webview.WebHeader): boolean =>
    header.headerKey.toLowerCase() === 'sec-fetch-site');
  return found.length === 1 ? found[0].headerValue : '';
}

function start(request: webview.WebSchemeHandlerRequest, handler: webview.WebResourceHandler, incognito: boolean,
  serving: ExtensionServing): void {
  const address = request.getRequestUrl();
  const kind = requestKind(request.getRequestResourceType());
  // 任何扩展地址的主页面跳转都用掉声明，包括随后被拒绝的
  const expected = kind === 'main' && serving.pages.take(address);
  const url = parseExtensionUrl(address);
  if (url === undefined) {
    refuse(handler, FORBIDDEN);
    return;
  }
  // 回调返回后 request 可能失效，先把要用的取出来
  const frameUrl = request.getFrameUrl() ?? '';
  const isGet = request.getRequestMethod().toUpperCase() === 'GET';
  const number = bellNumber(url);
  if (number !== undefined) {
    if (!isGet || isPreparedAddress(address) || kind !== 'other' || number === '' ||
      !serving.bells.connect(url.id, frameUrl, number, bellOf(handler))) {
      serving.bells.refused(number);
      refuse(handler, FORBIDDEN);
    }
    return;
  }
  if (isPreparedAddress(address)) {
    // 有效的已经在 interceptExtension 里应答
    refuse(handler, FORBIDDEN);
    return;
  }
  if (!isGet) {
    refuse(handler, WRONG_METHOD);
    return;
  }
  const asked: ResourceRequest = {
    frameUrl: frameUrl === '' && kind === 'script' && isModulePart(url) ? serving.modules.pageOf(url) : frameUrl,
    kind: kind,
    expected: expected,
    opening: serving.id === undefined ? '' : serving.pages.opening,
    fetchSite: fetchSite(request)
  };
  serve(address, url, asked, incognito, serving, handler).catch((error: Error): void => fail(handler, error));
}

// 要在 onControllerAttached 里、加载网页之前调用。
// getFrameUrl 只说明是“触发请求的框架的地址”，跳转、Worker、srcdoc 时的值未经真机验证：
// 跳转不拿它证明是扩展页面；不是 http(s)、本扩展地址时一律拒绝。取不到时见 Resources.ets 的 isOpeningPage，
// 网页组件要在主页面显示时调用 pages.committed。
export function serveExtension(controller: webview.WebviewController, serving: ExtensionServing): void {
  try {
    const incognito = controller.isIncognitoMode();
    const schemeHandler = new webview.WebSchemeHandler();
    schemeHandler.onRequestStart((request: webview.WebSchemeHandlerRequest, handler: webview.WebResourceHandler) => {
      try {
        start(request, handler, incognito, serving);
      } catch (error) {
        fail(handler, error as Error);
      }
      return true;
    });
    schemeHandler.onRequestStop((request: webview.WebSchemeHandlerRequest): void => {
      const url = parseExtensionUrl(request.getRequestUrl());
      const number = url === undefined ? undefined : bellNumber(url);
      if (number !== undefined) {
        serving.bells.stopped(number);
      }
    });
    controller.setWebSchemeHandler(EXTENSION_SCHEME, schemeHandler);
    attached.set(controller, schemeHandler);
  } catch (error) {
    // 没有接管时，扩展地址不会有任何内容
    logFailure('attaching the extension files', error as Error);
  }
}

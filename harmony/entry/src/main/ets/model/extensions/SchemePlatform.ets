// 注册扩展协议，并用安装目录里的文件应答请求。
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { WebNetErrorList, webview } from '@kit.ArkWeb';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { CHUNK_BYTES, logFailure } from './PackagePlatform';
import {
  contentType, EXTENSION_SCHEME, extensionPageCsp, ExtensionUrl, isServed, ModuleUrls, parseExtensionUrl,
  resourceAccess, ResourceRequest
} from './Resources';
import { sharedExtensions } from './SharedQueuePlatform';

// 与安装时读取 manifest.json 的上限一致
const MAX_MANIFEST_BYTES = 1024 * 1024;
const FORBIDDEN = 403;
const NOT_FOUND = 404;
const WRONG_METHOD = 405;
const HANDLER_INVALID = 17100021;

export interface ExtensionServing {
  context: common.UIAbilityContext;
  // 只用来显示某个扩展的页面（后台、弹窗、设置页等）的网页组件填该扩展 ID，普通标签页填空字符串
  owner: string;
  // 每个网页组件单独一个，用 createModuleUrls 创建
  modules: ModuleUrls;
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

function navigationOf(request: webview.WebSchemeHandlerRequest): '' | 'main' | 'sub' {
  const type = request.getRequestResourceType();
  if (request.isMainFrame() || type === webview.WebResourceType.MAIN_FRAME ||
    type === webview.WebResourceType.NAVIGATION_PRELOAD_MAIN_FRAME) {
    return 'main';
  }
  // object、embed 也会载入页面
  return type === webview.WebResourceType.SUB_FRAME || type === webview.WebResourceType.OBJECT ||
    type === webview.WebResourceType.NAVIGATION_PRELOAD_SUB_FRAME ? 'sub' : '';
}

function answer(status: number, mimeType: string): webview.WebSchemeHandlerResponse {
  const response = new webview.WebSchemeHandlerResponse();
  // 不设 NET_OK 请求会失败；也不要调用 setUrl（真机验证过的组合）
  response.setNetErrorCode(WebNetErrorList.NET_OK);
  response.setStatus(status);
  response.setStatusText(status === 200 ? 'OK' : 'Refused');
  response.setMimeType(mimeType);
  // 停用、删除和一次性地址都要立即生效，全部不缓存
  response.setHeaderByName('Cache-Control', 'no-store', true);
  response.setHeaderByName('X-Content-Type-Options', 'nosniff', true);
  return response;
}

function refuse(handler: webview.WebResourceHandler, status: number): void {
  handler.didReceiveResponse(answer(status, 'text/plain'));
  handler.didFinish();
}

function accept(manifest: string, path: string, toPage: boolean): webview.WebSchemeHandlerResponse {
  const mimeType = contentType(path);
  const response = answer(200, mimeType);
  const isText = mimeType.startsWith('text/') || mimeType === 'application/json' || mimeType === 'image/svg+xml';
  if (isText) {
    response.setEncoding('utf-8');
  }
  response.setHeaderByName('Content-Type', isText ? mimeType + '; charset=utf-8' : mimeType, true);
  // 与 Chrome 一样每个文件都带：HTML、SVG 和 Worker 脚本都会用到
  response.setHeaderByName('Content-Security-Policy', extensionPageCsp(manifest), true);
  if (toPage) {
    // 网页跨域 import()、fetch 需要
    response.setHeaderByName('Access-Control-Allow-Origin', '*', true);
    response.setHeaderByName('Cross-Origin-Resource-Policy', 'cross-origin', true);
  }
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

async function readManifestText(folder: string): Promise<string | undefined> {
  const file = await openPackaged(folder, 'manifest.json');
  if (file === undefined) {
    return undefined;
  }
  try {
    const size = (await fileIo.stat(file.fd)).size;
    if (size > MAX_MANIFEST_BYTES) {
      return undefined;
    }
    const bytes = new ArrayBuffer(size);
    // 没读全时按读不出来处理
    if (await fileIo.read(file.fd, bytes) !== size) {
      return undefined;
    }
    return util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(bytes));
  } finally {
    await fileIo.close(file);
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

async function serve(url: ExtensionUrl, request: ResourceRequest, incognito: boolean, serving: ExtensionServing,
  handler: webview.WebResourceHandler): Promise<void> {
  const shared = sharedExtensions(serving.context);
  // 恢复完成之前，安装目录可能是更新到一半的
  await shared.recovered();
  // 每次都读登记表，停用后马上生效
  if (!isServed(shared.store.read(), url.id, incognito)) {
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
  const prologue = url.token === '' ? '' : serving.modules.consume(url);
  if (prologue === undefined) {
    refuse(handler, FORBIDDEN);
    return;
  }
  const file = await openPackaged(folder, url.path);
  if (file === undefined) {
    refuse(handler, NOT_FOUND);
    return;
  }
  try {
    handler.didReceiveResponse(accept(manifest, url.path, access === 'page'));
    if (prologue !== '') {
      handler.didReceiveResponseBody(new util.TextEncoder().encodeInto(prologue).slice().buffer as ArrayBuffer);
    }
    await sendFile(file, handler);
    handler.didFinish();
  } finally {
    await fileIo.close(file);
  }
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

function start(request: webview.WebSchemeHandlerRequest, handler: webview.WebResourceHandler, incognito: boolean,
  serving: ExtensionServing): void {
  const url = parseExtensionUrl(request.getRequestUrl());
  if (url === undefined) {
    refuse(handler, FORBIDDEN);
    return;
  }
  if (request.getRequestMethod().toUpperCase() !== 'GET') {
    refuse(handler, WRONG_METHOD);
    return;
  }
  // 回调返回后 request 可能失效，先把要用的取出来
  const asked: ResourceRequest = {
    frameUrl: request.getFrameUrl() ?? '',
    navigation: navigationOf(request),
    owner: serving.owner
  };
  serve(url, asked, incognito, serving, handler).catch((error: Error): void => fail(handler, error));
}

// 要在 onControllerAttached 里、加载网页之前调用。
// getFrameUrl 只说明是“触发请求的框架的地址”，跳转、Worker、srcdoc 时的值未经真机验证：
// 取不到或不是 http(s)、本扩展地址时一律拒绝。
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
    controller.setWebSchemeHandler(EXTENSION_SCHEME, schemeHandler);
  } catch (error) {
    // 没有接管时，扩展地址不会有任何内容
    logFailure('attaching the extension files', error as Error);
  }
}

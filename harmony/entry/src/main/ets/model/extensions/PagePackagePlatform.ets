// 读取已安装扩展里注入网页要用的内容。moduleScripts 在 taskpool 线程里运行，其余在界面线程同步读取：
// 恢复上次的标签页时，必须在网页开始加载之前准备好，此时后台还没有启动。只在有可以运行的扩展时才会读。
import { fileIo } from '@kit.CoreFileKit';
import { InjectionSource } from './Injection';
import { defaultLocale } from './Manifest';
import { ContentScript, contentScripts } from './MatchPattern';
import { accessibleScripts } from './Resources';
import { isModuleScript, localeFolders, startData } from './ShimData';

const MAX_MANIFEST_BYTES = 1024 * 1024;
const MAX_LOCALE_BYTES = 1024 * 1024;
const MAX_SCRIPT_BYTES = 32 * 1024 * 1024;
// 一个扩展注入的全部内容，每个标签页都有一份
const MAX_INJECTED = 16 * 1024 * 1024;

export interface PagePackage {
  id: string;
  version: string;
  manifest: string;
  // 握手时交给页面脚本的内容，见 ShimData.ets
  start: string;
  sources: InjectionSource[];
  // import() 时要用一次性地址的包内路径
  modules: string[];
}

// 逐级检查，任何一级是符号链接都不打开
function readText(folder: string, path: string, limit: number): string {
  let current = folder;
  for (const part of path.split('/')) {
    if (!fileIo.lstatSync(current).isDirectory()) {
      throw new Error('Not a packaged file');
    }
    current += '/' + part;
  }
  const state = fileIo.lstatSync(current);
  if (!state.isFile() || state.size > limit) {
    throw new Error('Not a readable packaged file');
  }
  return fileIo.readTextSync(current);
}

function localeTexts(folder: string, languages: string[], manifest: string): string[] {
  const texts: string[] = [];
  for (const name of localeFolders(languages, defaultLocale(manifest))) {
    try {
      texts.push(readText(folder, '_locales/' + name + '/messages.json', MAX_LOCALE_BYTES));
    } catch {
      // 没有这种语言
    }
  }
  return texts;
}

function sourceOf(folder: string, script: ContentScript): InjectionSource {
  const source: InjectionSource = {
    script: script,
    js: script.js.map((path: string): string => readText(folder, path, MAX_SCRIPT_BYTES)),
    css: script.css.map((path: string): string => readText(folder, path, MAX_SCRIPT_BYTES))
  };
  return source;
}

export function readPageManifest(folder: string): string {
  return readText(folder, 'manifest.json', MAX_MANIFEST_BYTES);
}

// 超过总量时抛错
function sourcesOf(folder: string, manifest: string): InjectionSource[] {
  let left = MAX_INJECTED;
  return contentScripts(manifest).map((script: ContentScript): InjectionSource => {
    const source = sourceOf(folder, script);
    left -= source.js.concat(source.css).reduce((size: number, text: string): number => size + text.length, 0);
    if (left < 0) {
      throw new Error('The page scripts are too large');
    }
    return source;
  });
}

// 读不出来时抛错。缺少某个文件或总量太大时整个扩展不注入，与 Chrome 拒绝安装这种扩展的结果相同
export function readPagePackage(id: string, version: string, folder: string, languages: string[],
  modules: string[]): PagePackage {
  const manifest = readPageManifest(folder);
  const made: PagePackage = {
    id: id, version: version, manifest: manifest,
    start: startData(id, manifest, localeTexts(folder, languages, manifest), languages, modules),
    sources: sourcesOf(folder, manifest),
    modules: modules
  };
  return made;
}

function packagedFiles(folder: string, prefix: string): string[] {
  const files: string[] = [];
  for (const name of fileIo.listFileSync(folder)) {
    const state = fileIo.lstatSync(folder + '/' + name);
    if (state.isDirectory()) {
      packagedFiles(folder + '/' + name, prefix + name + '/').forEach((path: string): void => { files.push(path); });
    } else if (state.isFile()) {
      files.push(prefix + name);
    }
  }
  return files;
}

// 要检查几 MB 的脚本，只在安装和更新后做一次
export function moduleScripts(folder: string): string[] {
  return accessibleScripts(readPageManifest(folder), packagedFiles(folder, ''))
    .filter((path: string): boolean => isModuleScript(readText(folder, path, MAX_SCRIPT_BYTES)));
}

// 推荐列表的网络请求和缓存。请求和安装包下载一样用系统的 http 接口；请求不附带账号或设备信息。
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { http } from '@kit.NetworkKit';
import { logFailure } from './PackagePlatform';
import { CatalogSource, catalogFrom, parseDetail, StoreItem } from './StoreCatalog';
import { detailAddress, isStoreId, listAddress, STORE_LIST_LIMIT_BYTES } from './StoreSource';

const CACHE_NAME = 'store-catalog';
const CACHE_KEY = 'recommended';
const CONNECT_TIMEOUT_MS = 10000;
const READ_TIMEOUT_MS = 15000;

async function requestText(address: string): Promise<string | undefined> {
  const request = http.createHttp();
  try {
    const response = await request.request(address, {
      method: http.RequestMethod.GET,
      expectDataType: http.HttpDataType.STRING,
      usingCache: false,
      connectTimeout: CONNECT_TIMEOUT_MS,
      readTimeout: READ_TIMEOUT_MS,
      maxLimit: STORE_LIST_LIMIT_BYTES,
      header: { 'Accept': 'application/json' }
    });
    return response.responseCode === 200 && typeof response.result === 'string' ? response.result : undefined;
  } catch (error) {
    logFailure('loading the store list', error as Error);
    return undefined;
  } finally {
    request.destroy();
  }
}

function cacheStorage(context: common.UIAbilityContext): preferences.Preferences | undefined {
  try {
    return preferences.getPreferencesSync(context, { name: CACHE_NAME });
  } catch {
    return undefined;
  }
}

function sourceFor(context: common.UIAbilityContext): CatalogSource {
  const storage = cacheStorage(context);
  return {
    fetchPage: (page: number): Promise<string | undefined> => requestText(listAddress(page)),
    readCache: (): string => {
      try {
        const raw = storage?.getSync(CACHE_KEY, '');
        return typeof raw === 'string' ? raw : '';
      } catch {
        return '';
      }
    },
    writeCache: (text: string): void => {
      try {
        storage?.putSync(CACHE_KEY, text);
        storage?.flushSync();
      } catch {
        // 缓存写不进去不影响列表本身
      }
    }
  };
}

// 所有页的推荐列表；失败时用缓存，没有缓存用内置列表。名称已带“（微软扩展）”。
export function loadCatalog(context: common.UIAbilityContext): Promise<StoreItem[]> {
  return catalogFrom(sourceFor(context));
}

// 扩展详情；失败或 ID 不对时返回 undefined
export async function loadDetail(id: string): Promise<StoreItem | undefined> {
  if (!isStoreId(id)) {
    return undefined;
  }
  const body = await requestText(detailAddress(id));
  return body === undefined ? undefined : parseDetail(body, id);
}

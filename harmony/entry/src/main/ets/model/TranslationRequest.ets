import { http } from '@kit.NetworkKit';
import { parseTranslations } from './PageTranslation';

// Edge 浏览器内部使用的翻译接口，非公开接口，可能随时变更或停用
const ENDPOINT: string = 'https://edge.microsoft.com/translate/translatetext?from=en&to=zh-Hans&isEnterpriseClient=false';

export async function requestTranslations(texts: string[]): Promise<string[]> {
  const request = http.createHttp();
  try {
    const response = await request.request(ENDPOINT, {
      method: http.RequestMethod.POST,
      header: { 'Content-Type': 'application/json' },
      extraData: JSON.stringify(texts),
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 8000,
      readTimeout: 20000
    });
    const translated = response.responseCode === 200 && typeof response.result === 'string' ?
      parseTranslations(response.result, texts.length) : undefined;
    if (!translated) {
      throw new Error('Translation failed: ' + response.responseCode);
    }
    return translated;
  } finally {
    request.destroy();
  }
}

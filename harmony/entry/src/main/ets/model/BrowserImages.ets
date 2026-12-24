import { fileIo, fileUri } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { util, url } from '@kit.ArkTS';

export class BrowserImages {
  private readonly folder: string;

  constructor(filesDir: string) {
    this.folder = filesDir + '/browser-images';
    if (!fileIo.accessSync(this.folder)) {
      fileIo.mkdirSync(this.folder);
    }
  }

  uri(name: string): string {
    if (!name) {
      return '';
    }
    const path = this.folder + '/' + name;
    try {
      return fileIo.accessSync(path) ? fileUri.getUriFromPath(path) : '';
    } catch {
      return '';
    }
  }

  faviconName(address: string, privateMode: boolean): string {
    try {
      const site = url.URL.parseURL(address);
      const encoded = encodeURIComponent(site.origin);
      return encoded.length <= 220 ? 'icon-' + (privateMode ? 'private-' : 'normal-') + encoded + '.png' : '';
    } catch {
      return '';
    }
  }

  // 网站 UA 列表的图标：按域名存，不随历史记录清理
  hostIconName(host: string): string {
    const encoded = encodeURIComponent(host);
    return encoded.length <= 200 ? 'icon-host-' + encoded + '.png' : '';
  }

  copy(from: string, to: string): void {
    if (!this.uri(from) || !to) {
      return;
    }
    try {
      fileIo.copyFileSync(this.folder + '/' + from, this.folder + '/' + to);
    } catch {
      // The list falls back to the default icon.
    }
  }

  async write(name: string, pixels: image.PixelMap, jpeg: boolean, valid: () => boolean = () => true): Promise<void> {
    const packer = image.createImagePacker();
    const path = this.folder + '/' + name;
    const temporary = this.folder + '/pending-' + util.generateRandomUUID();
    try {
      const data = await packer.packing(pixels, { format: jpeg ? 'image/jpeg' : 'image/png', quality: 94 });
      const file = fileIo.openSync(temporary, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY);
      try {
        if (fileIo.writeSync(file.fd, data) !== data.byteLength) {
          throw new Error('Incomplete image write');
        }
      } finally {
        fileIo.closeSync(file);
      }
      if (valid()) {
        fileIo.renameSync(temporary, path);
      }
    } finally {
      this.removePath(temporary);
      await packer.release();
    }
  }

  remove(name: string): void {
    if (name) {
      this.removePath(this.folder + '/' + name);
    }
  }

  prunePreviews(keep: Set<string>): void {
    try {
      fileIo.listFileSync(this.folder).filter(name =>
        (name.startsWith('preview-') && !keep.has(name)) || name.startsWith('pending-'))
        .forEach(name => this.remove(name));
    } catch {
      // Missing thumbnails never prevent session restoration.
    }
  }

  pruneIcons(keep: Set<string>, privateMode: boolean): void {
    const prefix = privateMode ? 'icon-private-' : 'icon-normal-';
    try {
      fileIo.listFileSync(this.folder).filter(name => name.startsWith(prefix) && !keep.has(name))
        .forEach(name => this.remove(name));
    } catch {
      // Missing site icons are handled by the fallback icon.
    }
  }

  private removePath(path: string): void {
    try {
      if (fileIo.accessSync(path)) {
        fileIo.unlinkSync(path);
      }
    } catch {
      // Closing a tab remains possible if its image file is unavailable.
    }
  }
}

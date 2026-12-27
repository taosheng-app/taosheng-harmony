import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { image } from '@kit.ImageKit';
import { fileIo } from '@kit.CoreFileKit';
import { base64 } from '../official/OfficialCrypto';

/** 只读取用户在系统选择器中点选的图片。缩小、校正方向，再从像素重新编码。 */
export class FeedbackImages {
  static async pick(remaining: number): Promise<string[]> {
    if (remaining < 1) return [];
    const options = new photoAccessHelper.PhotoSelectOptions();
    options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
    options.maxSelectNumber = Math.min(3, remaining);
    const picker = new photoAccessHelper.PhotoViewPicker();
    const result = await picker.select(options);
    const uris: string[] = result.photoUris.slice(0, options.maxSelectNumber);
    const shots: string[] = [];
    for (const uri of uris) shots.push(await FeedbackImages.encode(uri));
    return shots;
  }

  private static async orient(source: image.ImageSource, pixels: image.PixelMap): Promise<void> {
    let value = '';
    try {
      value = (await source.getImageProperty(image.PropertyKey.ORIENTATION)).toLowerCase().replace(/[ _-]/g, '');
    } catch (_) {
      return;
    }
    if (['2', 'topright', '4', 'bottomleft', '5', 'lefttop', '7', 'rightbottom'].includes(value)) {
      await pixels.flip(true, false);
    }
    if (['3', 'bottomright', '4', 'bottomleft'].includes(value)) await pixels.rotate(180);
    if (['6', 'righttop', '7', 'rightbottom'].includes(value)) await pixels.rotate(90);
    if (['5', 'lefttop', '8', 'leftbottom'].includes(value)) await pixels.rotate(270);
  }

  private static async encode(uri: string): Promise<string> {
    const file = await fileIo.open(uri, fileIo.OpenMode.READ_ONLY);
    let source: image.ImageSource | undefined = undefined;
    let pixels: image.PixelMap | undefined = undefined;
    let packer: image.ImagePacker | undefined = undefined;
    try {
      source = image.createImageSource(file.fd);
      const info = await source.getImageInfo();
      const scale = Math.min(1, 1600 / Math.max(info.size.width, info.size.height));
      pixels = await source.createPixelMap({ editable: true, desiredSize: {
        width: Math.max(1, Math.floor(info.size.width * scale)), height: Math.max(1, Math.floor(info.size.height * scale))
      } });
      await FeedbackImages.orient(source, pixels);
      packer = image.createImagePacker();
      for (let q = 90; q >= 20; q -= 10) {
        const bytes = await packer.packToData(pixels, { format: 'image/jpeg', quality: q, needsPackProperties: false });
        if (bytes.byteLength <= 500000) return base64(new Uint8Array(bytes));
      }
      throw new Error('image_limit');
    } finally {
      try { await packer?.release(); } catch (_) {}
      try { await pixels?.release(); } catch (_) {}
      try { await source?.release(); } catch (_) {}
      await fileIo.close(file);
    }
  }
}

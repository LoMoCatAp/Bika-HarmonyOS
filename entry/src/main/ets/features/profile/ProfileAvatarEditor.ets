import { util } from '@kit.ArkTS';
import { fileIo } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { COLOR_CARD, COLOR_DIVIDER, COLOR_PLACEHOLDER, COLOR_TEXT_HINT, COLOR_TEXT_TITLE } from '../../common/Constants';
import { showImmersiveToast } from '../../common/ImmersiveToast';
import { GlassActionButton } from '../../components/GlassActionButton';
import { NetImage } from '../../components/NetImage';

const AVATAR_SIZE = 200;
const AVATAR_DECODE_SIZE = 800;

async function prepareAvatar(uri: string): Promise<image.PixelMap> {
  const file = await fileIo.open(uri, fileIo.OpenMode.READ_ONLY);
  let source: image.ImageSource | undefined;
  let photo: image.PixelMap | undefined;
  try {
    source = image.createImageSource(file.fd);
    const info = await source.getImageInfo();
    const factor = Math.min(1, AVATAR_DECODE_SIZE / Math.max(info.size.width, info.size.height));
    photo = await source.createPixelMap({
      editable: true,
      desiredSize: {
        width: Math.max(1, Math.round(info.size.width * factor)),
        height: Math.max(1, Math.round(info.size.height * factor))
      }
    });
    const decoded = await photo.getImageInfo();
    const side = Math.min(decoded.size.width, decoded.size.height);
    if (decoded.size.width !== decoded.size.height) {
      await photo.crop({
        x: Math.floor((decoded.size.width - side) / 2),
        y: Math.floor((decoded.size.height - side) / 2),
        size: { width: side, height: side }
      });
    }
    if (side !== AVATAR_SIZE) {
      await photo.scale(AVATAR_SIZE / side, AVATAR_SIZE / side);
    }
    return photo;
  } catch (err) {
    if (photo !== undefined) {
      await photo.release().catch((): void => {});
    }
    throw new Error('无法读取图片，请重新选择');
  } finally {
    await source?.release().catch((): void => {});
    await fileIo.close(file).catch((): void => {});
  }
}

@Component
export struct ProfileAvatarEditor {
  @Prop avatarUrl: string = '';
  @Prop canEdit: boolean = false;
  @Prop userName: string = '';
  @Prop userLevel: number = 0;
  @State preview: image.PixelMap | undefined = undefined;
  @State picking: boolean = false;
  @State saving: boolean = false;
  uploadAvatar: (avatar: string) => Promise<boolean> = async (): Promise<boolean> => false;
  private active: boolean = false;

  aboutToAppear(): void {
    this.active = true;
  }

  aboutToDisappear(): void {
    this.active = false;
    // 编码完成后由保存流程释放，避免编码期间销毁位图。
    if (!this.saving) {
      this.clearPreview();
    }
  }

  private clearPreview(): void {
    const previous = this.preview;
    this.preview = undefined;
    previous?.release().catch((): void => {});
  }

  private async pickPhoto(): Promise<void> {
    if (!this.canEdit || this.picking || this.saving) {
      return;
    }
    this.picking = true;
    try {
      const options = new photoAccessHelper.PhotoSelectOptions();
      options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
      options.maxSelectNumber = 1;
      options.isEditSupported = true;
      const result = await new photoAccessHelper.PhotoViewPicker().select(options);
      const uri = result.photoUris[0] ?? '';
      if (!this.active || !this.canEdit || uri.length === 0) {
        return;
      }
      const photo = await prepareAvatar(uri);
      if (!this.active || !this.canEdit) {
        await photo.release();
        return;
      }
      this.clearPreview();
      this.preview = photo;
    } catch (err) {
      if (this.active) {
        showImmersiveToast({ message: '无法读取图片，请重新选择', duration: 1600 });
      }
    } finally {
      this.picking = false;
    }
  }

  private async saveAvatar(): Promise<void> {
    const preview = this.preview;
    if (!this.canEdit || this.picking || this.saving || preview === undefined) {
      return;
    }
    this.saving = true;
    let packer: image.ImagePacker | undefined;
    try {
      packer = image.createImagePacker();
      const bytes = await packer.packToData(preview, { format: 'image/jpeg', quality: 92 });
      if (this.active && this.canEdit) {
        const payload = 'data:image/jpeg;base64,' + new util.Base64Helper().encodeToStringSync(new Uint8Array(bytes));
        if (await this.uploadAvatar(payload)) {
          this.clearPreview();
        }
      }
    } catch (_err) {
      if (this.active) {
        showImmersiveToast({ message: '头像保存失败，请重试', duration: 1600 });
      }
    } finally {
      await packer?.release().catch((): void => {});
      this.saving = false;
      if (!this.active) {
        this.clearPreview();
      }
    }
  }

  build() {
    Column({ space: 12 }) {
      Row({ space: 14 }) {
        Stack() {
          if (this.preview !== undefined) {
            Image(this.preview).width('100%').height('100%').objectFit(ImageFit.Cover).draggable(false)
          } else if (this.avatarUrl.length > 0) {
            ForEach([this.avatarUrl], (url: string): void => {
              NetImage({ src: url, fit: ImageFit.Cover, fillParent: true })
            }, (url: string): string => url)
          } else {
            SymbolGlyph($r('sys.symbol.person')).fontSize(24).fontColor([COLOR_TEXT_HINT])
          }
        }
        .width(60).height(60).borderRadius(30).clip(true).backgroundColor(COLOR_PLACEHOLDER)
        Column({ space: 3 }) {
          Text(this.userName || 'Bika用户')
            .width('100%').fontSize(15).fontColor(COLOR_TEXT_TITLE).fontWeight(FontWeight.Medium)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.userLevel > 0) {
            Text('LV. ' + this.userLevel).width('100%').fontSize(12).fontColor(COLOR_TEXT_HINT)
          }
        }
        .layoutWeight(1)
        GlassActionButton({
          label: this.picking ? '读取中…' : this.preview === undefined ? '更换头像' : '重新选择',
          buttonWidth: 100, buttonHeight: 40,
          actionEnabled: this.canEdit && !this.picking && !this.saving,
          onActivate: (): void => { this.pickPhoto(); }
        })
      }
      .width('100%')
      if (this.preview !== undefined) {
        Row({ space: 12 }) {
          GlassActionButton({
            label: '取消', buttonWidth: 76, buttonHeight: 40, actionEnabled: !this.saving && !this.picking,
            onActivate: (): void => this.clearPreview()
          })
          GlassActionButton({
            label: this.saving ? '保存中…' : '保存头像', buttonHeight: 40, emphasized: true,
            actionEnabled: this.canEdit && !this.saving && !this.picking,
            onActivate: (): void => { this.saveAvatar(); }
          }).layoutWeight(1)
        }
        .width('100%')
      }
    }
    .width('100%').padding(16).backgroundColor(COLOR_CARD).borderRadius(18)
    .border({ width: 1, color: COLOR_DIVIDER })
  }
}

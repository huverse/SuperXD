const mangaStorage = new LocalStorage();

@Entry(mangaStorage)
@Component
struct MangaCard {
  @LocalStorageProp('dimension') dimension: number = 3;
  @LocalStorageProp('bgHex') bgHex: string = '#EFF3F5';
  @LocalStorageProp('textHex') textHex: string = '#1F2937';
  @LocalStorageProp('subHex') subHex: string = '#475569';
  @LocalStorageProp('accentHex') accentHex: string = '#24598E';
  @LocalStorageProp('hasReading') hasReading: boolean = false;
  @LocalStorageProp('title') title: string = '';
  @LocalStorageProp('chapterName') chapterName: string = '';
  @LocalStorageProp('pageLabel') pageLabel: string = '';
  @LocalStorageProp('emptyHint') emptyHint: string = '打开 SuperXD 继续阅读';

  build() {
    Column({ space: 6 }) {
      Text('漫画续读')
        .fontSize(14)
        .fontColor(this.accentHex)
        .fontWeight(FontWeight.Medium)
        .maxLines(1)
      if (this.hasReading) {
        Text(this.title)
          .fontSize(this.dimension === 2 ? 16 : 19)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.textHex)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(this.chapterName)
          .fontColor(this.subHex)
          .fontSize(14)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.pageLabel)
          .fontSize(14)
          .fontColor(this.accentHex)
          .backgroundColor('#18' + this.accentHex.substring(1))
          .borderRadius(14)
          .padding({ top: 3, bottom: 3, left: 10, right: 10 })
          .maxLines(1)
      } else {
        Text(this.emptyHint)
          .fontSize(16)
          .fontColor(this.textHex)
          .maxLines(3)
          .layoutWeight(1)
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .height('100%')
    .padding(this.dimension === 2 ? 10 : 14)
    .backgroundColor(this.bgHex)
    .onClick(() => {
      postCardAction(this, {
        action: 'router', abilityName: 'EntryAbility', params: { shortcutId: 'nav.manga' },
      });
    })
  }
}

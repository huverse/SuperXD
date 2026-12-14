const toolboxStorage = new LocalStorage();

@Entry(toolboxStorage)
@Component
struct ToolboxCard {
  @LocalStorageProp('dimension') dimension: number = 3;
  @LocalStorageProp('bgHex') bgHex: string = '#EFF3F5';
  @LocalStorageProp('textHex') textHex: string = '#1F2937';
  @LocalStorageProp('accentHex') accentHex: string = '#24598E';

  @Builder
  shortcut(label: string, id: string) {
    Text(label)
      .fontColor(this.accentHex)
      .fontSize(14)
      .minFontSize(12)
      .maxFontSize(14)
      .maxLines(1)
      .fontWeight(FontWeight.Medium)
      .textAlign(TextAlign.Center)
      .backgroundColor('#18' + this.accentHex.substring(1))
      .borderRadius(14)
      .height('100%')
      .layoutWeight(1)
      .onClick(() => {
        postCardAction(this, {
          action: 'router', abilityName: 'EntryAbility', params: { shortcutId: id },
        });
      })
  }

  build() {
    Column({ space: 8 }) {
      Text('快捷工具')
        .fontSize(14)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.textHex)
      Row({ space: 8 }) {
        this.shortcut('取件码', 'express.identity')
        this.shortcut('扫码洗浴', 'life.zhuli.scan')
      }
      .width('100%')
      .layoutWeight(1)
      Row({ space: 8 }) {
        this.shortcut('视频解析', 'nav.video_parse')
        this.shortcut('查课表', 'nav.schedule')
      }
      .width('100%')
      .layoutWeight(1)
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .height('100%')
    .padding(this.dimension === 2 ? 10 : 14)
    .backgroundColor(this.bgHex)
  }
}

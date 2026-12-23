const animeStorage = new LocalStorage();

interface AnimeRow {
  weekday: number;
  title: string;
  time: string;
}

@Entry(animeStorage)
@Component
struct AnimeCard {
  @LocalStorageProp('dimension') dimension: number = 2;
  @LocalStorageProp('bgHex') bgHex: string = '#EFF3F5';
  @LocalStorageProp('textHex') textHex: string = '#1F2937';
  @LocalStorageProp('subHex') subHex: string = '#475569';
  @LocalStorageProp('accentHex') accentHex: string = '#24598E';
  @LocalStorageProp('hasRecent') hasRecent: boolean = false;
  @LocalStorageProp('title') title: string = '';
  @LocalStorageProp('episodeLabel') episodeLabel: string = '';
  @LocalStorageProp('progressLabel') progressLabel: string = '';
  @LocalStorageProp('rowsJson') rowsJson: string = '[]';
  @LocalStorageProp('emptyHint') emptyHint: string = '打开 SuperXD 追番';

  private rows(): Array<AnimeRow> {
    try {
      const items = JSON.parse(this.rowsJson) as Array<AnimeRow>;
      return Array.isArray(items) ? items : [];
    } catch (_) {
      return [];
    }
  }

  build() {
    Column({ space: 6 }) {
      Text(this.dimension === 2 ? '继续观看' : this.dimension === 3 ? '今日更新' : '本周追番日历')
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.accentHex)
        .maxLines(1)
      if (this.dimension === 2 && this.hasRecent) {
        Text(this.title)
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.textHex)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(this.episodeLabel)
          .fontSize(14)
          .fontColor(this.subHex)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.progressLabel)
          .fontSize(14)
          .fontColor(this.textHex)
          .backgroundColor('#18' + this.accentHex.substring(1))
          .borderRadius(14)
          .padding({ top: 3, bottom: 3, left: 10, right: 10 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      } else if (this.dimension !== 2 && this.rowsJson !== '[]') {
        List({ space: 8 }) {
          ForEach(this.rows(), (row: AnimeRow) => {
            ListItem() {
              Row({ space: 8 }) {
                if (this.dimension === 4) {
                  Text('周' + '一二三四五六日'.charAt(row.weekday - 1))
                    .fontSize(14)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(this.subHex)
                }
                Text(row.title)
                  .fontSize(15)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.textHex)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1)
                Text(row.time)
                  .fontSize(14)
                  .fontColor(this.subHex)
                  .maxLines(1)
              }
              .width('100%')
            }
          }, (row: AnimeRow, index: number) => `${index}:${JSON.stringify(row)}`)
        }
        .width('100%')
        .layoutWeight(1)
      } else {
        Text(this.emptyHint)
          .fontSize(15)
          .fontColor(this.subHex)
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
        action: 'router', abilityName: 'EntryAbility', params: { shortcutId: 'cinema.anime' },
      });
    })
  }
}

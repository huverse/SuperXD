const cardStorage = new LocalStorage();

interface CardRowItem {
  time: string;
  name: string;
  place: string;
  ongoing: boolean;
}

@Entry(cardStorage)
@Component
struct CourseCard {
  @LocalStorageProp('dimension') dimension: number = 3;
  @LocalStorageProp('dayOffset') dayOffset: number = 0;
  @LocalStorageProp('header') header: string = '今日课表';
  @LocalStorageProp('emptyHint') emptyHint: string = '打开 SuperXD 同步课表';
  @LocalStorageProp('hasCourse') hasCourse: boolean = false;
  @LocalStorageProp('primaryBadge') primaryBadge: string = '';
  @LocalStorageProp('primaryName') primaryName: string = '';
  @LocalStorageProp('primaryTime') primaryTime: string = '';
  @LocalStorageProp('primaryPlace') primaryPlace: string = '';
  @LocalStorageProp('secondaryName') secondaryName: string = '';
  @LocalStorageProp('secondaryTime') secondaryTime: string = '';
  @LocalStorageProp('secondaryPlace') secondaryPlace: string = '';
  @LocalStorageProp('hasSecondary') hasSecondary: boolean = false;
  @LocalStorageProp('rowsJson') rowsJson: string = '[]';
  @LocalStorageProp('bgHex') bgHex: string = '#141B24';
  @LocalStorageProp('textHex') textHex: string = '#F1F5F9';
  @LocalStorageProp('subHex') subHex: string = '#94A3B8';
  @LocalStorageProp('accentHex') accentHex: string = '#4C8DF6';
  @LocalStorageProp('updatedAt') updatedAt: string = '';

  private openApp(): void {
    postCardAction(this, {
      action: 'router',
      abilityName: 'EntryAbility',
      params: { route: '/today' },
    });
  }

  private requestRefresh(): void {
    postCardAction(this, {
      action: 'message',
      params: { command: 'refresh' },
    });
  }

  private parseRows(): Array<CardRowItem> {
    try {
      const parsed = JSON.parse(this.rowsJson) as Array<CardRowItem>;
      return Array.isArray(parsed) ? parsed : [];
    } catch (_) {
      return [];
    }
  }

  build() {
    Column({ space: 6 }) {
      Row() {
        Text(this.header)
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.subHex)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(this.dayOffset === 1 ? '今日' : '明日')
          .fontSize(12)
          .fontColor(this.accentHex)
          .padding(4)
          .onClick(() => {
            postCardAction(this, { action: 'message', params: { command: 'toggleDay' } });
          })
        Text('刷新')
          .fontSize(11)
          .fontColor(this.accentHex)
          .padding({ left: 6, right: 2, top: 2, bottom: 2 })
          .onClick(() => this.requestRefresh())
      }
      .width('100%')

      if (!this.hasCourse) {
        Column({ space: 4 }) {
          Text(this.emptyHint)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.textHex)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.updatedAt.length > 0) {
            Text(`更新于 ${this.updatedAt}`)
              .fontSize(11)
              .fontColor(this.subHex)
          }
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Start)
      } else if (this.dayOffset === 1) {
        List({ space: 6 }) {
          ForEach(this.parseRows(), (row: CardRowItem) => {
            ListItem() {
              Column({ space: 2 }) {
                Text(row.name)
                  .fontSize(14)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.textHex)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(row.place ? row.time + '  ' + row.place : row.time)
                  .fontSize(12)
                  .fontColor(this.subHex)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
            }
          }, (row: CardRowItem, index: number) => `${index}:${JSON.stringify(row)}`)
        }
        .width('100%')
        .layoutWeight(1)
      } else {
        Column({ space: 4 }) {
          Row({ space: 6 }) {
            if (this.primaryBadge.length > 0) {
              Text(this.primaryBadge)
                .fontSize(10)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.bgHex)
                .backgroundColor(this.accentHex)
                .borderRadius(6)
                .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            }
            Text(this.primaryTime)
              .fontSize(12)
              .fontColor(this.subHex)
              .maxLines(1)
          }
          Text(this.primaryName)
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.textHex)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.primaryPlace)
            .fontSize(12)
            .fontColor(this.subHex)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)

        if (this.hasSecondary) {
          Divider().color(this.subHex).opacity(0.26).strokeWidth(0.5)
          Row({ space: 6 }) {
            Text(this.secondaryTime)
              .fontSize(11)
              .fontColor(this.subHex)
            Text(this.secondaryName)
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.textHex)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
          }
          .width('100%')
        }

        if (this.dimension >= 4 && this.parseRows().length > 2) {
          Column({ space: 4 }) {
            ForEach(this.parseRows().slice(2, 6), (row: CardRowItem, idx: number) => {
              Row({ space: 6 }) {
                Text(row.time)
                  .fontSize(11)
                  .fontColor(this.subHex)
                Text(row.name)
                  .fontSize(12)
                  .fontColor(row.ongoing ? this.accentHex : this.textHex)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1)
                if (row.place.length > 0) {
                  Text(row.place)
                    .fontSize(11)
                    .fontColor(this.subHex)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .constraintSize({ maxWidth: 80 })
                }
              }
              .width('100%')
            }, (row: CardRowItem, idx: number) => `${idx}:${JSON.stringify(row)}`)
          }
          .width('100%')
          .margin({ top: 4 })
        }
      }
    }
    .width('100%')
    .height('100%')
    .padding(this.dimension === 2 ? 10 : 14)
    .backgroundColor(this.bgHex)
    .onClick(() => this.openApp())
  }
}

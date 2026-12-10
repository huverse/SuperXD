import common from '@ohos.app.ability.common';
import { HdsTabs, HdsTabsController, hdsMaterial } from '@kit.UIDesignKit';
import { FlutterPage } from '@ohos/flutter_ohos';
import {
  resolveTabSymbol,
  SuperXdTabBarCoordinator,
  SuperXdTabBarSnapshot,
  SuperXdTabItemSpec,
} from '../plugins/SuperXdTabBarPlugin';

let storage = LocalStorage.getShared();
const EVENT_BACK_PRESS = 'EVENT_BACK_PRESS';
const FLOATING_BAR_HOST_HEIGHT = 104;

@Entry(storage)
@Component
struct Index {
  private context = getContext(this) as common.UIAbilityContext;
  private tabsController: HdsTabsController = new HdsTabsController();
  @LocalStorageLink('viewId') viewId: string = '';

  @State tabMounted: boolean = false;
  @State tabSelected: number = 0;
  @State tabTintHex: string = '#4C8DF6';
  @State tabItems: Array<SuperXdTabItemSpec> = [];
  @State tabShift: number = 0;
  @State tabCover: number = 100000;
  @State tabVisible: boolean = false;
  @State tabInteractive: boolean = false;
  @State supportsFloatingHds: boolean = true;

  aboutToAppear(): void {
    SuperXdTabBarCoordinator.getInstance().setObserver((snapshot: SuperXdTabBarSnapshot) => {
      const selectedChanged = snapshot.selected !== this.tabSelected;
      this.tabMounted = snapshot.mounted;
      this.tabSelected = snapshot.selected;
      this.tabTintHex = snapshot.tintHex;
      this.tabItems = snapshot.items;
      this.tabShift = snapshot.shift;
      this.tabCover = snapshot.cover;
      this.tabVisible = snapshot.visible;
      this.tabInteractive = snapshot.interactive;
      this.supportsFloatingHds = snapshot.supportsFloatingHds;
      if (snapshot.mounted && selectedChanged) {
        try {
          this.tabsController.changeIndex(snapshot.selected);
        } catch (_) {
        }
      }
      if (snapshot.mounted) {
        SuperXdTabBarCoordinator.getInstance().dispatchHeight(84);
      }
    });
  }

  aboutToDisappear(): void {
    SuperXdTabBarCoordinator.getInstance().setObserver(null);
  }

  @Builder
  tabBarItemBuilder(item: SuperXdTabItemSpec, index: number) {
    Column({ space: 3 }) {
      if (item.badge > 0) {
        Badge({
          count: item.badge,
          maxCount: 99,
          position: BadgePosition.RightTop,
          style: {
            badgeSize: 16,
            badgeColor: '#E53935',
            fontSize: 10,
            color: Color.White,
          },
        }) {
          SymbolGlyph(resolveTabSymbol(this.tabSelected === index ? item.selectedSymbol : item.symbol))
            .fontSize(22)
            .fontColor([
              this.tabSelected === index
                ? this.tabTintHex
                : $r('sys.color.ohos_id_color_bottom_tab_icon_off'),
            ])
        }
      } else if (item.dot) {
        Badge({
          value: '',
          position: BadgePosition.RightTop,
          style: {
            badgeSize: 7,
            badgeColor: '#E53935',
          },
        }) {
          SymbolGlyph(resolveTabSymbol(this.tabSelected === index ? item.selectedSymbol : item.symbol))
            .fontSize(22)
            .fontColor([
              this.tabSelected === index
                ? this.tabTintHex
                : $r('sys.color.ohos_id_color_bottom_tab_icon_off'),
            ])
        }
      } else {
        SymbolGlyph(resolveTabSymbol(this.tabSelected === index ? item.selectedSymbol : item.symbol))
          .fontSize(22)
          .fontColor([
            this.tabSelected === index
              ? this.tabTintHex
              : $r('sys.color.ohos_id_color_bottom_tab_icon_off'),
          ])
      }
      Text(item.title)
        .fontSize(10)
        .fontWeight(this.tabSelected === index ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(
          this.tabSelected === index
            ? this.tabTintHex
            : $r('sys.color.ohos_id_color_bottom_tab_text_off')
        )
        .maxLines(1)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      FlutterPage({ viewId: this.viewId })
        .width('100%')
        .height('100%')

      if (this.tabMounted && this.supportsFloatingHds && this.tabItems.length > 0) {
        Column() {
          HdsTabs({ index: this.tabSelected, controller: this.tabsController }) {
            ForEach(this.tabItems, (item: SuperXdTabItemSpec, index: number) => {
              TabContent() {
                Column()
              }
              .tabBar(this.tabBarItemBuilder(item, index))
            }, (item: SuperXdTabItemSpec, index: number) => `${index}:${item.title}:${item.badge}:${item.dot}:${this.tabSelected === index}`)
          }
          .vertical(false)
          .barPosition(BarPosition.End)
          .barOverlap(true)
          .scrollable(false)
          .animationDuration(0)
          .barFloatingStyle({
            barBottomMargin: 22,
            adaptToHandedness: true,
            thermoCtrl: true,
            systemMaterialEffect: {
              materialType: hdsMaterial.MaterialType.ADAPTIVE,
              materialLevel: hdsMaterial.MaterialLevel.ADAPTIVE,
            },
          })
          .onTabBarClick((index: number) => {
            if (!this.tabVisible || !this.tabInteractive) {
              return;
            }
            this.tabSelected = index;
            SuperXdTabBarCoordinator.getInstance().dispatchSelect(index);
          })
          .width('100%')
          .height('100%')
          .translate({ x: this.tabShift })
          .enabled(this.tabVisible && this.tabInteractive)
        }
        .width(this.tabCover < 99999 ? Math.max(0, this.tabCover) : '100%')
        .height(FLOATING_BAR_HOST_HEIGHT)
        .alignItems(HorizontalAlign.Start)
        .clip(true)
        .opacity(this.tabVisible ? 1 : 0)
        .visibility(this.tabVisible ? Visibility.Visible : Visibility.None)
        .enabled(this.tabVisible && this.tabInteractive)
        .animation({ duration: 180, curve: Curve.EaseOut })
        .hitTestBehavior(this.tabVisible && this.tabInteractive ? HitTestMode.Default : HitTestMode.None)
        .onAreaChange((_oldArea: Area, newArea: Area) => {
          const h = typeof newArea.height === 'number' ? newArea.height : FLOATING_BAR_HOST_HEIGHT;
          SuperXdTabBarCoordinator.getInstance().dispatchHeight(h);
        })
      }
    }
    .width('100%')
    .height('100%')
  }

  onBackPress(): boolean {
    this.context.eventHub.emit(EVENT_BACK_PRESS);
    return true;
  }
}

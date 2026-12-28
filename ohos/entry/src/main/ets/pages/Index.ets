import { BusinessError } from '@kit.BasicServicesKit';
import { uniformTypeDescriptor } from '@kit.ArkData';
import { SuperXdDropPlugin } from '../plugins/SuperXdDropPlugin';
import common from '@ohos.app.ability.common';
import { RectShape } from '@kit.ArkUI';
import { HdsTabs, HdsTabsController, hdsMaterial } from '@kit.UIDesignKit';
import { FlutterPage } from '@ohos/flutter_ohos';
import {
  SuperXdPasteButtonCoordinator,
  SuperXdPasteButtonSnapshot,
} from '../plugins/SuperXdPasteButtonPlugin';
import {
  resolveTabSymbol,
  SuperXdTabBarCoordinator,
  SuperXdTabBarSnapshot,
  SuperXdTabItemSpec,
} from '../plugins/SuperXdTabBarPlugin';

let storage = LocalStorage.getShared();
const EVENT_BACK_PRESS = 'EVENT_BACK_PRESS';
const FLOATING_BAR_HEIGHT = 56;
const FLOATING_BAR_BOTTOM_MARGIN = 22;
// 宿主额外容纳渐隐和高光，给 Flutter 的占位只算可见栏与底边距。
const FLOATING_BAR_HOST_HEIGHT = 104;

@Entry(storage)
@Component
struct Index {
  private context = getContext(this) as common.UIAbilityContext;
  private tabsController?: HdsTabsController;
  private opacityAnimSeq: number = 0;
  @LocalStorageLink('viewId') viewId: string = '';

  @State tabMounted: boolean = false;
  @State tabSelected: number = 0;
  @State tabTintHex: string = '#4C8DF6';
  @State tabItems: Array<SuperXdTabItemSpec> = [];
  @State tabShift: number = 0;
  @State tabCover: number = 100000;
  @State tabVisible: boolean = false;
  @State tabInteractive: boolean = false;
  @State tabOpacity: number = 0;
  @State tabShown: boolean = false;
  @State supportsFloatingHds: boolean = false;

  @State pasteBtnId: string = '';
  @State pasteBtnMounted: boolean = false;
  @State pasteBtnVisible: boolean = false;
  @State pasteBtnX: number = 0;
  @State pasteBtnY: number = 0;
  @State pasteBtnWidth: number = 80;
  @State pasteBtnHeight: number = 38;
  @State pasteBtnFontSize: number = 15;
  @State pasteBtnIconSize: number = 16;
  @State pasteBtnFontColor: string = '#FF2563EB';
  @State pasteBtnBgColor: string = '#FFE3E8EE';
  @State pasteBtnFontFamily: string = 'HarmonyOS Sans';

  aboutToAppear(): void {
    SuperXdTabBarCoordinator.getInstance().setObserver((snapshot: SuperXdTabBarSnapshot) => {
      const prevItemCount = this.tabItems ? this.tabItems.length : 0;
      const itemCountChanged = prevItemCount !== snapshot.items.length;
      const selectedChanged = snapshot.selected !== this.tabSelected;
      const prevOpacity = this.tabOpacity;
      const targetOpacity = snapshot.opacity;
      const isDiscreteToggle = !snapshot.explicitOpacity &&
        ((prevOpacity === 0 && targetOpacity === 1) || (prevOpacity === 1 && targetOpacity === 0));
      this.tabMounted = snapshot.mounted;
      this.tabSelected = snapshot.selected;
      this.tabTintHex = snapshot.tintHex;
      this.tabItems = snapshot.items;
      this.tabShift = snapshot.shift;
      this.tabCover = snapshot.cover;
      this.tabVisible = snapshot.visible;
      this.tabInteractive = snapshot.interactive;
      this.supportsFloatingHds = snapshot.supportsFloatingHds;
      if (!snapshot.mounted) {
        this.opacityAnimSeq = (this.opacityAnimSeq || 0) + 1;
        this.tabOpacity = 0;
        this.tabShown = false;
      } else if (isDiscreteToggle) {
        const seq = (this.opacityAnimSeq || 0) + 1;
        this.opacityAnimSeq = seq;
        if (targetOpacity > 0) {
          this.tabShown = true;
        }
        try {
          this.getUIContext().animateTo({
            duration: 160,
            curve: Curve.EaseOut,
            onFinish: () => {
              if (seq === this.opacityAnimSeq && this.tabOpacity <= 0) {
                this.tabShown = false;
              }
            },
          }, () => {
            this.tabOpacity = targetOpacity;
          });
        } catch (_) {
          this.tabOpacity = targetOpacity;
          this.tabShown = targetOpacity > 0;
        }
      } else {
        this.opacityAnimSeq = (this.opacityAnimSeq || 0) + 1;
        this.tabOpacity = targetOpacity;
        this.tabShown = targetOpacity > 0;
      }
      if (snapshot.mounted && snapshot.supportsFloatingHds) {
        if (!this.tabsController || itemCountChanged) {
          this.tabsController = new HdsTabsController();
        } else if (selectedChanged && snapshot.selected >= 0 && snapshot.selected < snapshot.items.length) {
          try {
            this.tabsController.changeIndex(snapshot.selected);
          } catch (_) {
          }
        }
        SuperXdTabBarCoordinator.getInstance().dispatchHeight(FLOATING_BAR_HEIGHT + FLOATING_BAR_BOTTOM_MARGIN);
      }
    });
    SuperXdPasteButtonCoordinator.getInstance().setObserver((snapshot: SuperXdPasteButtonSnapshot) => {
      this.pasteBtnId = snapshot.id;
      this.pasteBtnMounted = snapshot.mounted;
      this.pasteBtnVisible = snapshot.visible;
      this.pasteBtnX = snapshot.x;
      this.pasteBtnY = snapshot.y;
      this.pasteBtnWidth = snapshot.width;
      this.pasteBtnHeight = snapshot.height;
      this.pasteBtnFontSize = snapshot.fontSize;
      this.pasteBtnIconSize = snapshot.iconSize;
      this.pasteBtnFontColor = snapshot.fontColorHex;
      this.pasteBtnBgColor = snapshot.bgColorHex;
      this.pasteBtnFontFamily = snapshot.fontFamily;
    });
  }

  aboutToDisappear(): void {
    SuperXdTabBarCoordinator.getInstance().setObserver(null);
    SuperXdPasteButtonCoordinator.getInstance().setObserver(null);
  }

  /**
   * Reads `this.tabItems[index]`, `this.tabSelected`, and `this.tabTintHex`
   * directly from `@State` so ArkUI V1 tracks state updates reactively while
   * `ForEach` keeps a stable key (never tearing down/recreating `TabContent`).
   */
  @Builder
  tabBarItemBuilder(index: number) {
    Column({ space: 3 }) {
      if (index < this.tabItems.length && this.tabItems[index].badge > 0) {
        Badge({
          count: this.tabItems[index].badge,
          maxCount: 99,
          position: BadgePosition.RightTop,
          style: {
            badgeSize: 16,
            badgeColor: '#E53935',
            fontSize: 10,
            color: Color.White,
          },
        }) {
          SymbolGlyph(
            resolveTabSymbol(
              this.tabSelected === index
                ? this.tabItems[index].selectedSymbol
                : this.tabItems[index].symbol
            )
          )
            .fontSize('22vp')
            .fontColor([
              this.tabSelected === index
                ? this.tabTintHex
                : $r('sys.color.ohos_id_color_bottom_tab_icon_off'),
            ])
        }
      } else if (index < this.tabItems.length && this.tabItems[index].dot) {
        Badge({
          value: '',
          position: BadgePosition.RightTop,
          style: {
            badgeSize: 7,
            badgeColor: this.tabItems[index].dotColorHex || '#E53935',
          },
        }) {
          SymbolGlyph(
            resolveTabSymbol(
              this.tabSelected === index
                ? this.tabItems[index].selectedSymbol
                : this.tabItems[index].symbol
            )
          )
            .fontSize('22vp')
            .fontColor([
              this.tabSelected === index
                ? this.tabTintHex
                : $r('sys.color.ohos_id_color_bottom_tab_icon_off'),
            ])
        }
      } else if (index < this.tabItems.length) {
        SymbolGlyph(
          resolveTabSymbol(
            this.tabSelected === index
              ? this.tabItems[index].selectedSymbol
              : this.tabItems[index].symbol
          )
        )
          .fontSize('22vp')
          .fontColor([
            this.tabSelected === index
              ? this.tabTintHex
              : $r('sys.color.ohos_id_color_bottom_tab_icon_off'),
          ])
      }
      Text(index < this.tabItems.length ? this.tabItems[index].title : '')
        .fontSize(11)
        .maxFontScale(1.3)
        .fontWeight(this.tabSelected === index ? 600 : 400)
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

  @Builder
  floatingHdsTabs(isFiveOrMore: boolean) {
    HdsTabs({ index: this.tabSelected, controller: this.tabsController }) {
      ForEach(this.tabItems, (tabItem: SuperXdTabItemSpec, index: number) => {
        TabContent() {
          Column()
        }
        .tabBar(this.tabBarItemBuilder(index))
      }, (item: SuperXdTabItemSpec, index: number) => `${index}:${item.symbol}`)
    }
    .vertical(false)
    .barPosition(BarPosition.End)
    .barOverlap(true)
    .barHeight(FLOATING_BAR_HEIGHT)
    .scrollable(false)
    .animationDuration(0)
    .barFloatingStyle({
      barWidth: isFiveOrMore
        ? { smallWidth: 344, mediumWidth: 368, largeWidth: 396 }
        : { smallWidth: 320, mediumWidth: 344, largeWidth: 376 },
      barBottomMargin: FLOATING_BAR_BOTTOM_MARGIN,
      gradientMask: { maskHeight: 92 },
      adaptToHandedness: true,
      thermoCtrl: true,
      systemMaterialEffect: {
        materialType: hdsMaterial.MaterialType.ADAPTIVE,
        materialLevel: hdsMaterial.MaterialLevel.ADAPTIVE,
      },
    })
    .onTabBarClick((index: number) => {
      if (!this.tabVisible || this.tabOpacity < 0.5 || !this.tabInteractive) {
        return;
      }
      this.tabSelected = index;
      SuperXdTabBarCoordinator.getInstance().dispatchSelect(index);
    })
    .width('100%')
    .height('100%')
    .translate({ x: this.tabShift })
    .enabled(this.tabVisible && this.tabOpacity >= 0.5 && this.tabInteractive)
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      FlutterPage({ viewId: this.viewId })
        .width('100%')
        .height('100%')

      if (this.tabMounted && this.supportsFloatingHds && this.tabItems.length > 0) {
        // Keep constant full layout width (`100%`) on both the host container and
        // `HdsTabs` so push/pop transitions clip purely on the GPU via `clipShape`
        // without re-measuring or squeezing tab items, and omit implicit `.animation`
        // so geometry tracks Flutter's PageRoute spring 1:1 with zero secondary lag.
        // Separate 4-tab vs 5-tab branches so ArkUI cleanly instantiates `HdsTabs`
        // with a fresh `HdsTabsController`, exact `index`, and exact `barWidth`.
        Column() {
          if (this.tabItems.length >= 5) {
            this.floatingHdsTabs(true)
          } else {
            this.floatingHdsTabs(false)
          }
        }
        .width('100%')
        .height(FLOATING_BAR_HOST_HEIGHT)
        .alignItems(HorizontalAlign.Start)
        .clipShape(
          this.tabCover < 99999
            ? new RectShape({ width: Math.max(0, this.tabCover), height: FLOATING_BAR_HOST_HEIGHT })
            : new RectShape({ width: '100%', height: '100%' })
        )
        .opacity(this.tabOpacity)
        .visibility(this.tabShown ? Visibility.Visible : Visibility.Hidden)
        .enabled(this.tabVisible && this.tabOpacity >= 0.5 && this.tabInteractive)
        .hitTestBehavior(this.tabVisible && this.tabOpacity >= 0.5 && this.tabInteractive ? HitTestMode.Default : HitTestMode.None)
      }

      if (this.pasteBtnMounted && this.pasteBtnVisible) {
        PasteButton({
          icon: PasteIconStyle.LINES,
          text: PasteDescription.PASTE,
          buttonType: ButtonType.Capsule,
        })
          .position({ x: this.pasteBtnX, y: this.pasteBtnY })
          .width(this.pasteBtnWidth)
          .height(this.pasteBtnHeight)
          .fontSize(`${this.pasteBtnFontSize}vp`)
          .fontWeight(FontWeight.Medium)
          .fontFamily(this.pasteBtnFontFamily)
          .iconSize(`${this.pasteBtnIconSize}vp`)
          .textIconSpace(6)
          .fontColor(this.pasteBtnFontColor)
          .iconColor(this.pasteBtnFontColor)
          .backgroundColor(this.pasteBtnBgColor)
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .onClick((_event: ClickEvent, result: PasteButtonOnClickResult, error?: BusinessError<void>) => {
            SuperXdPasteButtonCoordinator.getInstance().handlePasteClick(
              this.pasteBtnId,
              result === PasteButtonOnClickResult.SUCCESS,
              error?.code
            );
          })
      }
    }
    .width('100%')
    .height('100%')
    .allowDrop([
      uniformTypeDescriptor.UniformDataType.PLAIN_TEXT,
      uniformTypeDescriptor.UniformDataType.HYPERLINK,
      uniformTypeDescriptor.UniformDataType.FILE_URI,
      uniformTypeDescriptor.UniformDataType.FILE,
      uniformTypeDescriptor.UniformDataType.IMAGE,
      uniformTypeDescriptor.UniformDataType.PDF,
    ])
    .onDrop((event: DragEvent) => SuperXdDropPlugin.handleDropEvent(this.context, event))
  }

  onBackPress(): boolean {
    this.context.eventHub.emit(EVENT_BACK_PRESS);
    return true;
  }
}

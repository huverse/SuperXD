import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/display_orientation.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_glass_surface.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_pin_lock.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';

import 'text_fit_support.dart';
import 'toolbox_test_support.dart';

class _Pins extends Fake implements MangaWorkspacePort {
  final attempts = <String>[];
  final accepted = <String>[];
  Completer<bool>? pending;

  @override
  Future<bool> verifyMangaPin(String pin) {
    attempts.add(pin);
    return pending?.future ?? Future.value(pin == '6789');
  }
}

class _Display extends Fake implements DisplayOrientationPort {
  final ready = Completer<void>();
  final owners = <Object>{};

  @override
  Future<void> setPrivacyCaptureSuppressed(Object owner, bool suppressed) async {
    if (suppressed) {
      owners.add(owner);
      await ready.future;
    } else {
      owners.remove(owner);
    }
  }
}

Future<_Pins> _open(WidgetTester tester, Size size, {bool dark = false, _Display? display}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  final pins = _Pins();
  final service = MangaService(workspace: pins, publisher: FakePublisher());
  addTearDown(service.dispose);
  await tester.pumpWidget(MaterialApp(
    theme: campusTheme(palette: dark ? CampusPalette.darkValues.first : CampusPalette.values.first),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(1.3)),
      child: child!,
    ),
    home: MangaPinLockView(
      service: service,
      display: display ?? (_Display()..ready.complete()),
      onBack: () {},
      onAccepted: pins.accepted.add,
    ),
  ));
  if (display == null) await tester.pumpAndSettle();
  return pins;
}

Finder _button(String label) => find.ancestor(of: find.text(label), matching: find.bySubtype<ButtonStyleButton>());
Finder _lock() => find.byWidgetPredicate((w) => w is CampusIcon && w.icon == CampusIcons.lock);

void main() {
  for (final (size, diameter, dark) in const [
    (Size(360, 730), 72.0, false),
    (Size(360, 656), 72.0, true),
    (Size(360, 536), 64.0, false),
    (Size(720, 320), 48.0, true),
    (Size(320, 460), 48.0, false),
  ]) {
    testWidgets('密码锁 $size 1.3 倍圆键、独立解锁和报错位置', (tester) async {
      final pins = await _open(tester, size, dark: dark);
      expect(find.byType(CampusOverlayGlass), findsNothing);
      expect(_lock(), diameter == 72 ? findsOneWidget : findsNothing);
      final screen = Offset.zero & size;
      final dots = find.byWidgetPredicate((w) => w is SizedBox && w.width == 12 && w.height == 12);
      expect(dots, findsNWidgets(6));
      for (var i = 1; i < 6; i++) {
        expect(tester.getRect(dots.at(i)).left - tester.getRect(dots.at(i - 1)).right, 16);
      }
      final action = tester.getRect(_button('解锁'));
      expect(action.height, greaterThanOrEqualTo(kMinInteractiveDimension));
      if (size.width >= 360) expect(action.width, 264);
      expect(screen.intersect(action), action);
      for (var number = 0; number <= 9; number++) {
        final key = _button('$number');
        final rect = tester.getRect(key);
        expect(rect.size, Size.square(diameter));
        expect(screen.intersect(rect), rect);
        expect(key.hitTestable(), findsOneWidget);
        final style = tester.widget<TextButton>(key).style!;
        expect(style.shape!.resolve({}), isA<CircleBorder>());
      }
      final first = tester.getRect(_button('1'));
      final second = tester.getRect(_button('2'));
      final fourth = tester.getRect(_button('4'));
      final zero = tester.getRect(_button('0'));
      expect(fourth.top - first.bottom, diameter == 72 ? 12 : 8);
      expect(second.left - first.right, size.width >= 360 ? 24 : 12);
      expect(zero.center.dx, second.center.dx);
      final backspace = tester.getRect(find.byTooltip('退格'));
      expect(backspace.size, Size.square(diameter));
      expect(backspace.left, greaterThan(zero.right));
      expect(backspace.top, zero.top);
      if (diameter == 48) {
        expect(action.right, lessThan(first.left));
      } else {
        expect(action.top - zero.bottom, 16);
      }
      expect(scanTexts(tester), isEmpty);
      for (final digit in '1234'.split('')) {
        await tester.tap(_button(digit));
        await tester.pump();
      }
      expect(pins.attempts, isEmpty);
      await tester.tap(_button('解锁'));
      await tester.pumpAndSettle();
      expect(find.text('密码错误，请重试'), findsOneWidget);
      expect(scanTexts(tester), isEmpty);
      expect(tester.getRect(_button('1')), first);
      expect(tester.getRect(_button('解锁')), action);
      expect(pins.attempts, ['1234']);
      expect(pins.accepted, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('窗口保护就绪前拒绝输入，主键盘与小键盘共用长度、退格和手动确认规则', (tester) async {
    final feedback = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') feedback.add(call.arguments as String);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));

    final display = _Display();
    final pins = await _open(tester, const Size(720, 320), display: display);
    expect(find.text('解锁'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit9);
    display.ready.complete();
    await tester.pumpAndSettle();

    for (final key in [
      LogicalKeyboardKey.digit0, LogicalKeyboardKey.digit1, LogicalKeyboardKey.digit2,
      LogicalKeyboardKey.digit3, LogicalKeyboardKey.digit4, LogicalKeyboardKey.digit5,
      LogicalKeyboardKey.digit6, LogicalKeyboardKey.enter,
    ]) {
      await tester.sendKeyEvent(key);
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(pins.attempts, ['012345']);
    expect(feedback, [...List.filled(6, 'HapticFeedbackType.selectionClick'), 'HapticFeedbackType.heavyImpact']);

    for (final key in [
      LogicalKeyboardKey.numpad6, LogicalKeyboardKey.numpad7, LogicalKeyboardKey.numpad8,
      LogicalKeyboardKey.numpad0, LogicalKeyboardKey.backspace, LogicalKeyboardKey.numpadEnter,
      LogicalKeyboardKey.numpad9,
    ]) {
      await tester.sendKeyEvent(key);
      await tester.pump();
    }
    expect(pins.attempts, hasLength(1));
    pins.pending = Completer<bool>();
    for (final key in [LogicalKeyboardKey.numpadEnter, LogicalKeyboardKey.backspace, LogicalKeyboardKey.enter]) {
      await tester.sendKeyEvent(key);
      await tester.pump();
    }
    expect(pins.attempts, ['012345', '6789']);
    expect(pins.accepted, isEmpty);
    pins.pending!.complete(true);
    await tester.pump();
    await tester.pump();
    expect(pins.accepted, ['6789']);
    expect(feedback.skip(7), [...List.filled(6, 'HapticFeedbackType.selectionClick'), 'HapticFeedbackType.lightImpact']);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(display.owners, isEmpty);
  });
}

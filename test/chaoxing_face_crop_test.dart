import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:image_picker/image_picker.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/page/image_copy_pick.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_face_crop.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_image_pick.dart';

ui.Image _fixture() {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawColor(const Color(0xff2244ee), BlendMode.src);
  canvas.drawRect(const Rect.fromLTWH(0, 0, 60, 160), Paint()..color = const Color(0xffee4422));
  final picture = recorder.endRecording();
  final photo = picture.toImageSync(120, 160);
  picture.dispose();
  return photo;
}

void main() {
  testWidgets('裁剪输出 JPEG 固定 3:4，左右翻转和逆时针旋转对应像素位置正确', (tester) async {
    final photo = _fixture();
    addTearDown(photo.dispose);
    const crop = FaceCrop();
    final views = [crop, crop.flip(), crop.rotate(), crop.move(photo, Offset.zero, const Offset(20, 0), 2)];
    final results = await tester.runAsync(() async => [
      for (final current in views) image.decodeJpg(await current.jpeg(photo))!,
    ]);
    for (final result in results!) {
      expect(result.width * 4, result.height * 3);
    }
    bool red(int index, double x, double y) {
      final result = results[index];
      final pixel = result.getPixel((x * result.width).floor(), (y * result.height).floor());
      return pixel.r > pixel.b;
    }
    expect(red(0, .2, .2), isTrue);
    expect(red(0, .8, .2), isFalse);
    expect(red(1, .2, .2), isFalse);
    expect(red(1, .8, .2), isTrue);
    expect(red(2, .2, .2), isFalse);
    expect(red(2, .2, .8), isTrue);
    expect(red(3, .8, .2), isTrue);
    expect(results.last.width, 60);
  });

  test('鸿蒙相机缓存仅匹配新建的拍摄文件，保留同名目录、链接和既有照片', () async {
    final dir = await Directory.systemTemp.createTemp('ohos-camera-');
    addTearDown(() => dir.delete(recursive: true));
    final old = await File('${dir.path}/IMG_20261212_164510.jpg').create();
    final before = await ohosCaptureFiles(dir);
    final camera = await File('${dir.path}/IMG_20261213_164510.jpg').create();
    await Link('${dir.path}/IMG_20261213_164511.jpg').create(old.path);
    await Directory('${dir.path}/IMG_20261213_164512.jpg').create();
    await File('${camera.path}.bak').create();
    expect((await ohosCaptureFiles(dir)).difference(before), {camera.path});
  });

  testWidgets('鸿蒙图片解码失败也会清理本次选择的副本', (tester) async {
    debugCampusOsOverride = CampusOs.ohos;
    addTearDown(() => debugCampusOsOverride = null);
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    final context = tester.element(find.byType(SizedBox).first);
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('face-crop-');
      try {
        final photo = await File('${dir.path}/broken.jpg').writeAsBytes([1, 2, 3]);
        await expectLater(pickChaoxingFacePhoto(context, ({required source, required maxSide, required quality}) async {
          return (path: photo.path, discard: () async { await photo.delete(); });
        }, source: ImageSource.gallery), throwsA(isA<Exception>()));
        expect(await dir.list().isEmpty, isTrue);
      } finally {
        await dir.delete(recursive: true);
      }
    });
  });

  testWidgets('裁剪页窄屏大字能操作，调整重置后取消不返回照片', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    Object? result = false;
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(1.5)), child: child!),
      home: Builder(builder: (context) => TextButton(onPressed: () async {
        final photo = _fixture();
        result = await Navigator.of(context).push(MaterialPageRoute(builder: (_) => FaceCropPage(photo: photo)));
      }, child: const Text('裁剪'))),
    ));
    await tester.tap(find.text('裁剪'));
    await tester.pumpAndSettle();
    for (final label in ['旋转', '翻转', '重置']) {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    expect(find.text('使用照片'), findsOneWidget);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(result, isNull);
    expect(tester.takeException(), isNull);
  });
}

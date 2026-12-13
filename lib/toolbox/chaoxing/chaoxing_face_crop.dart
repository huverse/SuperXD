import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as image;

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';

// [人工决策-2026-12-13 17:12:19] 鸿蒙相册与拍摄共用固定 3:4 取景框，支持拖动、缩放、旋转、翻转、重置，确认后才返回 JPEG。
// 预览和导出共用同一绘制函数。坐标按裁剪框宽度归一化，窗口变宽或变矮不会移动选区。
@immutable
class FaceCrop {
  const FaceCrop({this.turns = 0, this.flipped = false, this.zoom = 1, this.shift = Offset.zero});

  final int turns;
  final bool flipped;
  final double zoom;
  final Offset shift;

  Size _oriented(ui.Image photo) => turns.isOdd
      ? Size(photo.height.toDouble(), photo.width.toDouble())
      : Size(photo.width.toDouble(), photo.height.toDouble());

  double _scale(Size size) => math.max(1 / size.width, 4 / (3 * size.height)) * zoom;

  FaceCrop move(ui.Image photo, Offset start, Offset current, double factor) {
    final size = _oriented(photo);
    final next = (zoom * factor).clamp(1.0, 8.0);
    final offset = current - (start - shift) * (next / zoom);
    final scale = _scale(size) * next / zoom;
    final dx = math.max(0.0, (size.width * scale - 1) / 2);
    final dy = math.max(0.0, (size.height * scale - 4 / 3) / 2);
    return FaceCrop(turns: turns, flipped: flipped, zoom: next, shift: Offset(offset.dx.clamp(-dx, dx), offset.dy.clamp(-dy, dy)));
  }

  FaceCrop rotate() => FaceCrop(turns: (turns + (flipped ? 1 : 3)) % 4, flipped: flipped);
  FaceCrop flip() => FaceCrop(turns: turns, flipped: !flipped, zoom: zoom, shift: Offset(-shift.dx, shift.dy));

  void draw(Canvas canvas, ui.Image photo, Rect frame) {
    final scale = frame.width * _scale(_oriented(photo));
    final center = frame.center + shift * frame.width;
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.scale(flipped ? -scale : scale, scale);
    canvas.rotate(turns * math.pi / 2);
    canvas.drawImage(photo, Offset(-photo.width / 2, -photo.height / 2), Paint()..filterQuality = FilterQuality.medium);
    canvas.restore();
  }

  Future<Uint8List> jpeg(ui.Image photo) async {
    final unit = (1 / _scale(_oriented(photo)) / 3).floor().clamp(1, 480);
    final width = unit * 3, height = unit * 4;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)..drawColor(Colors.white, BlendMode.src);
    draw(canvas, photo, Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()));
    final picture = recorder.endRecording();
    try {
      final cropped = await picture.toImage(width, height);
      try {
        final pixels = await cropped.toByteData(format: ui.ImageByteFormat.rawRgba);
        if (pixels == null) throw const FormatException('无法读取照片像素');
        return await compute(_encode, (width, height, pixels));
      } finally {
        cropped.dispose();
      }
    } finally {
      picture.dispose();
    }
  }

  static Uint8List _encode((int, int, ByteData) input) {
    final (width, height, pixels) = input;
    final photo = image.Image.fromBytes(width: width, height: height, bytes: pixels.buffer, bytesOffset: pixels.offsetInBytes, numChannels: 4);
    return image.encodeJpg(photo, quality: 92);
  }
}

class FaceCropPage extends StatefulWidget {
  const FaceCropPage({super.key, required this.photo});
  final ui.Image photo;

  @override
  State<FaceCropPage> createState() => _FaceCropPageState();
}

class _FaceCropPageState extends State<FaceCropPage> {
  FaceCrop _crop = const FaceCrop();
  FaceCrop _start = const FaceCrop();
  Offset _focus = Offset.zero;
  bool _busy = false;

  @override
  void dispose() {
    widget.photo.dispose();
    super.dispose();
  }

  Future<void> _confirm() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final result = await _crop.jpeg(widget.photo);
      if (mounted && ModalRoute.of(context)?.isCurrent == true) Navigator.pop(context, result);
    } catch (error, stack) {
      campusLog('[Chaoxing] action=crop errorType=${error.runtimeType}\n$stack');
      if (mounted) {
        setState(() => _busy = false);
        showCampusToast(context, '照片处理失败，请重试');
      }
    }
  }

  Widget _viewport(BuildContext context, BoxConstraints constraints) {
    final size = constraints.biggest;
    final width = math.min(size.width, size.height * 3 / 4) * .82;
    final frame = Rect.fromCenter(center: size.center(Offset.zero), width: width, height: width * 4 / 3);
    Offset relative(Offset p) => (p - frame.center) / width;
    return Semantics(
      label: '拖动调整位置，双指缩放',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onScaleStart: (d) {
          _start = _crop;
          _focus = relative(d.localFocalPoint);
        },
        onScaleUpdate: (d) {
          if (!_busy && width > 0) setState(() => _crop = _start.move(widget.photo, _focus, relative(d.localFocalPoint), d.scale));
        },
        child: RepaintBoundary(child: CustomPaint(size: size, painter: _FacePainter(widget.photo, _crop, frame))),
      ),
    );
  }

  Widget _tool(String text, IconData icon, FaceCrop Function() apply) => FilledButton.tonalIcon(
    onPressed: _busy ? null : () => setState(() => _crop = apply()),
    icon: CampusIcon(icon),
    label: Text(text),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      leading: IconButton(tooltip: '返回', onPressed: () => Navigator.pop(context), icon: const CampusIcon(CampusIcons.back)),
      title: const Text('调整人脸照片'),
      actions: const [Padding(padding: EdgeInsets.only(right: CampusGap.large), child: Text('3 ∶ 4'))],
    ),
    body: SafeArea(
      top: false,
      child: Column(children: [
        Expanded(child: LayoutBuilder(builder: _viewport)),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: CampusGap.medium),
          child: Wrap(
            alignment: WrapAlignment.center,
            spacing: CampusGap.small,
            runSpacing: CampusGap.tight,
            children: [
              _tool('旋转', CampusIcons.restore, _crop.rotate),
              _tool('翻转', CampusIcons.swapDevice, _crop.flip),
              _tool('重置', CampusIcons.undo, () => const FaceCrop()),
            ],
          ),
        ),
        CampusToastAnchor(child: Padding(
          padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
          child: SizedBox(width: double.infinity, child: FilledButton(
            onPressed: _busy ? null : _confirm,
            child: CampusBusyContent(busy: _busy, label: '使用照片', busyLabel: '处理中', icon: const CampusIcon(CampusIcons.check)),
          )),
        )),
      ]),
    ),
  );
}

class _FacePainter extends CustomPainter {
  const _FacePainter(this.photo, this.crop, this.frame);
  final ui.Image photo;
  final FaceCrop crop;
  final Rect frame;

  @override
  void paint(Canvas canvas, Size size) {
    if (frame.isEmpty) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    crop.draw(canvas, photo, frame);
    final mask = Path()..fillType = PathFillType.evenOdd..addRect(Offset.zero & size)..addRect(frame);
    canvas.drawPath(mask, Paint()..color = const Color(0x99050E17));
    final grid = Paint()..color = Colors.white54;
    for (final p in [1 / 3, 2 / 3]) {
      canvas.drawLine(frame.topLeft + Offset(frame.width * p, 0), frame.bottomLeft + Offset(frame.width * p, 0), grid);
      canvas.drawLine(frame.topLeft + Offset(0, frame.height * p), frame.topRight + Offset(0, frame.height * p), grid);
    }
    canvas.drawRect(frame, Paint()..style = PaintingStyle.stroke..strokeWidth = 2..color = Colors.white);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_FacePainter oldDelegate) => photo != oldDelegate.photo || crop != oldDelegate.crop || frame != oldDelegate.frame;
}

import 'dart:math';
import 'dart:typed_data';

import 'package:image/image.dart' as picture;

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_client.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_crypto.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_http.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_models.dart';

const chaoxingCloudTokenUri = 'https://pan-yz.chaoxing.com/api/token/uservalid';
const chaoxingCloudUploadUri = 'https://pan-yz.chaoxing.com/upload?_from=mobilelearn&_token=';

// 按文件魔数只调 JPEG/PNG/WebP/BMP 四种手机照片与验证码用到的解码器（不调通配的 decodeImage，否则 PSD/TIFF/EXR/TGA/PVR 等全量编解码器无法被 AOT 树摇剔除）；坏文件一律当成读不出来。
picture.Image? decodeChaoxingPhoto(List<int> bytes) {
  if (bytes.length < 8) return null;
  try {
    final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    if (data[0] == 0xFF && data[1] == 0xD8 && data[2] == 0xFF) {
      return picture.decodeJpg(data);
    }
    if (data[0] == 0x89 && data[1] == 0x50 && data[2] == 0x4E && data[3] == 0x47) {
      return picture.decodePng(data);
    }
    if (data.length >= 12 &&
        data[0] == 0x52 && data[1] == 0x49 && data[2] == 0x46 && data[3] == 0x46 &&
        data[8] == 0x57 && data[9] == 0x45 && data[10] == 0x42 && data[11] == 0x50) {
      return picture.decodeWebP(data);
    }
    if (data[0] == 0x42 && data[1] == 0x4D) {
      return picture.decodeBmp(data);
    }
    return null;
  } catch (error, stack) {
    campusLog('[Chaoxing] action=decode_photo errorType=${error.runtimeType}\n$stack');
    return null;
  }
}

picture.Image _readPhoto(List<int> bytes) {
  final source = decodeChaoxingPhoto(bytes);
  if (source == null || source.width < 16 || source.height < 16) {
    throw const ChaoxingFailure(ChaoxingFailureCode.invalidInput, chaoxingPhotoUnreadableMessage);
  }
  return source;
}

// [人工决策-2026-12-24 17:20:00] 普通拍照签到保留用户选取的整幅画面，只按原方向转成云盘要求的 JPEG。
Uint8List chaoxingPrepareSignPhoto(List<int> bytes) {
  final source = _readPhoto(bytes);
  final photo = source.exif.imageIfd.hasOrientation ? picture.bakeOrientation(source) : source;
  photo.exif = picture.ExifData();
  return picture.encodeJpg(photo, quality: 92);
}

// 只用于用户主动选择的「重处理默认照片」。
Uint8List chaoxingStylizePhoto(List<int> bytes, {Random? random}) {
  final source = _readPhoto(bytes);
  final dice = random ?? Random();
  final cropRatio = 0.90 + dice.nextDouble() * 0.09;
  final cropWidth = max(1, (source.width * cropRatio).round());
  final cropHeight = max(1, (source.height * cropRatio).round());
  final cropped = picture.copyCrop(
    source,
    x: dice.nextInt(source.width - cropWidth + 1),
    y: dice.nextInt(source.height - cropHeight + 1),
    width: cropWidth,
    height: cropHeight,
  );
  final degrees = dice.nextDouble() * 10 - 5;
  final rotated = picture.copyRotate(cropped, angle: degrees, interpolation: picture.Interpolation.linear);
  final radians = degrees.abs() * pi / 180;
  final heightRatio = cropHeight / cropWidth;
  // 旋转后能容下的最大同比例矩形：两条边分别不许超出。
  final safeWidth = min(
    cropWidth / (cos(radians) + sin(radians) * heightRatio),
    cropHeight / (sin(radians) + cos(radians) * heightRatio),
  ).clamp(1, cropWidth.toDouble());
  final safeHeight = (safeWidth * heightRatio).clamp(1, cropHeight.toDouble());
  final result = picture.copyCrop(
    rotated,
    x: max(0, ((rotated.width - safeWidth) / 2).round()),
    y: max(0, ((rotated.height - safeHeight) / 2).round()),
    width: safeWidth.round(),
    height: safeHeight.round(),
  );
  return picture.encodeJpg(result, quality: 90);
}

// 拍照签到先把照片传到学习通云盘，拿 objectId 再提交。
Future<String> chaoxingUploadPhoto(ChaoxingClient client, {required List<int> bytes}) async {
  if (bytes.isEmpty) {
    throw const ChaoxingFailure(ChaoxingFailureCode.invalidInput, chaoxingPhotoUnreadableMessage);
  }
  final token = await chaoxingCloudToken(client);
  final response = await client.http.postMultipart(
    Uri.parse('$chaoxingCloudUploadUri$token'),
    fields: {'puid': '${client.account!.puid}'},
    filename: '${chaoxingMd5('${bytes.length}-${DateTime.now().microsecondsSinceEpoch}')}.jpg',
    bytes: bytes,
    contentType: 'image/jpeg',
    timeout: const Duration(seconds: 25),
  );
  final objectId = chaoxingString(chaoxingJson(response.body)['objectId']);
  if (objectId.isEmpty) {
    throw const ChaoxingFailure(ChaoxingFailureCode.server, '照片上传失败，请重试');
  }
  return objectId;
}

Future<String> chaoxingCloudToken(ChaoxingClient client) async {
  final response = await client.http.get(Uri.parse(chaoxingCloudTokenUri));
  final token = chaoxingString(chaoxingJson(response.body)['_token']);
  if (token.isEmpty) {
    throw const ChaoxingFailure(ChaoxingFailureCode.server, '云盘凭证获取失败，请重试');
  }
  return token;
}

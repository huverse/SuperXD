import 'package:flutter_secure_storage/flutter_secure_storage.dart';

// 超星 OA 请假工具的登录 Cookie 与可选记住的手机号只进系统安全存储，
// 独立命名空间 superxd_leave（已排除出安卓/iOS/鸿蒙云备份与设备迁移）。
abstract interface class LeaveVault {
  Future<String?> readCookies();
  Future<void> writeCookies(String cookies);
  Future<String?> readPhone();
  Future<void> writePhone(String phone);
  Future<void> deleteAll();
}

class SecureLeaveVault implements LeaveVault {
  SecureLeaveVault()
    : _storage = const FlutterSecureStorage(
        aOptions: AndroidOptions(storageNamespace: 'superxd_leave', resetOnError: false),
        iOptions: IOSOptions(accountName: 'superxd_leave', accessibility: KeychainAccessibility.first_unlock_this_device),
      );

  final FlutterSecureStorage _storage;
  static const _cookiesKey = 'oa_cookies';
  static const _phoneKey = 'oa_phone';

  @override
  Future<String?> readCookies() => _storage.read(key: _cookiesKey);

  @override
  Future<void> writeCookies(String cookies) => _storage.write(key: _cookiesKey, value: cookies);

  @override
  Future<String?> readPhone() => _storage.read(key: _phoneKey);

  @override
  Future<void> writePhone(String phone) => _storage.write(key: _phoneKey, value: phone);

  @override
  Future<void> deleteAll() => _storage.deleteAll();
}

class MemoryLeaveVault implements LeaveVault {
  String? cookies;
  String? phone;

  @override
  Future<String?> readCookies() async => cookies;

  @override
  Future<void> writeCookies(String value) async {
    cookies = value;
  }

  @override
  Future<String?> readPhone() async => phone;

  @override
  Future<void> writePhone(String value) async {
    phone = value;
  }

  @override
  Future<void> deleteAll() async {
    cookies = null;
    phone = null;
  }
}

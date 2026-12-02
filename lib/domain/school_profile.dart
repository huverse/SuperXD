// 学校配置只含数据；账号身份仍由来源与教务确认的学号决定。
class SchoolProfile {
  const SchoolProfile({required this.id, required this.name, required this.adapterId, required this.origin, this.aliases = const [], this.options = const {}});
  final String id;
  final String name;
  final List<String> aliases;
  final String adapterId;
  final String origin;
  final Map<String, Object?> options;

  SchoolProfile withOrigin(String origin) => SchoolProfile(id: id, name: name, adapterId: adapterId, origin: origin, aliases: aliases, options: options);
}

class AccountAdapterBinding {
  const AccountAdapterBinding({required this.schoolId, required this.adapterId, required this.adapterVersion});
  final String schoolId;
  final String adapterId;
  final String adapterVersion;
}

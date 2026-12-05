import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/edu_adapter.dart';
import 'package:superxd/domain/schedule_store.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/edu/builtin_schools.dart';
import 'package:superxd/edu/kingo_adapter.dart';
import 'package:superxd/edu/script_adapter.dart';

typedef EduAdapterFactory = EduAdapter Function(SchoolProfile school);

class EduAdapters {
  const EduAdapters({
    this.schools = const [builtinKingoSchool],
    this.knownSchools = const [],
    this.factories = const {},
  });
  final List<SchoolProfile> schools;
  final List<SchoolProfile> knownSchools;
  final Map<String, EduAdapterFactory> factories;


  EduAdapter create({String? source, String? schoolId, AccountAdapterBinding? binding}) {
    final school = binding == null
        ? schools.where((value) => value.id == (schoolId ?? builtinKingoSchool.id)).firstOrNull ?? (schoolId == null ? builtinKingoSchool : null)
        : schools.where((value) => value.id == binding.schoolId && value.adapterId == binding.adapterId).firstOrNull;
    final selected = school?.withOrigin(source ?? school.origin);
    if (selected != null) {
      final custom = factories[selected.adapterId];
      final adapter = custom?.call(selected) ?? (selected.adapterId == 'builtin.kingo' ? KingoAdapter(school: selected) : null);
      if (adapter != null) {
        if (binding == null || binding.adapterVersion == adapter.version || adapter is ScriptAdapter) return adapter;
        adapter.dispose();
      }
    }
    final known = selected ??
        (binding == null
            ? knownSchools.where((value) => value.id == schoolId).firstOrNull
            : knownSchools.where((value) => value.id == binding.schoolId && value.adapterId == binding.adapterId).firstOrNull);
    return _UnavailableAdapter(
      known?.withOrigin(source ?? known.origin) ??
          SchoolProfile(id: binding?.schoolId ?? schoolId ?? '', name: '', adapterId: binding?.adapterId ?? '', origin: source ?? ''),
      binding?.adapterVersion ?? '',
    );
  }
}

// 适配缺失仍恢复本地会话；只有访问协议的方法报不可用，不清账号。
class _UnavailableAdapter implements EduAdapter {
  _UnavailableAdapter(this.school, this.version);
  @override
  final SchoolProfile school;
  @override
  final String version;
  String _snapshot = '{}';
  Never _fail() => throw const EduAdapterException(EduFailure.unavailable, '此账号的教务适配不可用');
  @override
  Set<EduCapability> get capabilities => EduCapability.values.toSet();
  @override
  bool get canRefreshCaptcha => false;
  @override
  String exportSession() => _snapshot;
  @override
  void restoreSession(String snapshot) { _snapshot = snapshot; }
  @override
  void clearSession() { _snapshot = '{}'; }
  @override
  void cancelRequests() {}
  @override
  void dispose() {}
  @override
  EduTerm term(TermRef stored) => EduTerm(id: stored.key, name: stored.label, storage: stored);
  @override
  bool matchesGradeTerm(String label, EduTerm requested) => _fail();
  @override
  Future<EduLogin> login(String account, String password, {String captcha = ''}) async => _fail();
  @override
  Future<CaptchaView> refreshCaptcha() async => _fail();
  @override
  Future<EduProfile> fetchProfile() async => _fail();
  @override
  Future<EduTerms> listTerms() async => _fail();
  @override
  Future<EduSchedule> fetchSchedule(EduTerm term) async => _fail();
  @override
  Future<EduGrades> fetchGrades(EduTerm term) async => _fail();
  @override
  Future<EduBells> fetchBells(EduTerm term) async => _fail();
}

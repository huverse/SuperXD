import 'package:superxd/domain/school_profile.dart';

const builtinKingoOrigin = 'http://42.247.18.146';
const builtinKingoUserAgent = 'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/150.0.0.0 Safari/537.36';

const builtinKingoSchool = SchoolProfile(
  id: 'shandong-modern',
  name: '山东现代学院',
  adapterId: 'builtin.kingo',
  origin: builtinKingoOrigin,
  options: {
    'casLoginUrl': 'https://cas.sdxd.edu.cn:8081/lyuapServer/login',
    'casSafeBase': 'https://cas.sdxd.edu.cn:8081/safe',
    'userAgent': builtinKingoUserAgent,
    'dataQuota': 6,
    'dataWindowMs': 10000,
    'bellsSchoolName': '山东现代学院',
    'supportsEvaluation': true,
  },
);

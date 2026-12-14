import 'package:superxd/domain/edu_adapter.dart';
import 'package:superxd/domain/gateway_code.dart';

// [人工决策-2026-12-02 16:57:16] 内置青果保留原有细分错误，公开脚本错误白名单不扩展。
String eduGatewayCode(EduFailure failure) => switch (failure) {
  EduFailure.passwordChangeRequired => GatewayCode.passwordChangeRequired,
  EduFailure.passwordPolicyInvalid => GatewayCode.passwordPolicyInvalid,
  EduFailure.invalidCredentials => GatewayCode.passwordWrong,
  EduFailure.accountLocked => GatewayCode.accountLocked,
  EduFailure.captchaRequired || EduFailure.captchaWrong => GatewayCode.captchaRequired,
  EduFailure.sessionExpired => GatewayCode.sessionExpired,
  EduFailure.rateLimited => GatewayCode.rateLimited,
  EduFailure.pageChanged => GatewayCode.upstreamFormat,
  EduFailure.notAvailable => GatewayCode.serverUnavailable,
  EduFailure.unsupported => GatewayCode.adapterUnsupported,
  EduFailure.unavailable => GatewayCode.adapterUnavailable,
  EduFailure.consentRequired => GatewayCode.adapterConsentRequired,
  EduFailure.failed => GatewayCode.adapterFailed,
  EduFailure.passwordWrongCount => GatewayCode.passwordWrongCount,
  EduFailure.smsRequired => GatewayCode.smsRequired,
  EduFailure.accountState => GatewayCode.accountState,
  EduFailure.loginFailed => GatewayCode.loginFailed,
  EduFailure.upstreamHttp => GatewayCode.upstreamHttp,
  EduFailure.networkTimeout => GatewayCode.networkTimeout,
  EduFailure.networkFailed => GatewayCode.networkFailed,
};

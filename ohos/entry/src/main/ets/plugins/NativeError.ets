// 对外部异常只记录系统数值错误码。消息、堆栈和对象字段可能带文件路径、用户输入或服务地址。
export function nativeErrorCode(error: Object | null | undefined): number {
  if (error == null || typeof error !== 'object') {
    return -1;
  }
  const code = (error as Record<string, Object>)['code'];
  return typeof code === 'number' && Number.isSafeInteger(code) ? code : -1;
}

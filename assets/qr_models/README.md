# 离线二维码模型

- detect.tflite 定位尚未解码的二维码，sr.tflite 增强小码；仅在本机后台识别线程使用，不联网下载、不保存画面。
- 来源：https://github.com/wilinz/wxscan-weights/tree/f60bbdbaa8dc8662050948328ae4faa957a5e0cd/models 。从 WeChatCV 的 Caffe 模型转换，未重新训练或修改权重；许可 Apache-2.0，原始声明在 NOTICE，许可全文在 assets/third_party_notices.txt。
- detect.tflite SHA-256：de3753a21b953f3f41372e07087cb23e7f698bae01909225ea47f575e65dc0f2
- sr.tflite SHA-256：5e73c5723b827b58244c8a90c696bbd6219b5a65d742a7bdc235002b4741bb65
- 校验值与上游同一修订的 checksums.txt 一致。升级时核对来源与校验值，再跑扫码原生解码与定位测试。

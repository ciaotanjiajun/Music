/// 播放模式（纯 Dart：不 import Flutter，`dart run` 的自检可以直接 import）。
///
/// 从 `state\player_controller.dart` 搬出来的原因：S1.13 的「下一首预览」
/// 是纯规则（`library\next_preview.dart`），要断言它就必须拿到 `PlayMode`；
/// 而 controller 那个文件连着 just_audio / provider，自检脚本进不去。
///
/// **顺序不许改**：`music.json` 的 `app_play_mode` 直接存 `index`
/// （顺序播放 0 / 单曲循环 1 / 随机 2）。插一个值就会让所有老用户的模式漂移。
library;

enum PlayMode { sequence, loopOne, shuffle }

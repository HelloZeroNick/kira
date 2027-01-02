import 'dart:async';
import 'dart:math' show max;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'app_logger.dart';
import 'app_platform.dart';

/// 鸿蒙挖孔安全区。
///
/// flutter_ohos 的 embedding 计算 viewPadding 时只读 TYPE_SYSTEM 避让区，
/// 不读 TYPE_CUTOUT：横屏时左右恒为 0、竖屏隐藏状态栏后顶部归 0，挖孔里的
/// 内容点不到。原生 KiraCutoutChannel 单独上报挖孔区（物理像素），这里换算
/// 成逻辑像素并入根 MediaQuery，让 SafeArea 与顶部气泡等消费 padding 的
/// UI 一起避让；全屏铺满的页面自己不消费 padding 即可。
/// 原生侧负责 160ms 收敛防抖：四边值变化只更新 [insets]，收敛确认通过递增
/// [generation] 通知阅读页同步安全区快照（两者独立通知，互不强制触发）。
class CutoutSafeArea {
  const CutoutSafeArea._();

  static const _channel = MethodChannel('io.github.caolib.kira/cutout');

  /// 挖孔避让区，物理像素，窗口相对坐标。
  static final ValueNotifier<EdgeInsets> insets = ValueNotifier(
    EdgeInsets.zero,
  );

  /// 原生确认安全区已收敛的递增代次；旧原生未上报时保持 0。
  static final ValueNotifier<int> generation = ValueNotifier(0);

  static bool _attached = false;

  /// 读一次初值并接管原生后续推送。其他平台是空操作。
  static Future<void> attach() async {
    if (!AppPlatform.isOhos || _attached) return;
    _attached = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onCutoutInsets') _apply(call.arguments);
      return null;
    });
    await _invoke('refresh');
  }

  static Future<void> _invoke(String method) async {
    try {
      _apply(await _channel.invokeMethod<Object?>(method));
    } on MissingPluginException {
      // 旧原生没有该通道：保持 0，行为与改动前一致。
    } catch (error, stack) {
      unawaited(
        AppLogger.instance.recordWarning(
          error,
          stackTrace: stack,
          source: 'cutout_safe_area.$method',
        ),
      );
    }
  }

  static void _apply(Object? args) {
    if (args is! Map) return;
    double side(String key) {
      final value = args[key];
      return value is num ? value.toDouble() : 0;
    }

    final next = EdgeInsets.fromLTRB(
      side('left'),
      side('top'),
      side('right'),
      side('bottom'),
    );
    if (next != insets.value) insets.value = next;
    final gen = args['generation'];
    if (gen is num && gen.isFinite && gen.toInt() > generation.value) {
      generation.value = gen.toInt();
    }
  }

  /// 把 [insets]（物理像素）换算为逻辑像素后与 [padding] 按边取 max。
  /// [devicePixelRatio] 须是引擎上报的原始 DPR。
  ///
  /// 非鸿蒙平台 [insets] 恒为零，此处无需再判平台。
  static EdgeInsets merge(EdgeInsets padding, double devicePixelRatio) {
    final area = insets.value;
    if (area == EdgeInsets.zero || devicePixelRatio <= 0) return padding;
    final scaled = area / devicePixelRatio;
    return EdgeInsets.fromLTRB(
      max(padding.left, scaled.left),
      max(padding.top, scaled.top),
      max(padding.right, scaled.right),
      max(padding.bottom, scaled.bottom),
    );
  }
}

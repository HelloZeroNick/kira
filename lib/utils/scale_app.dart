import 'dart:async' show scheduleMicrotask;
import 'dart:collection' show Queue;
import 'dart:ui' show PointerDataPacket;

import 'package:flutter/gestures.dart' show PointerEventConverter;
import 'package:flutter/rendering.dart' show RenderView, ViewConfiguration;
import 'package:flutter/widgets.dart';

/// ref https://github.com/LastMonopoly/scaled_app
/// 移植自 PiliPlus common/widgets/scale_app.dart：在实时引擎 DPR 上乘以独立
/// uiScale 倍率，并同步接管手势换算的 DPR，保证画布/布局/触控三者一致。
class ScaledWidgetsFlutterBinding extends WidgetsFlutterBinding {
  ScaledWidgetsFlutterBinding._({double scaleFactor = 1.0})
    : _scaleFactor = scaleFactor;

  double _scaleFactor;

  double get scaleFactor => _scaleFactor;

  /// scaleFactor 变化只改 RenderView 配置，根 MediaQuery（size/dpr 来自引擎）
  /// 不会自动通知子树重建，消费方须监听它触发重建。
  final ValueNotifier<double> scaleFactorNotifier = ValueNotifier(1.0);

  set scaleFactor(double scaleFactor) {
    if (_scaleFactor == scaleFactor) return;
    _scaleFactor = scaleFactor;
    handleMetricsChanged();
    scaleFactorNotifier.value = scaleFactor;
  }

  /// 最近一次 createViewConfigurationFor 算出的缩放后 DPR；初值避免首帧前除零。
  double devicePixelRatioScaled = 1.0;

  static ScaledWidgetsFlutterBinding? _binding;

  static ScaledWidgetsFlutterBinding get instance => _binding!;

  /// 未走 main() 自定义初始化（如测试或 startKira 直调）时返回 null / 1.0，
  /// 避免根 builder 访问 _binding! 崩溃或顶掉测试 Binding。
  static ValueNotifier<double>? get scaleFactorListenable =>
      _binding?.scaleFactorNotifier;

  static double get currentScaleFactor => _binding?._scaleFactor ?? 1.0;

  static WidgetsBinding ensureInitialized({double scaleFactor = 1.0}) =>
      _binding ??= ScaledWidgetsFlutterBinding._(scaleFactor: scaleFactor);

  @override
  ViewConfiguration createViewConfigurationFor(RenderView renderView) {
    final view = renderView.flutterView;
    final devicePixelRatio = view.devicePixelRatio;
    devicePixelRatioScaled = devicePixelRatio * _scaleFactor;
    final physicalConstraints = BoxConstraints.fromViewConstraints(
      view.physicalConstraints,
    );
    return ViewConfiguration(
      physicalConstraints: physicalConstraints,
      logicalConstraints: physicalConstraints / devicePixelRatioScaled,
      devicePixelRatio: devicePixelRatioScaled,
    );
  }

  @override
  void initInstances() {
    super.initInstances();
    platformDispatcher.onPointerDataPacket = _handlePointerDataPacket;
  }

  @override
  void unlocked() {
    super.unlocked();
    _flushPointerEventQueue();
  }

  final Queue<PointerEvent> _pendingPointerEvents = Queue<PointerEvent>();

  void _handlePointerDataPacket(PointerDataPacket packet) {
    try {
      _pendingPointerEvents.addAll(
        PointerEventConverter.expand(packet.data, _devicePixelRatioForView),
      );
      if (!locked) {
        _flushPointerEventQueue();
      }
    } catch (error, stack) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'gestures library',
          context: ErrorDescription('while handling a pointer data packet'),
        ),
      );
    }
  }

  // GestureBinding 默认用 implicitView 的实时 DPR 换算触摸坐标，须改用缩放后的 DPR。
  double _devicePixelRatioForView(int viewId) => devicePixelRatioScaled;

  @override
  void cancelPointer(int pointer) {
    if (_pendingPointerEvents.isEmpty && !locked) {
      scheduleMicrotask(_flushPointerEventQueue);
    }
    _pendingPointerEvents.addFirst(PointerCancelEvent(pointer: pointer));
  }

  void _flushPointerEventQueue() {
    assert(!locked);

    while (_pendingPointerEvents.isNotEmpty) {
      handlePointerEvent(_pendingPointerEvents.removeFirst());
    }
  }
}

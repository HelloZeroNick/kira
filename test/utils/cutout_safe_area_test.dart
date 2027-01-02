import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kira/utils/cutout_safe_area.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    CutoutSafeArea.insets.value = EdgeInsets.zero;
    CutoutSafeArea.generation.value = 0;
  });

  test('无挖孔上报时 padding 原样返回', () {
    const padding = EdgeInsets.only(top: 24, bottom: 12);
    expect(CutoutSafeArea.merge(padding, 3.0), padding);
  });

  test('物理像素按 DPR 换算后与各边取 max', () {
    CutoutSafeArea.insets.value = const EdgeInsets.fromLTRB(80, 40, 0, 0);
    final merged = CutoutSafeArea.merge(
      const EdgeInsets.only(top: 10, right: 6),
      2.0,
    );
    // 左 80/2=40，上 40/2=20 取 max(20,10)，右 0 保留原值，下保持 0。
    expect(merged, const EdgeInsets.fromLTRB(40, 20, 6, 0));
  });

  test('缺失的边按 0 处理，不影响已有 padding', () {
    CutoutSafeArea.insets.value = const EdgeInsets.only(left: 60);
    expect(
      CutoutSafeArea.merge(const EdgeInsets.only(top: 30), 2.0),
      const EdgeInsets.fromLTRB(30, 30, 0, 0),
    );
  });

  test('DPR 非法时不做换算，避免除零放大成无穷边距', () {
    CutoutSafeArea.insets.value = const EdgeInsets.only(left: 60);
    const padding = EdgeInsets.only(top: 30);
    expect(CutoutSafeArea.merge(padding, 0), padding);
  });

  test('非鸿蒙平台 attach 是空操作，不注册推送也不拉取', () async {
    // 默认测试宿主不是鸿蒙：attach 直接返回，insets 保持 0。
    await CutoutSafeArea.attach();
    expect(CutoutSafeArea.insets.value, EdgeInsets.zero);
  });

  test('鸿蒙原生推送分离通知四边与收敛代次，并兼容缺失或非法 generation', () async {
    TargetPlatform? ohosTarget;
    for (final platform in TargetPlatform.values) {
      if (platform.name == 'ohos') ohosTarget = platform;
    }
    if (ohosTarget == null) {
      markTestSkipped('当前 Flutter SDK 不含 ohos TargetPlatform');
      return;
    }
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('io.github.caolib.kira/cutout');
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'refresh') {
        return <String, num>{'left': 0, 'top': 0, 'right': 0, 'bottom': 0};
      }
      return null;
    });
    debugDefaultTargetPlatformOverride = ohosTarget;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(channel, null);
    });

    await CutoutSafeArea.attach();

    var insetNotify = 0;
    var generationNotify = 0;
    CutoutSafeArea.insets.addListener(() => insetNotify++);
    CutoutSafeArea.generation.addListener(() => generationNotify++);

    Future<void> push(Map<String, Object?> args) =>
        messenger.handlePlatformMessage(
          channel.name,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall('onCutoutInsets', args),
          ),
          null,
        );

    // 四边与代次一起变化：各自通知一次。
    await push(<String, Object?>{
      'left': 60,
      'top': 20,
      'right': 0,
      'bottom': 0,
      'generation': 3,
    });
    expect(
      CutoutSafeArea.insets.value,
      const EdgeInsets.fromLTRB(60, 20, 0, 0),
    );
    expect(CutoutSafeArea.generation.value, 3);
    expect(insetNotify, 1);
    expect(generationNotify, 1);

    // 四边不变但原生确认收敛：只递增 generation，不重建根 MediaQuery。
    await push(<String, Object?>{
      'left': 60,
      'top': 20,
      'right': 0,
      'bottom': 0,
      'generation': 4,
    });
    expect(
      CutoutSafeArea.insets.value,
      const EdgeInsets.fromLTRB(60, 20, 0, 0),
    );
    expect(CutoutSafeArea.generation.value, 4);
    expect(insetNotify, 1);
    expect(generationNotify, 2);

    // 旧原生缺少 generation：四边照常更新，generation 不变。
    await push(<String, Object?>{
      'left': 80,
      'top': 20,
      'right': 0,
      'bottom': 0,
    });
    expect(CutoutSafeArea.insets.value.left, 80);
    expect(CutoutSafeArea.generation.value, 4);

    // 非数值、非有限值、负数或倒退的 generation 一律忽略。
    for (final bad in <Object?>[
      '9',
      double.nan,
      double.infinity,
      -1,
      2,
      null,
    ]) {
      await push(<String, Object?>{
        'left': 80,
        'top': 20,
        'right': 0,
        'bottom': 0,
        'generation': bad,
      });
    }
    expect(CutoutSafeArea.generation.value, 4);

    // 非 Map 载荷直接忽略，不抛异常。
    await messenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('onCutoutInsets', 'invalid'),
      ),
      null,
    );
    expect(CutoutSafeArea.insets.value.left, 80);
  });
}

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kira/utils/cutout_safe_area.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => CutoutSafeArea.insets.value = EdgeInsets.zero);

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
}

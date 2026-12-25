part of '../main.dart';

extension on _KiraAppState {
  Widget _buildAppContent(BuildContext context, Widget? child) {
    // scaleFactor 变化不改引擎 physicalSize/dpr，根 MediaQuery 不会自行重建；
    // 挖孔避让区同理，合并监听以触发下面的缩放与安全区校正。
    final scaleListenable = ScaledWidgetsFlutterBinding.scaleFactorListenable;
    return ListenableBuilder(
      listenable: Listenable.merge([?scaleListenable, CutoutSafeArea.insets]),
      builder: (context, _) => _buildMediaQueryContent(context, child),
    );
  }

  Widget _buildMediaQueryContent(BuildContext context, Widget? child) {
    final uiScale = ScaledWidgetsFlutterBinding.currentScaleFactor;
    final mediaQuery = MediaQuery.of(context);
    // CutoutSafeArea.merge 要求传入引擎原始 DPR（uiScale 缩放前）。
    final engineDpr = mediaQuery.devicePixelRatio;
    final fontSizeFactor =
        _user.theme.defaultFontSize / ThemeSettings.defaultAppFontSize;

    final padding = CutoutSafeArea.merge(mediaQuery.padding, engineDpr);
    final viewPadding = CutoutSafeArea.merge(mediaQuery.viewPadding, engineDpr);
    final baseData = mediaQuery.copyWith(
      textScaler: AppTypography.composeTextScaler(
        mediaQuery.textScaler,
        fontSizeFactor,
      ),
      // 应用内开关与系统「减少动画」取并集：任一侧开启都跳过动效。
      disableAnimations:
          mediaQuery.disableAnimations || _user.theme.reduceMotion,
    );

    final content = child ?? const SizedBox.shrink();
    if (uiScale != 1.0) {
      return MediaQuery(
        data: baseData.copyWith(
          size: mediaQuery.size / uiScale,
          devicePixelRatio: engineDpr * uiScale,
          padding: padding / uiScale,
          viewPadding: viewPadding / uiScale,
          viewInsets: mediaQuery.viewInsets / uiScale,
        ),
        child: content,
      );
    }
    return MediaQuery(
      data: baseData.copyWith(padding: padding, viewPadding: viewPadding),
      child: content,
    );
  }
}

import 'package:flutter/widgets.dart';

/// 桌面端内容区最大宽度。窗口更宽时两侧留白，避免单列内容被拉成超宽一行。
const double desktopContentMaxWidth = 1120;

/// 按窗口宽度计算居中后的列表内边距。
///
/// 手机宽度下等同于普通的 [horizontal] 左右边距；超过
/// [desktopContentMaxWidth] 后自动把多余宽度平分到两侧。
EdgeInsets centeredPagePadding(
  BoxConstraints constraints, {
  double horizontal = 16,
  double top = 4,
  double bottom = 24,
}) {
  final extra =
      ((constraints.maxWidth - desktopContentMaxWidth) / 2).clamp(0.0, 1e6);
  return EdgeInsets.fromLTRB(
      horizontal + extra, top, horizontal + extra, bottom);
}

/// 内容区是否达到桌面宽度，用于切换列数与密度。
bool isWideLayout(double width) => width >= 900;

bool isMediumLayout(double width) => width >= 560;

/// 把页面内容限制在 [desktopContentMaxWidth] 内并水平居中。
///
/// 窗口更宽时两侧留白，避免手机版单列布局被拉成横贯全屏的一行。
class CenteredPageContent extends StatelessWidget {
  const CenteredPageContent({
    super.key,
    required this.child,
    this.maxWidth = desktopContentMaxWidth,
  });

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: child,
        ),
      );
}

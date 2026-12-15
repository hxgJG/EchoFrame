import 'package:flutter/material.dart';

enum VisualStyle {
  mint(12),
  scroll(4),
  mono(2),
  tape(9),
  pulse(0),
  cloud(24),
  pop(6);

  const VisualStyle(this.radius);
  final double radius;
}

/// 品牌语义色与 Material 组件色分离，页面通过 ThemeExtension 取色。
@immutable
class LumioMediaColors extends ThemeExtension<LumioMediaColors> {
  const LumioMediaColors({
    required this.audio,
    required this.video,
    required this.audioContainer,
    required this.videoContainer,
    required this.onContainer,
    this.style = VisualStyle.mint,
  });

  final Color audio;
  final Color video;
  final Color audioContainer;
  final Color videoContainer;
  final Color onContainer;
  final VisualStyle style;
  bool get landscape => style == VisualStyle.scroll;
  bool get custom => style != VisualStyle.mint;

  @override
  LumioMediaColors copyWith(
          {Color? audio,
          Color? video,
          Color? audioContainer,
          Color? videoContainer,
          Color? onContainer}) =>
      LumioMediaColors(
        audio: audio ?? this.audio,
        video: video ?? this.video,
        audioContainer: audioContainer ?? this.audioContainer,
        videoContainer: videoContainer ?? this.videoContainer,
        onContainer: onContainer ?? this.onContainer,
        style: style,
      );

  @override
  LumioMediaColors lerp(covariant LumioMediaColors? other, double t) {
    if (other == null) return this;
    return LumioMediaColors(
      audio: Color.lerp(audio, other.audio, t)!,
      video: Color.lerp(video, other.video, t)!,
      audioContainer: Color.lerp(audioContainer, other.audioContainer, t)!,
      videoContainer: Color.lerp(videoContainer, other.videoContainer, t)!,
      onContainer: Color.lerp(onContainer, other.onContainer, t)!,
      style: t < .5 ? style : other.style,
    );
  }
}

@immutable
class LumioThemeDefinition {
  const LumioThemeDefinition(
      {required this.id,
      required this.label,
      required this.light,
      required this.dark,
      required this.lightMedia,
      required this.darkMedia});

  final String id;
  final String label;
  final ColorScheme light;
  final ColorScheme dark;
  final LumioMediaColors lightMedia;
  final LumioMediaColors darkMedia;
}

/// 新方案只需注册明暗色板；稳定 id 用于存储，未知 id 回退默认方案。
class LumioThemeCatalog {
  static const defaultId = 'mint';
  static final List<LumioThemeDefinition> themes = List.unmodifiable([
    LumioThemeDefinition(
      id: defaultId,
      label: '薄荷 · 日与夜',
      light: ColorScheme.fromSeed(
        seedColor: const Color(0xFF276B5B),
        secondary: const Color(0xFF9B5141),
        onSecondary: Colors.white,
        secondaryContainer: const Color(0xFFFBE3DA),
        onSecondaryContainer: const Color(0xFF522D25),
        tertiary: const Color(0xFF326C66),
        surface: const Color(0xFFFCFAF5),
        onSurface: const Color(0xFF1D302A),
        onSurfaceVariant: const Color(0xFF50645B),
        surfaceContainerLowest: const Color(0xFFFFFEFA),
        surfaceContainerLow: const Color(0xFFF2F6EF),
        surfaceContainer: const Color(0xFFEBF1E9),
        surfaceContainerHigh: const Color(0xFFE4ECE3),
        surfaceContainerHighest: const Color(0xFFDDE6DC),
        outline: const Color(0xFF71877C),
        outlineVariant: const Color(0xFFC9D8CD),
      ),
      dark: ColorScheme.fromSeed(
        seedColor: const Color(0xFF9ADAC6),
        brightness: Brightness.dark,
        secondary: const Color(0xFFF3BCAD),
        onSecondary: const Color(0xFF42271F),
        secondaryContainer: const Color(0xFF443532),
        onSecondaryContainer: const Color(0xFFFBE3DA),
        tertiary: const Color(0xFF91CEC2),
        surface: const Color(0xFF16191C),
        onSurface: const Color(0xFFE7ECE9),
        onSurfaceVariant: const Color(0xFFADB9B3),
        surfaceContainerLowest: const Color(0xFF101214),
        surfaceContainerLow: const Color(0xFF1D2125),
        surfaceContainer: const Color(0xFF23282C),
        surfaceContainerHigh: const Color(0xFF2B3136),
        surfaceContainerHighest: const Color(0xFF353D42),
        outline: const Color(0xFF81908A),
        outlineVariant: const Color(0xFF3D4845),
      ),
      lightMedia: const LumioMediaColors(
        audio: Color(0xFF276B5B),
        video: Color(0xFF9B5141),
        audioContainer: Color(0xFFC5F3E4),
        videoContainer: Color(0xFFFBE3DA),
        onContainer: Color(0xFF1D302A),
      ),
      darkMedia: const LumioMediaColors(
        audio: Color(0xFF9ADAC6),
        video: Color(0xFFF3BCAD),
        audioContainer: Color(0xFF9ADAC6),
        videoContainer: Color(0xFFF3BCAD),
        onContainer: Color(0xFF16191C),
      ),
    ),
    _preset('rain', '国风 · 青山听雨', VisualStyle.scroll,
        day: const [0xff215c70, 0xffa34032, 0xfff3f7f6, 0xff172f39],
        night: const [0xff8ad1df, 0xffffa88f, 0xff101f29, 0xffe0eeef]),
    _preset('palace', '国风 · 丹阙流金', VisualStyle.scroll,
        day: const [0xff932f32, 0xff805813, 0xfffff8e9, 0xff402528],
        night: const [0xffffa49a, 0xffebc476, 0xff26191e, 0xffffeed6]),
    _preset('mono', '极简 · 黑胶留白', VisualStyle.mono,
        day: const [0xff212327, 0xffb3301a, 0xfffafafa, 0xff171719],
        night: const [0xffefeff1, 0xffff826b, 0xff151517, 0xfff7f7fa]),
    _preset('tape', '复古 · 橘色磁带', VisualStyle.tape,
        day: const [0xff9d4116, 0xff246064, 0xfffff1d6, 0xff432d20],
        night: const [0xffffb26a, 0xff8fd4c9, 0xff251f19, 0xffffe7c3]),
    _preset('pulse', '赛博 · 霓虹脉冲', VisualStyle.pulse,
        day: const [0xff3640bf, 0xffac1671, 0xffeef4ff, 0xff151644],
        night: const [0xff46edff, 0xffff71d7, 0xff0c1026, 0xffecf5ff]),
    _preset('cloud', '柔彩 · 云朵耳机', VisualStyle.cloud,
        day: const [0xff74509d, 0xffac416b, 0xfffff7ff, 0xff392b50],
        night: const [0xffd5b7ff, 0xffffabc9, 0xff241e37, 0xfff6edff]),
    _preset('pop', '波普 · 撞色节拍', VisualStyle.pop,
        day: const [0xff193dba, 0xffbc2050, 0xfffff7c1, 0xff171731],
        night: const [0xffffdc42, 0xffff82ae, 0xff171738, 0xfffff9e2]),
  ]);

  static LumioThemeDefinition _preset(
      String id, String label, VisualStyle style,
      {required List<int> day, required List<int> night}) {
    ColorScheme palette(List<int> values, Brightness brightness) {
      final [ink, seal, paper, text] = values.map(Color.new).toList();
      Color wash(double amount, [Color? color]) =>
          Color.lerp(paper, color ?? ink, amount)!;
      return ColorScheme.fromSeed(
          seedColor: ink,
          brightness: brightness,
          primary: ink,
          onPrimary: paper,
          primaryContainer: wash(.14),
          onPrimaryContainer: text,
          secondary: seal,
          onSecondary: paper,
          secondaryContainer: wash(.14, seal),
          onSecondaryContainer: text,
          surface: paper,
          onSurface: text,
          onSurfaceVariant: wash(.77, text),
          surfaceContainerLowest: wash(.035),
          surfaceContainerLow: wash(.055),
          surfaceContainer: wash(.085),
          surfaceContainerHigh: wash(.12),
          surfaceContainerHighest: wash(.17),
          outline: wash(.58, text),
          outlineVariant: wash(.23));
    }

    LumioMediaColors media(ColorScheme colors) {
      final dark = colors.brightness == Brightness.dark;
      return LumioMediaColors(
          style: style,
          audio: colors.primary,
          video: colors.secondary,
          audioContainer: dark ? colors.primary : colors.primaryContainer,
          videoContainer: dark ? colors.secondary : colors.secondaryContainer,
          onContainer: dark ? colors.surface : colors.onSurface);
    }

    final light = palette(day, Brightness.light);
    final dark = palette(night, Brightness.dark);
    return LumioThemeDefinition(
        id: id,
        label: label,
        light: light,
        dark: dark,
        lightMedia: media(light),
        darkMedia: media(dark));
  }

  static LumioThemeDefinition resolve(String? id) => themes.firstWhere(
        (theme) => theme.id == id,
        orElse: () => themes.first,
      );
}

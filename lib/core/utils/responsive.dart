import 'package:material_ui/material_ui.dart';

class Responsive {
  // Design reference dimensions (e.g. iPhone X/11 Pro)
  static const double _designWidth = 375.0;
  static const double _designHeight = 812.0;

  static late MediaQueryData _mediaQueryData;
  static late double screenWidth;
  static late double screenHeight;
  static late double _horizontalScale;
  static late double _verticalScale;

  static void init(BuildContext context) {
    _mediaQueryData = MediaQuery.of(context);
    screenWidth = _mediaQueryData.size.width;
    screenHeight = _mediaQueryData.size.height;

    _horizontalScale = (screenWidth / _designWidth).clamp(0.85, 1.35);
    _verticalScale = (screenHeight / _designHeight).clamp(0.80, 1.30);
  }

  // Width - scale horizontally
  static double w(double px) {
    return px * _horizontalScale;
  }

  // Height - scale vertically
  static double h(double px) {
    return px * _verticalScale;
  }

  // Sp (Font size) - scale based on width and clamp for tablets
  static double sp(double px) {
    return px * _horizontalScale.clamp(0.85, 1.25);
  }

  // Radius/Padding - usually width based
  static double r(double px) => w(px);

  // Percent width
  static double wp(double percent) => screenWidth * (percent / 100);

  // Percent height
  static double hp(double percent) => screenHeight * (percent / 100);

  static bool get isMobile => screenWidth < 600;
}

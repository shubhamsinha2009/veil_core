import 'package:material_ui/material_ui.dart';
import '../../../../core/theme/colors.dart';
import 'settings_components.dart';

class SettingsGameplaySection extends StatelessWidget {
  final AppColorPalette palette;
  final bool shuffleAnimation;
  final bool haptics;
  final bool confirmBluff;
  final bool autoSort;
  final ValueChanged<bool> onShuffleAnimationChanged;
  final ValueChanged<bool> onHapticsChanged;
  final ValueChanged<bool> onConfirmBluffChanged;
  final ValueChanged<bool> onAutoSortChanged;

  const SettingsGameplaySection({
    super.key,
    required this.palette,
    required this.shuffleAnimation,
    required this.haptics,
    required this.confirmBluff,
    required this.autoSort,
    required this.onShuffleAnimationChanged,
    required this.onHapticsChanged,
    required this.onConfirmBluffChanged,
    required this.onAutoSortChanged,
  });

  @override
  Widget build(BuildContext context) {
    return SettingsCard(
      palette: palette,
      children: [
        SettingsSwitchTile(
          icon: Icons.auto_awesome_rounded,
          title: 'Shuffle Animation',
          value: shuffleAnimation,
          palette: palette,
          onChanged: onShuffleAnimationChanged,
        ),
        SettingsDivider(palette: palette),
        SettingsSwitchTile(
          icon: Icons.vibration_rounded,
          title: 'Haptic Feedback',
          value: haptics,
          palette: palette,
          onChanged: onHapticsChanged,
        ),
        SettingsDivider(palette: palette),
        SettingsSwitchTile(
          icon: Icons.warning_amber_rounded,
          title: 'Confirm Before Bluff',
          subtitle: 'Prevents accidental taps',
          value: confirmBluff,
          palette: palette,
          onChanged: onConfirmBluffChanged,
        ),
        SettingsDivider(palette: palette),
        SettingsSwitchTile(
          icon: Icons.sort_rounded,
          title: 'Card Auto-Sort',
          value: autoSort,
          palette: palette,
          onChanged: onAutoSortChanged,
        ),
      ],
    );
  }
}

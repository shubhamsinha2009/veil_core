import 'package:material_ui/material_ui.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../../../../core/theme/colors.dart';
import 'settings_components.dart';

class SettingsAccountSection extends StatelessWidget {
  final AppColorPalette palette;
  final VoidCallback onSignOut;
  final VoidCallback onDeleteAccount;
  final VoidCallback? onLinkGoogle;

  const SettingsAccountSection({
    super.key,
    required this.palette,
    required this.onSignOut,
    required this.onDeleteAccount,
    this.onLinkGoogle,
  });

  @override
  Widget build(BuildContext context) {
    final user = FirebaseAuth.instance.currentUser;
    return SettingsCard(
      palette: palette,
      children: [
        ListTile(
          leading: CircleAvatar(
            backgroundImage: user?.photoURL != null
                ? NetworkImage(user!.photoURL!)
                : null,
            child: user?.photoURL == null ? const Icon(Icons.person) : null,
          ),
          title: Text(
            user?.displayName ?? 'Guest',
            style: TextStyle(color: palette.textPrimary),
          ),
          subtitle: Text(
            user?.email ?? user?.uid ?? 'Not logged in',
            style: TextStyle(color: palette.textTertiary, fontSize: 12),
          ),
        ),
        if (user?.isAnonymous == true && onLinkGoogle != null) ...[
          SettingsDivider(palette: palette),
          SettingsActionTile(
            icon: Icons.link_rounded,
            title: 'Link Google Account',
            color: palette.primary,
            palette: palette,
            onTap: onLinkGoogle!,
          ),
        ],
        SettingsDivider(palette: palette),
        SettingsActionTile(
          icon: Icons.logout_rounded,
          title: 'Sign Out',
          color: palette.textSecondary,
          palette: palette,
          onTap: onSignOut,
        ),
        SettingsDivider(palette: palette),
        SettingsActionTile(
          icon: Icons.delete_forever_rounded,
          title: 'Delete Account',
          color: Colors.redAccent,
          palette: palette,
          onTap: onDeleteAccount,
        ),
      ],
    );
  }
}

import 'package:material_ui/material_ui.dart';
import '../engine/domain/models/session_enums.dart';

class ConnectionStatusIndicator extends StatelessWidget {
  final Stream<ConnectionStatus> statusStream;
  final ConnectionStatus? initialStatus;

  const ConnectionStatusIndicator({
    super.key,
    required this.statusStream,
    this.initialStatus,
  });

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<ConnectionStatus>(
      stream: statusStream,
      initialData: initialStatus,
      builder: (context, snapshot) {
        final status =
            snapshot.data ?? initialStatus ?? ConnectionStatus.disconnected;

        if (status == ConnectionStatus.connected) {
          return const SizedBox.shrink(); // Hide when connected
        }

        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: _getStatusColor(status).withValues(alpha: 0.92),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (status == ConnectionStatus.reconnecting ||
                  status == ConnectionStatus.connecting) ...[
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    valueColor: AlwaysStoppedAnimation(Colors.white),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              Text(
                _getStatusMessage(status),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Color _getStatusColor(ConnectionStatus status) {
    switch (status) {
      case ConnectionStatus.connecting:
        return Colors.blue;
      case ConnectionStatus.reconnecting:
        return Colors.orange;
      case ConnectionStatus.failed:
        return Colors.red;
      default:
        return Colors.grey;
    }
  }

  String _getStatusMessage(ConnectionStatus status) {
    switch (status) {
      case ConnectionStatus.connecting:
        return 'Connecting...';
      case ConnectionStatus.reconnecting:
        return 'Reconnecting...';
      case ConnectionStatus.failed:
        return 'Connection failed';
      default:
        return 'Disconnected';
    }
  }
}
